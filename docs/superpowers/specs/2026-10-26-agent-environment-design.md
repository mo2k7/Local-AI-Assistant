# Agent environment: hidden VMs, three access modes, the `mac` bridge, parallel tools

Status: owner decisions recorded 2026-10-26; Phase A partly implemented on branch
`feat/agent-environment-phase-a`. Visual design and mockups: `docs/design/agent-environment/index.html`
(serve locally: `python3 -m http.server 8777 --bind 127.0.0.1 --directory docs/design/agent-environment`).

`CLAUDE.md` Security Invariants still bind. Nothing below that changes them is implemented yet; each
such step must amend `CLAUDE.md` in the same change.

## Why

The owner finds the shell too restricted for "a proper agentic app": builds fail under
`sandbox-exec`, Keychain and credentials don't work, approval cards interrupt multi-step work, and the
boundary rests on a deprecated API. The agent gets its own machines and the owner picks how much of
the real Mac it reaches.

## Owner decisions (verbatim intent)

| Topic | Decision |
|---|---|
| Access modes | Read Only · Edit Approved Files (granted folders) · Full Access |
| Full Access | Unrestricted, except Touch ID guards for purchases, sending email/messages, credentials, applied everywhere (screen, shell, host). Resets to the last mode on relaunch. |
| Sandbox | "VM for everything": one Linux VM (all lanes share one kernel; lanes are containers) and one hidden macOS VM (Mac lanes are process groups). Keep disk small. |
| Supported Macs | Every M-series Mac (macOS 14 floor). Remove `sandbox-exec` code; no fallback. |
| Elevation | Privileged helper (SMAppService daemon, XPC, answers only the signed app). |
| Installs | Always keep what the agent installs. |
| Bridge | One `mac` command reaching commands, files, apps/screen, local services ("unify it safely, don't complicate"); every mode, scaled; only the agent's own literal commands (one-time tickets). |
| Parallel | Every tool; 6 to start, then an auto-adjusting governor; UI = lanes grouped by tool type. |
| Uploads | Read Only/Edit: downloads free, uploads ask once per host per task. |
| iOS | Out of scope for now. |

## Implemented in Phase A (this branch)

| Piece | Where | Wired? |
|---|---|---|
| Domain types (modes, capabilities, claims, samples, tickets) | `agent_host/contracts/types/agent_environment.py` | — |
| Access policy table + harm guards (best-effort command patterns) | `agent_host/core/access_policy.py` | Library only |
| Scheduler: hierarchical path locks (all-or-nothing), weighted slots, per-host cap, dedupe, failure isolation, cancel; AIMD governor; learned costs | `agent_host/core/tool_scheduler.py` | Yes, for parallel `browse_web` |
| Mac resource sampler (kernel memory pressure, load, pmset low power/thermal) | `agent_host/adapters/runtime/resource_sampler.py` | Yes (`main.py`) |
| `mac` bridge: literal-call extraction, HMAC one-time tickets (lane, argv, run, expiry, kill-switch epoch), routing by mode | `agent_host/core/mac_bridge.py` | Library only (no VM yet) |
| Parallel tool calls: Gemini client keeps all calls, `ToolCallParser.parse_all`, orchestrator batch path for all-`browse_web` turns; every call in a turn now gets a function response (unrun calls answered "Not run") | `gemini_client.py`, `tool_parser.py`, `core/parallel_tools.py`, `core/orchestrator.py` | Yes; launch env `AI_AGENT_PARALLEL_TOOLS=0` turns it off |
| Lanes by tool type in the chat bubble | `ui/AIAgentUI/State/ToolLaneBoard.swift`, `Views/Components/ToolLanesView.swift` | Yes |

Why only `browse_web` runs in parallel today: `files` sensitive reads ask on a card (Ruling 81b) in
the orchestrator's files path; `shell`, `computer_use`, `read_screen` and notes have dedicated
handlers. Each needs its own parallel path before joining the safe set.

## Spike S2, first result (2026-10-26, M2 Pro, macOS 27.2)

Throwaway Swift program (Virtualization.framework, `VZLinuxBootLoader`, virtio console, 2 vCPU,
1 GiB, ad-hoc signed with `com.apple.security.virtualization`). Alpine 3.20 `linux-virt` 6.6.134
(the netboot `vmlinuz-virt` is EFI zboot: extract the gzip payload to get the raw arm64 `Image`),
Alpine `initramfs-virt`, `rdinit=/bin/sh`.

| Run | VM started | First console output | Shell ran our command |
|---|---|---|---|
| 1 | 0.187 s | 0.489 s | 0.947 s |
| 2 | 0.185 s | 0.464 s | not within 6 s (likely the spike's input timing; unproven) |
| 3 | 0.185 s | 0.484 s | 0.951 s |

Guest: `Linux 6.6.134-0-virt aarch64`, 2 CPUs, uid 0. "Shell ran" includes a 0.2 s send delay.

Lane primitive inside that VM: 20 sequential `unshare -p -f -m -u -i true` runs fit inside one
10 ms tick of `/proc/uptime` (0.66 → 0.67 s), so well under 1 ms each; a shell in a new PID
namespace reports PID 1. These are bare namespaces; cgroup limits and an overlay root will add cost.
Not yet measured: M1/macOS 14, full container lanes (cgroups + overlay), VirtioFS throughput.

## Status update (2026-10-26 evening, main 42194bc)

- **VM connected permanently for "safe now" runs** (owner's choice): the backend marks
  `auto_read_only` runs of Linux-portable programs `vm: true`; the app runs them in the
  agent's VM (4 lanes, folders read-only at host paths, owner uid, same redaction; Stop
  and timeouts interrupt the lane). Everything else stays on the sandboxed host engine.
- **Guest image**: Alpine 3.20 + python3, node, git, ripgrep, bash, coreutils, make, jq,
  curl, ssh (64 MB), built reproducibly with pinned hashes; installed at
  `~/Library/Application Support/AIAgent/agentvm`.
- **Lanes hardened**: unprivileged lane user, root-only consoles, private /tmp, PID
  isolation. Verified in the VM.
- **Tests**: the full suite went from 45 failures to green (fixtures outside the install
  folder, the WebKit test-sandbox guard, Codex's IPC/harness fixes, benchmark re-pin).

## Status update (2026-10-26 night, Session 5)

Built and verified in the real VM (`agentvm selftest`, `--network`, `--persist` all pass):
authenticated vsock lanes (agentd, mutual HMAC, per-run cgroups and namespaces, an
allowlisted `/dev`, pivot into an overlay so agentd's root is unreachable), clone-and-land
edits with undo, guarded network through a per-run proxy (no network device in the VM),
the persistent environment disk with snapshots and crash rollback, and per-workspace
access modes enforced in shell and files. Details and the remaining tasks: the Status
section of `docs/superpowers/plans/2026-10-26-agent-environment-remaining.md`.

## Next (in order)

1. **Phase A rest:** parallel `files` read/find/info through the sensitive-read card path; several
   shell sessions per chat (app side) so shell joins the scheduler; lane events with lock waits.
2. **Spikes (measure, throwaway):** S1 Xcode over VirtioFS in a macOS guest; S2 one Linux VM boot and
   lane start on M1/macOS 14 and M2 Pro/macOS 27; S3 Lander throughput on 50k files; S4 SMAppService
   helper + XPC code-signing check; S5 macOS guest footprint; S6 APFS restore point; S7 governor under
   30 calls; S8 install lock + btrfs rollback; S9 kernel-attested lane identity for tickets.
3. **Phase B:** Linux VM runtime (Virtualization.framework, entitlement `com.apple.security.virtualization`),
   container lanes, persistent btrfs root, mounts, Shadow and Land, `mac` bridge over vsock.
4. **Phase C:** privileged helper, Full Access token signed with the owner-auth key, restore points.
5. **Phase D:** hidden macOS VM (shared Xcode, suspend/resume).
6. **Phase E:** credential broker; delete `SandboxProfile.swift` and the `sandbox-exec` path once
   the VM engine passes on an M1 (macOS 14) and this M2 Pro. Amend `CLAUDE.md` invariants here.

## Known gaps

- **Must fix before AgentVM is wired to the app (security review, 2026-10-26):** lanes are
  root in one guest and share `/dev`, so code in one lane can read another lane's console
  (`/dev/hvcN`), steal its nonce and interfere. Fix: authenticated per-lane vsock channels
  with a per-lane secret, and user-namespace lanes with a private `/dev`. (A tmpfs `/dev`
  alone is not enough: root in a lane can remount devtmpfs.)
- Guest kernel: `virtiofs` and `overlay` load from the stock Alpine initramfs; `btrfs`/`ext4`
  don't, so the persistent root needs a custom guest image.

- Harm guards on shell text are pattern checks, not proof: a script can disguise a send.
- Full Access leaves uploads (for example `curl` to a website) unguarded by owner decision.
- Ticket extraction can miss a `mac` call; a missed call has no ticket, so the bridge refuses it.
