# Agent Environment — Remaining Work Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Finish the agent's hidden environment. The agent works freely inside its own Linux VM (and a hidden macOS VM for Mac-only tools), with real tools, network, persistent installs, parallel lanes, edits to the owner's folders that land with undo, and a single `mac` door to the real Mac scaled by one of three access modes. Retire `sandbox-exec` at the end.

**Architecture:** Today the backend marks card-free read-only shell runs `vm: true` and the app runs them in `runtime/AgentVM` (one Linux VM, console lanes, folders mounted read-only). This plan does seven things, in dependency order:
1. Replace console lanes with an authenticated **vsock guest agent** (`agentd`).
2. Add **clone-and-land**, so writes go through the VM with undo.
3. Add **guarded network**.
4. Add a **persistent disk**.
5. Add the **three access modes**.
6. Add the **`mac` bridge executor** and the **privileged helper** (Full Access).
7. Add the **hidden Mac**.

Then route everything through the VM and delete the old sandbox.

**Tech Stack:** Swift 5.9+/6 (SwiftPM; Virtualization.framework; macOS 14 floor), Python 3.13 (Poetry; `agent_host` hexagonal rings), Alpine Linux 3.20 aarch64 guest (busybox and Python 3.12 inside), bash 3.2-compatible launcher.

**Spec:** `docs/superpowers/specs/2026-10-26-agent-environment-design.md`. The visual design and owner decisions are in `docs/design/agent-environment/index.html` (serve it with `python3 -m http.server 8777 --bind 127.0.0.1 --directory docs/design/agent-environment`). The executor reads both.

---

## 0. State at handoff (verified 2026-10-26, `main` = `17acfa0`)

Everything below is merged on `main` and green:
- **Python:** 7,224 passed, 0 failed, 8 skipped (`--ignore=tests/integration`).
- **Swift:** all 1,830 `ui` tests pass; `runtime/AgentVM` tests pass.
- **Lint and types:** ruff and mypy clean.
- **Not verified:** the app has **not** been launched end to end with a real chat.

| Exists | Where | Notes |
|---|---|---|
| Domain types | `agent_host/contracts/types/agent_environment.py` | `AccessMode`, `Capability`, `Verdict`, `HarmGuard`, `PolicyDecision`, `ToolKind`, `ClaimKind`, `ClaimMode`, `ResourceClaim`, `ToolInvocation`, `MemoryPressure`, `ResourceSample`, `BridgeRoute`, `BridgeTicket`, `PathFacts`, `OpenKind`, `OpenPlan`, `BridgeDecision` |
| Access policy | `agent_host/core/access_policy.py` | `decide(mode, capability, guard=None) -> PolicyDecision`; `classify_command_harm(command) -> HarmGuard \| None` (best-effort patterns). **Library only, not enforced anywhere yet.** |
| `mac` bridge core | `agent_host/core/mac_bridge.py` | `extract_mac_invocations(command)`, `argv_digest(argv)`, `TicketBook(key, ttl_s=120, clock)` with `.mint`, `.mint_for_command`, `.redeem(ticket, lane_id=, argv=)`, `.revoke_all()`; `route(mode, argv, *, is_read_only, inspect_path) -> BridgeDecision`; `plan_open(targets, inspect_path) -> OpenPlan \| None`. **Library only.** |
| Scheduler and governor | `agent_host/core/tool_scheduler.py` | `PathLockTable`, `ConcurrencyGovernor` (AIMD), `CostModel`, `ToolScheduler.run(jobs, on_event=)`. Codex added run-ownership isolation. Used for parallel `browse_web`. |
| Parallel tool calls | `agent_host/core/parallel_tools.py`, `agent_host/core/orchestrator.py`, `agent_host/tool_parser.py` (`parse_all`), `agent_host/gemini_client.py` (`function_calls`) | Only `browse_web` runs in parallel. Every call in a turn is answered on every continuation path (Codex extended this). |
| Resource sampler | `agent_host/adapters/runtime/resource_sampler.py` | `MacResourceSampler().sample() -> ResourceSample` (kernel memory pressure, load, `pmset`) |
| VM routing flag | `agent_host/adapters/tools/shell/plugin.py` (`vm_portable`, `VM_PORTABLE_PROGRAMS`, `vm=` on `_client.run`), `session_client.py` (payload `"vm": true` only when set), `docs/shell-protocol.md` §2.1 row `vm` | A run is `vm` when the decision is `auto_read_only`, it isn't background, git-argv, privileged, extra-write, open or network, there's no egress proxy, and every program is portable |
| VM runtime | `runtime/AgentVM/Sources/AgentVM/{LinuxMachine,LaneProtocol,LanePool}.swift` | One VM, N **console** lanes (`/dev/hvcN`), nonce markers, `unshare` PID/mount/UTS/IPC isolation, unprivileged `lane` user (uid = owner), consoles `chmod 600`, VirtioFS shares at host paths (`mountAtHostPaths`), `realPath` (never `resolvingSymlinksInPath`), `interrupt(lane:)`, `acquireLane`/`releaseLane`, optional NAT (image builds only) |
| VM CLI and builder | `runtime/AgentVM/Sources/AgentVMCLI/{main,BuildImage}.swift`, `runtime/AgentVM/scripts/build-guest-image.sh`, `runtime/AgentVM/agentvm.entitlements` | `agentvm <Image> <initramfs> [lanes]` demo; `agentvm build-image …`; pinned SHA-256 for kernel, initramfs and minirootfs |
| Guest image | `~/Library/Application Support/AIAgent/agentvm/{Image,agent-rootfs.cpio.gz}` | Alpine 3.20 + python3, py3-pip, nodejs, npm, git, ripgrep, bash, coreutils, findutils, grep, sed, curl, ca-certificates, make, file, jq, openssh-client. **RAM-only (initramfs).** Kernel 6.6.134-0-virt; `virtiofs` and `overlay` load from the stock initramfs; **`ext4`/`btrfs` do not**; vsock modules **unverified** |
| App runner | `ui/AIAgentUI/Services/Shell/AgentVMRunner.swift`; `ShellSession.swift` (`vm` request flag, VM branch before `activeRunId`, `vmResult` via `RunCollector`, Stop → `AgentVMRunner.stop`); `ShellWire.runFields` has `"vm"`; `ShellIPCHandler` parses it | Falls back to the host engine when the VM or image is missing, the cwd is outside the granted roots, or the VM errors |
| Signing | `ui/AIAgentUI/App/AIAgentRuntime.entitlements` (only `com.apple.security.virtualization`), applied by `scripts/start_latest_app.sh` (`_sign_and_verify_bundle`) | Stable identity required (never ad-hoc) |
| Launcher | `scripts/start_latest_app.sh` | Subcommands `start`, `frontend` (`--assemble-only`), `backend`, `daemon`, `stop`, `vm-image`, `help`; library mode via `source` |
| Lanes UI | `ui/AIAgentUI/State/ToolLaneBoard.swift`, `ui/AIAgentUI/Views/Components/ToolLanesView.swift` | Lanes by tool type in the chat bubble |

**Measured on the owner's M2 Pro (macOS 27.2):**
- VM up with 4 lanes in about 0.8–0.9 s.
- 4 × 1 s parallel jobs finish in 1.04 s wall.
- A namespace lane starts in under 1 ms.
- The image build takes about 20 s.
- `frontend --assemble-only` takes 58 s cold.

## 1. Owner decisions (binding; verbatim intent)

1. **Three modes, one for the whole app, set only by the owner in the UI:**
   - **Read Only.**
   - **Edit Approved Files** (the granted folders; no cards inside them; undo for every change).
   - **Full Access:** unrestricted, except Touch ID guards for **purchases**, **sending emails or messages**, and **credentials**, applied **everywhere** (computer use, shell, host).
   - Full Access **resets to the last mode on relaunch**.
2. **"VM for everything"**, built from these pieces:
   - **One Linux VM, one kernel; lanes inside it.**
   - **One hidden macOS VM** for Mac-only tools, **kept small** (share the host's Xcode, sparse disks, APFS clones).
   - **Every M-series Mac, macOS 14+.**
   - **Remove the old `sandbox-exec` code, no fallback**, once the VM path is proven.
3. **Elevation:** a privileged helper (`SMAppService` daemon, XPC, answers only the signed app).
4. **Installs:** always keep everything the agent installs.
5. **Bridge:** one `mac` command reaching commands, files, apps and screen, and local services. "Unify it safely, don't complicate."
   - Available in every mode, scaled by the mode.
   - **Only the agent's own literal commands** may use it (one-time tickets).
   - Below Full, `mac <command>` runs on the **hidden Mac**.
6. **Parallel:** every tool; 6 to start, then an auto-adjusting governor; UI = **lanes grouped by tool type**.
7. **Network (Read Only / Edit):** downloads free, **uploads ask** once per host per task.
8. **iOS:** out of scope.
9. **Rollout ("safe now, full later"):** commands that write the owner's folders stay on the host sandbox until **clone-and-land** exists. Then they move to the VM.

## 2. Global constraints

- macOS 14.0 floor (`ui/Package.swift .macOS(.v14)`); Apple silicon only. Features needing newer macOS (ASIF disks) must be gated with `#available` and degrade cleanly.
- Hexagonal rings (`tests/unit/test_architecture_rules.py`): contracts import nothing; core imports only contracts; adapters must not import sibling adapter packages; wiring in `agent_host/main.py`.
- Every tool input is validated against `schemas/*.json`; never route around `tools/executor.py`.
- `CLAUDE.md` **Security Invariants** bind until a task in this plan explicitly amends them (Task J1 only). Read `CLAUDE.md` first.
- Wire contract changes update `docs/shell-protocol.md`. The doc-sync test `tests/unit/test_shell_session_client.py::test_protocol_doc_lists_exactly_the_shell_run_fields` must stay green, so optional fields are sent **only when set**.
- IPC rate limits are per connection: run replies share 2,000 per 10 s; other RPCs get 30 per 10 s. New RPCs must fit.
- The app is signed with a stable identity and **only** `com.apple.security.virtualization` (until G1 adds what the helper needs). Never ad-hoc.
- Audit log: append-only, encrypted, HMAC-chained; audit **before** act. Typed and credential text never goes in the audit log.
- Redaction: the model's text comes from one redaction pass over the RAW output (`RunCollector`/`ShellRedactor`), never from the drawer stream.
- Python 3.13, ruff line length 100; domain value objects are `@dataclass(frozen=True)`; adapters wrap infra exceptions in `AdapterError`.
- The launcher stays macOS `/bin/bash` 3.2 compatible.
- Guest image downloads are pinned by SHA-256 values kept in the repo, never a downloaded checksum file; packages come via signature-checked `apk`; any Python that touches build output runs with `-I`.

## 3. Operating rules for the executing agent (speed AND quality)

- **Work in a worktree** (`git worktree add ../ai-agent-environment-<phase> -b feat/agent-env-<phase> main`). Never switch the main checkout's branch: Codex merges and the owner work there.
- **Codex coordination:**
  - Codex works in `~/Developer/ai-agent-desktop-*` worktrees and **must not merge to `main`**. The Claude session integrates.
  - Before each merge to `main`, merge the latest `codex/desktop-reliability` (all `codex/desktop-*` branches are its ancestors).
  - Skip duplicate or rebased copies (check with `git cherry`) and never merge old work.
  - When both sides fixed the same thing, keep the better design and fold in what only the other covers.
  - Don't rebase anything Codex has.
- **Parallelize tool calls aggressively.** Reads, builds, tests and downloads all run in one message. Long work (`swift build`, the full suites, image builds, VM installs) goes to background shells, and you keep coding meanwhile. No subagents unless the owner allows them.
- **TDD every task:** failing test → minimal code → passing test → commit. Small commits, conventional prefixes, and the `Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>` trailer.
- **Verification before claiming done** (show the real output):
  - **Python:** `poetry run pytest tests --ignore=tests/integration -q -p no:cacheprovider --no-cov` (about 10 min; background it). Then `poetry run ruff check .` and `poetry run mypy agent_host`.
  - **Swift app:** `swift build --package-path ui` and `swift test --package-path ui`. Swift Testing prints skipped suites with ✘; real failures say **"recorded an issue"**. Filter with `awk '/recorded an issue|Test run with/'`.
  - **Runtime:** `swift test --package-path runtime/AgentVM`.
  - **VM end to end:** build and sign the CLI, then run `selftest` (added in A4):
    ```
    cd runtime/AgentVM && swift build -c release
    codesign -s - -f --entitlements agentvm.entitlements "$(swift build -c release --show-bin-path)/agentvm"
    "$(swift build -c release --show-bin-path)/agentvm" selftest
    ```
  - **App packaging without launching:** `scripts/start_latest_app.sh frontend --assemble-only`.
- **Measure the full suite in the main checkout, not a fresh worktree.** Worktrees lack locally built native document helpers, so about 45 document and reader tests fail there even on a clean `main`. Run the full suite in the main checkout after fast-forwarding, or compare against a clean-`main` worktree.
- **Never launch the app or start the owner's processes without asking** (`start_latest_app.sh` with no args launches it). `stop` kills **this checkout's** processes, including your own in-flight launcher runs, so don't run it concurrently with them.
- **Gotchas seen in this project:**
  - **The disk is case-insensitive:** `Sources/agentvm` and `Sources/AgentVM` are the same folder.
  - **Foundation's `resolvingSymlinksInPath()` strips `/private`.** Use `LaneProtocol.realPath` (`realpath(3)`).
  - **`cmd | tee | grep || true` replaces `PIPESTATUS`.** Read `${PIPESTATUS[0]}` before anything else runs.
  - **The project path has spaces.** Shebangs can't hold it; quote everything.
  - **`files` refuses the install folder (D-07).** Tests copy fixtures into `tmp_path` (`sample_files`).
  - **The conftest native-home guard** denies the owner's home to native and WebKit test processes; allow narrow paths when needed.
  - **Alpine `vmlinuz-virt` is EFI zboot.** Extract the gzip payload (offset and size at bytes 8 and 12).
  - **A cold `swift build --package-path ui` takes about 5 min**; incremental about 30 s.
  - **The editor hook nags after many grep or read calls.** Retry; it resets.
- **Security review learnings to apply up front:**
  - Use allowlists, not denylists.
  - Decide on **resolved** paths, re-check at use (no TOCTOU), and open with `O_NOFOLLOW`.
  - Refuse parser differentials: heredocs, `<(…)`, line continuations.
  - Never give the guest a host directory that holds verified artifacts; stage into a fresh directory and copy out only regular single-link files.
  - Pass nothing secret on the kernel command line (`/proc/cmdline` is world-readable).
  - Treat model output as untrusted.
- **Owner checkpoints** (stop and ask) are marked **[OWNER]**.

## 4. Review Focus (cross-task failure modes; each has a test in its owning task)

1. **A command in one lane interfering with another lane or the host channel** (reading another lane's I/O, forging results, reaching the guest agent's secret). Expected: impossible for ordinary lanes, and for privileged installs too (masked, capability-dropped). Tests: A1 (`test_unauthenticated_client_is_rejected`, `test_frame_size_limit`), A3 (`selftest` isolation assertions), A4 (privileged-lane masking assertion).
2. **A write landing outside the granted folder, or planting code the host will run** (symlink in the clone, `.git/hooks/*`, `.envrc`, dotfile, `HEAD` planting, executable bit, rename to an outside path). Expected: refused or carded; never landed silently. Tests: B3 `test_lander_refuses_*` parametrized cases.
3. **The owner editing a file while the agent's command changes the same file.** Expected: a conflict card, no silent overwrite, both versions kept. Test: B3 `test_conflict_when_real_file_changed_since_clone`.
4. **Network egress to private, loopback or metadata addresses, or an unknown upload host, from inside the VM.** Expected: blocked or carded; never a direct NAT path at runtime. Tests: C1 `test_guest_cannot_reach_private_ranges`, `test_unknown_host_asks_once_per_task`; C2 selftest asserts no default route.
5. **Losing the agent environment** (crash mid-install, disk full, owner quits during a commit). Expected: the environment rolls back to the last snapshot; the next start boots cleanly. Tests: D2 `selftest --crash-during-install` and `test_snapshot_rotation_keeps_last_10`.

---

## Phase A — Authenticated vsock guest agent (replaces console lanes)

*Why first:* console lanes can't stream output, separate stdout/stderr, enforce per-run resource limits or attest lane identity, and root (privileged installs) can read every console. Everything later (bridge, network, landing, parallel shell) needs a real channel.

### Task A1: Guest agent `agentd` (Python, runs as root in the guest)

**Files:**
- Create: `runtime/AgentVM/guest/agentd.py` (server, auth, framing, process control)
- Create: `runtime/AgentVM/guest/agentd_protocol.py` (frame codec + message dataclasses; no Linux-only imports so it's unit-testable on macOS)
- Test: `tests/unit/test_agentd_protocol.py`, `tests/unit/test_agentd_server.py` (use `socket.socketpair()` on macOS and inject a fake spawner)

**Interfaces:**
- Produces, as the frame format (both directions): a 4-byte big-endian length, then UTF-8 JSON. Max frame 1 MiB; a larger frame closes the connection.
- Produces these messages (`type` field):
  - **Client → agent:** `hello{lane:int, client_nonce:hex32}`, `auth{mac:hex64}`, `run{run_id:str, command:str, cwd:str, env:{str:str}, user:"lane"|"privileged", timeout_s:float, tickets:[ticket dicts], cgroup:{memory_max:int|null, cpu_weight:int|null}}`, `signal{run_id, sig:"INT"|"TERM"|"KILL"}`.
  - **Agent → client:** `challenge{server_nonce:hex32}`, `ready{lane:int}`, `out{run_id, stream:"o"|"e", data:b64}` (at most 64 KiB per frame), `exit{run_id, code:int|null, signal:int|null, timed_out:bool}`, `error{code:str, message:str}`.
- Auth: `mac = HMAC-SHA256(secret, b"agentd-v1|" + server_nonce + client_nonce + lane.to_bytes(4,'big'))`, compared in constant time. The secret is 32 bytes, read once at start from `/run/agentd/secret` (root `0600`; see A2).
- `user:"lane"` runs as the lane uid in fresh PID/mount/UTS/IPC namespaces, private `/tmp`, cwd as given, `stdin=/dev/null`, process group leader.
- `user:"privileged"` runs as root, but in a mount namespace where `/run/agentd` and `/dev/hvc*` are masked (empty tmpfs bind) and with `CAP_SYS_ADMIN`, `CAP_SYS_PTRACE`, `CAP_SYS_MODULE` and `CAP_SYS_BOOT` dropped (`setpriv --inh-caps=… --bounding-set=…` from util-linux; add `util-linux-misc` to the image).
- Timeouts: SIGINT, then SIGKILL to the process group after 2 s. `signal` maps to the process group.
- `tickets` are exported to the run as env `AGENT_MAC_TICKETS` (JSON).

- [ ] **Step 1: Write failing protocol tests:** `test_round_trip_every_message_type`, `test_frame_size_limit` (1 MiB + 1 → `FrameTooLarge`), `test_truncated_frame_waits` (partial read returns None), `test_auth_mac_matches_spec` (fixed secret and nonces → expected hex computed in-test with `hmac`).
- [ ] **Step 2: Run** `poetry run pytest tests/unit/test_agentd_protocol.py -q --no-cov -p no:cacheprovider`. Expected: FAIL (module missing). Tests import via `sys.path.insert(0, "runtime/AgentVM/guest")`.
- [ ] **Step 3: Implement `agentd_protocol.py`:** `encode(msg: dict) -> bytes`, `FrameReader.feed(data: bytes) -> list[dict]`, `auth_mac(secret: bytes, server_nonce: bytes, client_nonce: bytes, lane: int) -> str`, and `MAX_FRAME = 1 << 20`.
- [ ] **Step 4: Write failing server tests:**
  - `test_unauthenticated_client_is_rejected` (wrong mac → `error{code:"auth"}` and close; no `run` accepted before `ready`).
  - `test_run_streams_and_exits` (fake spawner yields stdout, stderr, exit 3 → `out` frames in order, then `exit{code:3}`).
  - `test_timeout_kills_process_group` (fake clock; `exit{timed_out:true}`).
  - `test_signal_maps_to_process_group`.
  - `test_tickets_exported_to_env`.
  - `test_one_run_at_a_time_per_connection` (a second `run` while one is active → `error{code:"busy"}`).
- [ ] **Step 5: Implement `agentd.py`:**
  - `AgentServer(secret: bytes, spawner: Spawner)` with `async serve(reader, writer)`.
  - `Spawner` protocol `start(run: RunRequest) -> RunningProcess`. The Linux implementation `LinuxSpawner` builds the `unshare`/`setpriv` argv and creates the cgroup at `/sys/fs/cgroup/agentd/lane-<n>/run-<id>` with `memory.max` and `cpu.weight`.
  - `main()` listens on `AF_VSOCK` port `10000 + lane` for `lane in range(N)`, where N comes from `/run/agentd/lanes`.
- [ ] **Step 6: Run both test files.** Expected: PASS. Then `poetry run ruff check runtime/AgentVM/guest tests/unit/test_agentd_*.py`.
- [ ] **Step 7: Commit** `feat(agent-vm): guest agent agentd with authenticated framed protocol`.

### Task A2: Guest image v2: all kernel modules, agent init, `agentd`

**Files:**
- Modify: `runtime/AgentVM/Sources/AgentVMCLI/BuildImage.swift` (steps and packages)
- Modify: `runtime/AgentVM/scripts/build-guest-image.sh` (pin `modloop-virt` SHA-256)
- Create: `runtime/AgentVM/guest/agent-init` (POSIX sh, PID 1 setup)
- Test: `runtime/AgentVM/Tests/AgentVMTests/BuildImageTests.swift` (step list contains the module extraction and the agentd install; no host artifact dir is shared)

**Interfaces:**
- Produces: an image whose `/sbin/agent-init` does six things:
  1. Mount `proc`, `sys`, `devtmpfs`, cgroup2 (`/sys/fs/cgroup`) and a `/run` tmpfs.
  2. `modprobe vsock vmw_vsock_virtio_transport virtiofs overlay ext4`.
  3. Read **one line** from `/dev/hvc0`, the 32-byte secret in hex the host writes at boot, into `/run/agentd/secret` (0600), then `chmod 600 /dev/hvc*`.
  4. Write `/run/agentd/lanes`.
  5. Mount shares, using a `/run/agentd/mounts` file the host also sends over hvc0 as a second line of JSON.
  6. `exec python3 /usr/local/sbin/agentd.py`.
- Kernel command line: `console=hvc0 rdinit=/sbin/agent-init quiet` (**no secrets**).
- Packages added: `util-linux-misc` (`setpriv`), `e2fsprogs`, `squashfs-tools` (builder only).
- Modules: download `modloop-virt` (pinned SHA-256), `unsquashfs` it inside the builder chroot, and copy `lib/modules/6.6.134-0-virt` whole into the image.

- [ ] **Step 1: Failing test** `buildStepsExtractModloopAndInstallAgent` (assert the step names include `"modloop"`, `"agentd"` and `"init"`; assert `config.sharedFolders` is only the fresh staging dir).
- [ ] **Step 2:** `swift test --package-path runtime/AgentVM` → FAIL.
- [ ] **Step 3: Implement** the steps.
  - Fetch the `modloop-virt` URL and SHA-256 next to the kernel in `build-guest-image.sh`. Pin it by computing the hash once, from the exact file downloaded during this task, and committing the value.
  - Copy `guest/agentd.py`, `guest/agentd_protocol.py` and `guest/agent-init` into the staging dir. Install them to `/usr/local/sbin` (mode 0755, root-owned) inside the chroot.
- [ ] **Step 4: Run** the unit test (PASS), then `bash runtime/AgentVM/scripts/build-guest-image.sh "$HOME/Library/Application Support/AIAgent/agentvm"`. Expected: the image is built, the builder log shows `modprobe vsock … OK`, and the log has no `FATAL`.
- [ ] **Step 5: Commit** `feat(agent-vm): image v2 with full kernel modules, agent init and agentd`.

### Task A3: Host vsock lanes in `AgentVM` (replace console lanes)

**Files:**
- Create: `runtime/AgentVM/Sources/AgentVM/AgentdProtocol.swift` (frame codec mirroring `agentd_protocol.py`)
- Create: `runtime/AgentVM/Sources/AgentVM/VsockLane.swift`
- Modify: `runtime/AgentVM/Sources/AgentVM/LinuxMachine.swift`
  - Add `VZVirtioSocketDeviceConfiguration`.
  - Boot handshake over hvc0: write the secret line, then the mounts line, then wait for `agentd` ports.
  - Keep `LaneProtocol` only for the boot console.
- Test: `runtime/AgentVM/Tests/AgentVMTests/AgentdProtocolTests.swift` (byte-for-byte equal to the Python fixtures). Add a fixture `runtime/AgentVM/guest/fixtures/frames.json` that `tests/unit/test_agentd_protocol.py` also asserts.

**Interfaces:**
- Produces: `public final class LinuxMachine`. Keep the `Configuration` fields and add `secret: Data` (generated per boot with `SecRandomCopyBytes`).
  - `public func run(_ command: String, lane: Int, cwd: String, env: [String:String] = [:], user: LaneUser = .lane, timeout: Double, tickets: [Data] = [], onOutput: @Sendable (LaneStream, Data) -> Void) async throws -> CommandResult`
  - `public func signal(lane: Int, _ sig: LaneSignal)`
  - `public enum LaneUser { case lane, privileged }`, `public enum LaneStream { case stdout, stderr }`, `public enum LaneSignal: String { case int = "INT", term = "TERM", kill = "KILL" }` (raw value = the agentd `signal.sig` field)
  - `CommandResult` gains `signal: Int32?`; `output` becomes stdout+stderr in arrival order (for `RunCollector`).
- Consumes: the A1 protocol and the A2 image.

- [ ] **Step 1: Failing tests** `framesMatchPythonFixtures`, `authMacMatchesPython` (same fixture vectors).
- [ ] **Step 2: Run** `swift test --package-path runtime/AgentVM` → FAIL.
- [ ] **Step 3: Implement** the codec and `VsockLane`. Connect with `VZVirtioSocketDevice.connect(toPort:)` on the VM's queue, handshake, then do one run at a time per lane. Keep `acquireLane`/`releaseLane`, and keep `interrupt(lane:)` as `signal(lane:, .int)`.
- [ ] **Step 4: Add `agentvm selftest`.** It boots, runs these assertions, prints `SELFTEST PASS`, and exits non-zero on any failure:
  1. Parallel: 4 × `sleep 1` finish in < 2 s wall.
  2. Exit codes and separate streams: `exit 7` with stderr.
  3. Isolation: `id -u` ≠ 0 for `.lane`, and `cat /dev/hvc0` is denied.
  4. A privileged run: `cat /run/agentd/secret` fails and `mount -t devtmpfs x /mnt` fails.
  5. Timeout kills: `sleep 30` with a 1 s timeout → `timed_out`.
  6. Signal: INT during `sleep 30` → signal 2.
  7. A read-only share refuses writes.
  8. `python3 -c 'print(6*7)'` → `42`.
- [ ] **Step 5: Run** `selftest` (build and sign as in §3). Expected: `SELFTEST PASS`.
- [ ] **Step 6: Commit** `feat(agent-vm): authenticated vsock lanes; selftest`.

### Task A4: Switch the app to vsock lanes and stream output

**Files:**
- Modify: `ui/AIAgentUI/Services/Shell/AgentVMRunner.swift`
  - Feed `onOutput` chunks into the session's `onOutput`, so the drawer streams live.
  - The final `RunCollector` gets the raw bytes in order.
  - Stop maps to `signal(lane:, .int)`, then `.kill` after the grace period.
- Modify: `ui/AIAgentUI/Services/Shell/ShellSession.swift` (`vmResult` takes `signal`)
- Test: `ui/Tests/AIAgentUITests/ShellTests/AgentVMRunnerTests.swift` (pure helpers); the e2e coverage is A3's `selftest`.

**Interfaces:**
- Consumes: `LinuxMachine.run(…onOutput:)`, `signal(lane:_:)`.
- Produces: unchanged `AgentVMRunner.run(runId:command:cwd:allowedRoots:timeout:) -> Output?`, plus `Output.signal: Int32?`.

- [ ] **Step 1: Failing test** `vmOutputStreamsAndRedactsOnce`. Make the collector injectable: feed two chunks and assert that `modelOutput` equals one redaction pass over their concatenation.
- [ ] **Step 2–4:** Implement, then run `swift test --package-path ui --filter AgentVMRunner` until it PASSES, then `swift build --package-path ui`.
- [ ] **Step 5: Commit** `feat(shell): stream VM lane output; signals for Stop`.

---

## Phase B — Clone-and-land (Edit mode writes through the VM, with undo)

*Design:* each granted root R is cloned once per task with `clonefile(2)` into `~/Library/Caches/com.aiagent.AIAgentApp/workspaces/<task_id>/<n>`. The clone is mounted **read-write at R's own path** in the guest. After every command, the app reports what changed in the clone. The **backend** lands each change into R through the same rules `files` applies, journaled with undo. If R is on another volume (`EXDEV`), writes for R stay on the host engine.

### Task B1: Workspace cloner (app)

**Files:**
- Create: `ui/AIAgentUI/Services/Shell/ClonedWorkspace.swift`
- Test: `ui/Tests/AIAgentUITests/ShellTests/ClonedWorkspaceTests.swift` (real `clonefile` on temp dirs)

**Interfaces:**
- Produces:
  - `final class ClonedWorkspace`, created with `init(taskId: String, roots: [URL], base: URL) throws` using `clonefile(src, dst, CLONE_NOFOLLOW | CLONE_NOOWNERCOPY)`.
  - `var clones: [(real: String, clone: String)]`.
  - `func fingerprint(relative: String, inRoot: Int) -> FileFingerprint?` (dev, inode, size, mtime_ns, mode; recorded at clone time for conflict checks).
  - `func refresh(relativePaths: [String], root: Int) throws` (re-clones files the owner changed in R while the task runs; uses `clonefile` per file, refuses symlinks).
  - `func discard()`.
- `base` = `~/Library/Caches/com.aiagent.AIAgentApp/workspaces`, created mode 0700. Every path is checked with `LaneProtocol.realPath`, and no component may be a symlink.

- [ ] **Step 1: Failing tests:**
  - `cloneIsInstantAndIndependent`: write in the clone, the real file is unchanged.
  - `crossVolumeRootReportsUnsupported`: an injected `clonefile` returning `EXDEV` → `.unsupported`.
  - `symlinkRootIsRefused`.
  - `fingerprintChangesWhenOwnerEdits`.
- [ ] **Step 2–4:** Implement; run `swift test --package-path ui --filter ClonedWorkspace` until it PASSES.
- [ ] **Step 5: Commit** `feat(shell): APFS-cloned task workspaces`.

### Task B2: Change collection (app)

**Files:**
- Create: `ui/AIAgentUI/Services/Shell/WorkspaceChangeCollector.swift` (FSEvents on each clone root during a run; on `MustScanSubDirs`/overflow, a bounded rescan comparing clone vs real by (size, mtime_ns, mode, type))
- Test: `ui/Tests/AIAgentUITests/ShellTests/WorkspaceChangeCollectorTests.swift`

**Interfaces:**
- Produces: `struct WorkspaceChange: Codable, Equatable { let root: Int; let relative: String; let kind: Kind /* upsert | delete */; let isDirectory: Bool; let isSymlink: Bool; let executable: Bool; let size: Int64 }`, plus `func collect(since token: FSEventStreamEventId) -> [WorkspaceChange]` (deduplicated, sorted, max 50,000; above that, one `tooMany` change that forces a card).
- The guest never reports changes; only the host observes the clone, so a lying guest can't hide one.

- [ ] **Step 1: Failing tests:** `createModifyDeleteAreReported`, `renameIsDeletePlusUpsert`, `symlinkCreatedInCloneIsFlagged`, `overflowFallsBackToRescan`.
- [ ] **Step 2–4:** Implement; the tests PASS.
- [ ] **Step 5: Commit** `feat(shell): host-observed workspace changes`.

### Task B3: Lander (backend) — the only path from a clone into a real folder

**Files:**
- Create: `agent_host/adapters/tools/shell/lander.py`
- Modify: `agent_host/adapters/tools/files/protected.py` only if a helper is missing. **Reuse** `protected_entry`, `protected_destination`, `live_git_hook`, `hook_in_unit`, `git_repo_of`, `strip_exec_bits`.
- Modify: `agent_host/adapters/tools/files/undo.py`. **Reuse** `UndoStore.add` and `fingerprint`.
- Test: `tests/unit/test_shell_lander.py`

**Interfaces:**
- Produces:
  - `@dataclass(frozen=True) class Change: root: int; relative: str; kind: Literal["upsert","delete"]; is_dir: bool; is_symlink: bool; executable: bool; size: int`
  - `@dataclass(frozen=True) class Landed: relative: str; action: str; undo_token: str | None`
  - `@dataclass(frozen=True) class Refused: relative: str; reason: str; needs_card: bool`
  - `@dataclass(frozen=True) class Conflict: relative: str`
  - `class Lander` with:
    - `__init__(self, *, home: Path, undo: UndoStore, trash_dir: Path, workspaces_base: Path)`
    - `land(self, *, real_root: Path, clone_root: Path, changes: Sequence[Change], baseline: Mapping[str, tuple], task_id: str) -> LandingReport`
  - `LandingReport(landed: tuple[Landed,...], refused: tuple[Refused,...], conflicts: tuple[Conflict,...])`
- Rules, in order. Every check is on **resolved** paths, fd-relative with `O_NOFOLLOW` on every component:
  1. `clone_root` must be under `workspaces_base` and owned by the user; `real_root` must be a granted root.
  2. A symlink in the clone is **never landed** → `Refused(needs_card=False, reason="symlinks are not created")`.
  3. Protected entries (`.git` internals outside the 77j allowlist, hooks, `.envrc`/`.direnv`, home dotfiles, `HEAD` planting per 84a) → `Refused(needs_card=True)`. These land only after an owner card, via the files apply flow.
  4. Conflict: if the real file's current `fingerprint` ≠ `baseline[relative]` → `Conflict`.
  5. Upsert: copy bytes clone → temp file in the real dir → `fsync` → `rename` over. The executable bit is kept only if the real file already had it; a new executable → strip and report. Record undo (original moved to `trash_dir`; never a hard delete).
  6. Delete → move the real file to `trash_dir` with an undo record.
  7. Directories are created with mode 0755.
  - Build outputs (`node_modules`, `.build`, `DerivedData`, `__pycache__`, `dist`, `.venv`) land in bulk: a single undo record per top-level directory.
- Every landed op is recorded in the task journal (`TaskJournal.record_file_ops`) by the caller (B4).

- [ ] **Step 1: Failing tests** (parametrized where noted):
  - `test_lander_lands_new_and_modified_files_with_undo`
  - `test_lander_refuses_symlink_in_clone`
  - `test_lander_refuses_[git_hook|envrc|dotfile|git_config|bare_repo_head]`
  - `test_lander_refuses_path_escaping_root` (`../`, absolute, symlinked parent)
  - `test_conflict_when_real_file_changed_since_clone`
  - `test_delete_moves_to_trash_with_undo`
  - `test_new_executable_bit_is_stripped`
  - `test_clone_root_outside_workspaces_base_is_refused`
  - `test_bulk_build_output_single_undo`
- [ ] **Step 2: Run** `poetry run pytest tests/unit/test_shell_lander.py -q --no-cov -p no:cacheprovider` → FAIL.
- [ ] **Step 3: Implement** `lander.py`. Use `os.open(..., os.O_NOFOLLOW | os.O_DIRECTORY)` per path component and `os.openat`-style relative opens via `dir_fd`.
- [ ] **Step 4: Run** → PASS. Then `poetry run ruff check agent_host/adapters/tools/shell/lander.py` and `poetry run mypy agent_host`.
- [ ] **Step 5: Commit** `feat(shell): lander lands VM workspace changes through the file rules with undo`.

### Task B4: Wire Edit-mode writes through the VM

**Files:**
- Modify: `agent_host/adapters/tools/shell/plugin.py`
  - Add a new eligibility `vm="edit"` (wire value `"edit"`, vs `true` for read-only): the command is portable, not network, not background, not privileged, not git-argv, and every write target is inside the granted roots.
  - **The decision may now be card-free for writes inside the folders in Edit mode**, but only once Phase E exists. Until then keep the card decisions unchanged and only change *where* the run happens.
- Modify: `agent_host/adapters/tools/shell/session_client.py` (payload `vm: "edit"`), `docs/shell-protocol.md` (§2.1 `vm` row: `true | "edit"`; §3.2 `shell.done.vm_changes`), `ui/AIAgentUI/Services/Shell/ShellWire.swift`, `ShellIPCHandler.swift`, `ShellSession.swift`
- Modify: `ui/AIAgentUI/Services/Shell/AgentVMRunner.swift`. For `edit`, mount the task's clones read-write at their real paths. Collect changes and return them in `ShellRunResult.vmChanges`, sent as `shell.done.vm_changes` (a list of B2 `WorkspaceChange` dicts, max 50,000).
- Modify: the backend `shell.done` handling calls `Lander.land` and records `TaskJournal.record_file_ops`. The model's result says "N changes landed; M need your approval; K conflicts".
- Tests:
  - `tests/unit/test_shell_vm_routing.py` (edit eligibility).
  - `tests/unit/test_shell_session_client.py` (doc-sync: `vm_changes` documented).
  - `tests/unit/test_shell_edit_landing.py` (fake app `shell.done` with changes → lander called, journal records, model text).
  - `ui/Tests/AIAgentUITests/ShellTests/AgentVMRunnerTests.swift` (edit mounts are rw clones; read-only stays ro).

- [ ] **Step 1: Failing tests** as listed.
- [ ] **Step 2–4:** Implement; run the four test files until they PASS. Then `selftest --edit-workspace <tmp>`: a VM run writes a file in the clone, and the backend lander (driven by a small CLI harness `poetry run python -I -m agent_host.adapters.tools.shell.lander --selftest <real> <clone>`) lands it.
- [ ] **Step 5: Commit** `feat(shell): Edit-mode writes run in the VM and land with undo`.

### Task B5: Undo and conflict UI

**Files:**
- Modify: the timeline row and receipt views that render file ops from the task journal (find them with `rg -n "record_file_ops|FileOpEntry" ui agent_host`). Add **"N changes landed · View Changes · Undo"** and a conflict card with **Keep Yours / Take Agent's / Show Diff** (equal-weight buttons; Esc = Keep Yours).
- Test: `ui/Tests/AIAgentUITests/Redesign/…` snapshot or model tests next to the existing receipt tests.

- [ ] **Steps:** failing model tests (`landedRowShowsUndo`, `conflictCardDefaultsToKeepYours`) → implement → PASS → commit `feat(ui): landed changes row and conflict card`.

**[OWNER] checkpoint after Phase B:** launch the app (`./scripts/start_latest_app.sh`) and ask the agent to edit a file in a granted folder. Confirm the "changes landed · Undo" row appears, Undo restores the file, and planting `.git/hooks/pre-commit` produces a card.

---

## Phase C — Guarded network inside the VM

*Design:*
- **No NAT at runtime.** The guest runs `agent-netd`, which listens on `127.0.0.1:3128` and tunnels each connection over vsock port 9000 to the host app.
- The app hands each tunnel to the backend egress proxy (reuse `agent_host/adapters/tools/shell/egress_proxy.py` `EgressProxy`/`_ScopedProxy`, which already does DoH resolution, private-IP refusal and redirect re-checks).
- Lanes get `HTTP_PROXY`, `HTTPS_PROXY` and `ALL_PROXY` = `http://127.0.0.1:3128`, plus `NO_PROXY=` (empty).

### Task C1: Host policy and proxy for VM egress

**Files:**
- Create: `agent_host/adapters/tools/shell/vm_egress.py` (`VmEgressPolicy`, `VmEgressProxy`)
- Test: `tests/unit/test_vm_egress.py`

**Interfaces:**
- Produces:
  - `class VmEgressPolicy`, constructed with `__init__(self, *, mode: AccessMode, free_hosts: frozenset[str], approve: Callable[[str], Awaitable[bool]])` and providing `async allow(self, host: str, task_id: str) -> bool`.
  - The `free_hosts` default is exactly this set: `pypi.org, files.pythonhosted.org, registry.npmjs.org, crates.io, static.crates.io, index.crates.io, proxy.golang.org, sum.golang.org, dl-cdn.alpinelinux.org, github.com, codeload.github.com, objects.githubusercontent.com, raw.githubusercontent.com`.
  - Any other host in Read Only or Edit → one card per host per task (`approve`). Full → always allowed.
  - **Note:** CONNECT tunnels are opaque TLS, so "uploads ask" is enforced **per host**, not per request (open decision O1).
- `class VmEgressProxy` wraps `EgressProxy` semantics (`SSRFProxy` checks, private/loopback/metadata refusal before dialing, redirect re-check). It exposes `async handle(stream)` for one tunnelled client connection.

- [ ] **Step 1: Failing tests:**
  - `test_free_host_allowed_without_card`
  - `test_unknown_host_asks_once_per_task` (approve called once for two requests in the same task, again for a new task)
  - `test_full_mode_allows_any_public_host`
  - `test_guest_cannot_reach_private_ranges` (10/8, 127/8, 169.254.169.254, ::1, fc00::/7 → refused even in Full)
  - `test_redirect_to_private_is_refused`
- [ ] **Step 2–4:** Implement; run `poetry run pytest tests/unit/test_vm_egress.py` until it PASSES.
- [ ] **Step 5: Commit** `feat(shell): guarded egress policy for the agent VM`.

### Task C2: Guest tunnel and app relay

**Files:**
- Create: `runtime/AgentVM/guest/agent-netd.py` (asyncio TCP listener → vsock 9000; per-connection header `{"lane":n}` authenticated with the agentd secret, the same HMAC as A1)
- Modify: `agent-init` (start `agent-netd`; no default route)
- Modify: `AgentVM` (`VZVirtioSocketListener` on 9000) and `AgentVMRunner` (relay each accepted tunnel to the backend over a new IPC stream `vm.egress.open`). **Or** run `VmEgressProxy` inside the app process if IPC streaming is too costly. Decide by measuring one `pip download` of a 50 MB wheel: the IPC path must reach ≥ 80% of the direct throughput.
- Modify: `agentd` (inject the proxy env into lanes)
- Tests: `tests/unit/test_agent_netd.py` (header auth, framing, with socketpair); the `selftest` assertions `pip download requests` and `npm view left-pad` succeed, `curl http://169.254.169.254` fails, and `ip route` shows no default route.

- [ ] **Steps:** failing tests → implement → `selftest --network` PASS → commit `feat(agent-vm): network through the guarded proxy`.

---

## Phase D — Persistent environment (installs survive)

*Design:*
- `~/Library/Application Support/AIAgent/agentvm/env.img` is a sparse raw disk (default 40 GB logical). It uses ASIF on macOS 26+ (`#available`) and plain sparse raw otherwise.
- `agent-init` mounts `/dev/vda` as ext4. On first boot, or when the image version differs, it creates the filesystem and copies the initramfs root in.
- It then `switch_root`s into it with `agentd` from the disk (keep a copy of `agentd` in the initramfs for recovery).
- Installs (`apk`/`pip`/`npm -g`/`cargo install`/`go install`) take the scheduler's `ClaimKind.ENVIRONMENT` WRITE claim and run as `user:"privileged"`.
- Before each install, the host APFS-clones `env.img` into `snapshots/<ts>.img` (last 10 kept).

### Task D1: Disk, first-boot install, `switch_root`

**Files:** modify `agent-init`, `LinuxMachine` (`VZVirtioBlockDeviceConfiguration` with `VZDiskImageStorageDeviceAttachment`, `readOnly:false`), and `AgentVMRunner` (env image path). Test: `selftest --persist` (install `cowsay` via apk, reboot the VM, `cowsay` still exists).

- [ ] **Steps:** failing selftest assertion → implement → PASS → commit `feat(agent-vm): persistent environment disk`.

### Task D2: Snapshots, rollback and crash safety

**Files:**
- Create: `runtime/AgentVM/Sources/AgentVM/EnvironmentSnapshots.swift` (`snapshot() throws -> URL`, `rollback(to:) throws`, `prune(keep: 10)`, `clonefile` based; only while the VM is stopped or the disk is synced via an agentd `sync` message)
- Modify: the backend install classification. Reuse the shell classifier: `apk add`, `pip install` without `--target` into the project, `npm i -g`, `cargo install`, `go install` → `ClaimKind.ENVIRONMENT` WRITE.
- Tests: `EnvironmentSnapshotsTests` (`test_snapshot_rotation_keeps_last_10` analogue in Swift: `snapshotRotationKeepsLast10`, `rollbackRestoresPreviousDisk`); `selftest --crash-during-install` (kill the VM mid-install → the next boot rolls back to the pre-install snapshot and boots clean).

- [ ] **Steps:** failing tests → implement → PASS → commit `feat(agent-vm): environment snapshots and rollback`.

### Task D3: Settings › Environment

**Files:** new view under `ui/AIAgentUI/Views/Settings/` (follow the existing Settings 1a structure). It shows:
- disk used (macOS VM / Linux env / caches / snapshots);
- installed packages with Remove;
- Environment history with Roll Back…;
- Free Space (caches and suspend files only; never installs);
- tools at once (Auto/Fixed);
- memory (Auto/Limit…).

The copy must match `docs/design/agent-environment/index.html` §Settings. Tests: model tests for the numbers and actions.

- [ ] **Steps:** failing model tests → implement → PASS → commit.

---

## Phase E — Three access modes (enforced everywhere)

### Task E1: Access state and wire

**Files:**
- Create: `agent_host/adapters/storage/access_state.py`. A sealed document using the existing sealed storage (see `ebafe04` "Centralize sealed document storage and purpose keys"). Purpose `access`, AAD `access:v1`. Fields `{schema_version, mode, last_non_full_mode}`.
- Modify: IPC handlers: `access.get`, and `access.set{mode}` (UI-only per D-21). Entering `full` requires a verified owner-auth claim (`OwnerAuthVerifier.verify`, Phase 8 signed owner auth). Emit the event `access.changed`.
- On backend start, `full` becomes `last_non_full_mode` (owner decision: resets on relaunch).
- Tests:
  - `tests/unit/test_access_state.py`: `test_full_resets_on_restart`, `test_set_full_requires_owner_auth`, `test_access_set_refused_from_model_path`, `test_sealed_roundtrip`.

- [ ] **Steps:** failing tests → implement → PASS → commit `feat(access): sealed access mode with owner-only switching`.

### Task E2: Enforcement

**Files:** `agent_host/core/orchestrator.py` (the current mode is passed into tool contexts), `adapters/tools/shell/plugin.py`, `adapters/tools/files/plugin.py`, `agent_host/computer_use/guard.py`, `agent_host/core/access_policy.py` (already the table).

**Rules:**
- **Shell:**
  - Read Only → only `vm: true` read-only runs; anything else is refused with `decide(...).reason`.
  - Edit → `vm: "edit"` with no card inside the folders; outside the folders → refused with a "Grant this folder" hint.
  - Full → host (Phase G) or today's engine without cards except the harm guards.
- **Files:** Read Only refuses apply. Edit applies inside the folders with no card. Full applies anywhere except the guards.
- **Computer use:**
  - Read Only → `read_screen` only.
  - Edit → approved apps.
  - Full → skip **every** `GuardCategory` except `PURCHASE`, `SEND_SUBMIT` and `CREDENTIAL`, which keep Touch ID (`OWNER_AUTH_CATEGORIES` membership must include those three in Full).
- **Harm guards in Full for shell and host:** `classify_command_harm` → `Verdict.TOUCH_ID` card with `requires_owner_auth=True`.

**Tests:** `tests/unit/test_access_enforcement.py`, parametrized over (mode, tool, action) → expected verdict, covering every `Capability` row in `_TABLE`, plus `test_full_access_keeps_three_guards_in_computer_use`.

- [ ] **Steps:** failing tests → implement → PASS → full Python suite in the main checkout → commit `feat(access): enforce the three modes across tools`.

### Task E3: Mode pill, Full Access sheet, indicator

**Files:** composer pill next to Mode (`ui/AIAgentUI/Views/…` composer), a Full Access sheet (copy verbatim from the design site §"Mode pill and Full Access"; Touch ID button; Cancel/Turn On equal width; Esc cancels; Return does nothing), a red pill and a menu bar dot while Full, and Settings › Access. Tests: model tests for the transitions (down = instant; into Full = owner auth) and copy.

- [ ] **Steps:** failing model tests → implement → PASS → `swift test --package-path ui` → commit.

**[OWNER] checkpoint after Phase E:** switch modes in the app; confirm Read Only refuses an edit, Edit lands an edit without a card, and Full asks Touch ID only for the guards.

---

## Phase F — `mac` bridge executor

### Task F1: Tickets on the wire

**Files:** `plugin.py` (mint `TicketBook.mint_for_command(plan.executed, run_id=, lane_id=)` when `vm` is set and the command contains `mac`; refuse with the `DynamicMacCall` message otherwise), `session_client.py` (payload `mac_tickets` only when non-empty), `docs/shell-protocol.md`, and the app wire (`ShellWire`/`ShellIPCHandler`) passing `tickets` into the agentd `run`.

**Interfaces:** the `TicketBook` key is per backend process (`secrets.token_bytes(32)`); `lane_id` is the VM lane index as a string; `revoke_all()` on owner Stop and ⌘⌥Esc.

**Tests:** `test_mac_tickets_minted_for_literal_calls_only`, `test_dynamic_mac_call_refused_before_run`, the doc-sync test.

- [ ] **Steps:** failing tests → implement → PASS → commit.

### Task F2: Guest `mac` command and lane-attested relay

**Files:**
- Create: `runtime/AgentVM/guest/mac` (Python, installed at `/usr/local/bin/mac`). It reads `AGENT_MAC_TICKETS`, picks the ticket whose `argv_digest` matches its own argv, connects to `/run/mac.sock`, sends `{argv, ticket}`, streams the reply, and exits with the remote code.
- Modify: `agentd`. For each run, bind a unix socket into the run's mount namespace at `/run/mac.sock`. agentd **stamps the lane id itself** (attested, never from the caller) and forwards `{lane, argv, ticket}` over vsock 9100 to the host.

**Tests:** `tests/unit/test_guest_mac_cli.py` (ticket selection by digest; no ticket → exit 126 with "mac: this call was not in the agent's command"); `selftest --bridge` (a third-party script calling `mac open x` without a ticket is refused).

- [ ] **Steps:** failing tests → implement → PASS → commit.

### Task F3: Host bridge service and executors

**Files:**
- Create: `ui/AIAgentUI/Services/Bridge/MacBridgeService.swift` (vsock listener 9100 → backend RPC `bridge.redeem{ticket, lane, argv}` → the backend redeems (`TicketBook.redeem`) and routes (`mac_bridge.route(mode, argv, is_read_only=, inspect_path=)`) → returns `BridgeDecision` (+ `OpenPlan`) → the app executes)
- Create: `ui/AIAgentUI/Services/Bridge/HostActionExecutor.swift`:
  - `OpenKind.webPage`: `NSWorkspace.open(url)`, http(s) only.
  - `viewCopy`: re-check `PathFacts` at use, open `O_NOFOLLOW`, copy to `~/Library/Caches/com.aiagent.AIAgentApp/view-copies/<uuid>/`, open the copy.
  - `reveal`: `NSWorkspace.activateFileViewerSelecting`.
  - `clipboard` write.
  - `notify` via `UNUserNotificationCenter`.
  - `port N`: a vsock↔TCP forwarder to `127.0.0.1:N`, scoped to the task; closed on task end.
- Create: the backend `agent_host/adapters/ipc/bridge_handlers.py` (`bridge.redeem`, with audit before act and the harm guard → Touch ID card).
- `inspect_path` implementation: the backend computes `PathFacts` with `os.lstat` walking each component (`symlink_in_path`), `os.access` and mode bits (`executable`), `is_dir`, bundle detection (a directory whose suffix is in the macOS bundle-extension set, or containing `Contents/Info.plist`), and `inside_granted` against the realpath of the allowed roots.

**Tests:** `tests/unit/test_bridge_redeem.py` (forged, expired, reused or wrong-lane ticket refused; Edit `open -a Terminal` refused; Edit `open report.pdf` → `VIEW_COPY`; Full `sudo` → `HOST_ROOT`; the harm guard needs owner auth); Swift `HostActionExecutorTests` (`viewCopyRechecksAtUse`: swap the file for a symlink between plan and use → refused).

- [ ] **Steps:** failing tests → implement → PASS → commit `feat(bridge): mac bridge executor`.

---

## Phase G — Privileged helper + Full Access host execution

### Task G1: Helper target and registration

**Files:**
- Create: SwiftPM executable `AIAgentHelper` (in `ui/Package.swift` or a new `runtime/Helper` package)
- Create: `ui/AIAgentUI/App/LaunchDaemons/com.aiagent.helper.plist` (`MachServices` `com.aiagent.helper.xpc`, `BundleProgram Contents/MacOS/AIAgentHelper`)
- Modify: `scripts/start_latest_app.sh` (`_assemble_bundle` copies the helper and plist to `Contents/Library/LaunchDaemons`; `_sign_and_verify_bundle` signs the helper with the same stable identity before the app)
- Create: a Settings › Access "Enable Full Access helper" action using `SMAppService.daemon(plistName:).register()`, with the System Settings › Login Items approval guidance

**Interfaces:**
- The XPC listener calls `NSXPCListener.setConnectionCodeSigningRequirement("identifier \"com.aiagent.AIAgentApp\" and anchor apple generic and certificate leaf[subject.OU] = \"<TEAM_ID>\"")`. Read `TEAM_ID` from the signing identity at build time and embed it in the helper's Info.plist.

**Tests:** a launcher contract test (the helper is signed before the app; refuse an ad-hoc identity), and Swift tests for the requirement string builder.

**[OWNER]:** approve the helper in System Settings; may need a Developer ID or Apple Development identity with a team. **Verify `SMAppService.daemon` registration with the owner's current identity first (spike S4, 1 h time-box).**

- [ ] **Steps:** S4 spike → failing tests → implement → `frontend --assemble-only` verifies the helper signature → commit.

### Task G2: Full token and host execution

**Interfaces:**
- **Full token** = `{mode:"full", issued_at, expires:"process-lifetime", epoch}`, signed by the owner-auth key on Touch ID (Phase 8). The helper verifies the signature, the epoch and that the app is still running (it's the XPC peer). The helper keeps a revocation epoch; ⌘⌥Esc, leaving Full or the app quitting each increment it.
- **Helper API (XPC):**
  - `runHost(argv: [String], cwd: String, asRoot: Bool, env: [String:String], token: Data, reply: stream)`
  - `stop(runId:)`
  - `createRestorePoint() -> String` (`tmutil localsnapshot`)
  - `restoreFile(snapshot:path:)`
- Runs as the owner (`posix_spawn` after `setuid(owner)`) unless `asRoot`; audited via the app → backend before execution; process-group kill on stop.
- **Routing:** in Full, `mac <command>` → `BridgeRoute.HOST` → helper; `mac sudo …` → `HOST_ROOT`.

**Tests:** helper unit tests with an injected spawner; a backend test that Full + harm guard → Touch ID card before `runHost`.

- [ ] **Steps:** failing tests → implement → PASS → **[OWNER]** run a Full Access `mac sudo softwareupdate -l` → commit.

---

## Phase H — Hidden macOS VM (Mac-only tools)

### Task H1: Spike S1/S5 (time-box 3 h, go/no-go)

Steps:
1. `VZMacOSRestoreImage.fetchLatestSupported` → download the IPSW (about 15 GB; run in the background) → `VZMacOSInstaller`.
2. Boot headless.
3. VirtioFS share `/Applications/Xcode.app` read-only (`VZVirtioFileSystemDeviceConfiguration.macOSGuestAutomountTag`) → in the guest, `sudo xcode-select -s "/Volumes/My Shared Files/Xcode.app"` → `xcodebuild -version` → build a 1-file macOS app.
4. Measure the disk footprint (raw sparse vs ASIF) and suspend/resume (`saveMachineStateTo`/`restoreMachineStateFrom`).

Record the result in the spec. **If Xcode over VirtioFS fails → [OWNER] decision O2.**

### Task H2: `MacMachine` + guest agent

**Files:**
- Create: `runtime/AgentVM/Sources/AgentVM/MacMachine.swift` (`VZMacPlatformConfiguration`, persisted `hardwareModel`, `machineIdentifier`, `auxiliaryStorage`)
- Create: a Swift guest agent `runtime/AgentVM/Sources/AgentdMac/main.swift` (the same frame protocol as A1 over vsock; installed into the guest via a one-time share), plus process groups, `cwd` and env
- Lanes = process groups as the guest user; max 2 macOS VMs (Apple licence); lazy creation; suspend after 5 min idle.

**Tests:** protocol fixtures shared with A1/A3; `selftest --mac` (`sw_vers`, `xcodebuild -version`).

### Task H3: Routing

- Below Full: `mac <command>` → hidden Mac (`BridgeRoute.HIDDEN_MAC`), with the granted folders shared at the same paths (read-only, or Edit clones).
- Full: host via the helper.
- A Mac-only program typed without `mac` gets the hint "prefix with mac".

**Tests:** `test_route_mac_only_programs_to_hidden_mac_below_full`.

---

## Phase I — Parallel for the remaining tools + governor in the UI

### Task I1: Parallel `files` read, find and info

**Files:** `agent_host/core/parallel_tools.py` (`PARALLEL_SAFE_TOOLS` gains `files` for actions `read|find|info`), `orchestrator.py` (route through the same sensitive-read card path as the serial `files` branch, `execute_files`; cards may appear concurrently, and each must carry its own `approval_id`). **Tests:** `test_parallel_files_reads_card_each_sensitive_path`, `test_parallel_batch_mixed_web_and_files`.

### Task I2: Parallel shell in the VM

**Files:** `session_client.py` / `plugin.py` (VM runs don't take the per-chat session lock; they take `ResourceClaim`s from the classifier's write targets through `ToolScheduler`); `AgentVMRunner` lane pool size from the governor. **Tests:** `test_vm_runs_in_one_chat_run_concurrently`, `test_write_claims_serialize_overlapping_paths`.

### Task I3: Governor → VM

The governor's limit sets the lane count and VM memory (balloon via `VZVirtioTraditionalMemoryBalloonDevice.targetVirtualMachineMemorySize`). **Tests:** a Swift unit test for the mapping; a Python test that a `governor` event is emitted to the UI lanes header.

---

## Phase J — Retire `sandbox-exec` (owner sign-off required)

### Task J1: Remove the old engine and update the invariants

**Preconditions:**
- **[OWNER] sign-off.**
- Phases A–I are green.
- `selftest` (all flags) passes on **an M1 with macOS 14** and on the owner's M2 Pro.
- One week of daily use without a host-engine fallback in the logs.

**Files:**
- Delete: `ui/AIAgentUI/Services/Shell/SandboxProfile.swift` and the `sandbox-exec` run path in `ShellSession.swift` / `DisclaimedSpawn.swift` (keep what computer use's `ComputerUseShell` still needs, or move it to the VM as well).
- Modify: `CLAUDE.md` §Security Invariants (rewrite the `shell` bullet for the VM, lanes, bridge, modes and helper), `docs/shell-protocol.md`, and the tests that assert sandbox profiles (grep `SandboxProfile`).
- Every remaining host-engine fallback becomes an explicit refusal ("The agent environment is unavailable: Repair Environment").

**Tests:** full Python and Swift suites; `selftest` everything; `frontend --assemble-only`.

---

## 5. Dependency graph and parallelization

```
A1 ─┬─ A2 ─ A3 ─ A4 ─┬─ B1 ─ B2 ─ B3 ─ B4 ─ B5
    │                ├─ C1 ─ C2
    │                ├─ D1 ─ D2 ─ D3
    │                └─ F1 ─ F2 ─ F3 ─ (G2 needs G1)
E1 ─ E2 ─ E3   (independent of A; E2's shell rules use B4 for Edit)
G1 (spike S4 first) ─ G2
H1 (spike, start the IPSW download on day 1 in the background) ─ H2 ─ H3
I1 (independent) ; I2 needs A4 ; I3 needs A4
J1 last
```

Start these on day 1, in parallel tool calls:
- the H1 IPSW download (long);
- the G1/S4 spike (needs the owner's approval click);
- E1 (pure backend);
- A1 (pure Python).

## 6. Open decisions for the owner (ask with AskUserQuestion when you reach them)

- **O1 (Phase C):** HTTPS CONNECT is opaque, so "uploads ask" can only be per *host*. Accept "known package/CDN hosts free; any other host asks once per task" (recommended), or require a card for every non-GET-able destination?
- **O2 (Phase H):** if Xcode can't run from a VirtioFS share in the hidden Mac, either install Xcode inside the hidden Mac (+~40 GB), or run Mac-only tools on the host (sandboxed below Full; helper in Full).
- **O3 (Phase G):** `SMAppService` daemons may require a Developer ID / team-backed identity. OK to create one, or keep Full Access limited to the user-level engine until then?
- **O4 (Phase D):** the default environment disk budget (40 GB logical, sparse) and the snapshot count (10).

## 7. Definition of done (whole plan)

- All tasks committed on `main` via worktree branches. Codex's latest `codex/desktop-reliability` is merged with duplicates resolved toward the better design.
- **Python suite:** 0 failures in the main checkout. ruff and mypy clean.
- **Swift:** `swift test --package-path ui` (no "recorded an issue") and `swift test --package-path runtime/AgentVM` pass.
- `agentvm selftest` (all flags) prints `SELFTEST PASS`.
- `scripts/start_latest_app.sh frontend --assemble-only` verifies the bundle (app and helper signatures, entitlements).
- **[OWNER]** end-to-end checklist in the app:
  1. A read-only command runs in the VM.
  2. An edit lands with Undo.
  3. A conflict card appears.
  4. A planted hook produces a card.
  5. `pip install` works and persists across restart.
  6. An unknown upload host asks.
  7. The modes switch and enforce.
  8. `mac open report.pdf` opens a copy.
  9. A Full `mac sudo` works with no card except the guards.
  10. `mac xcodebuild` builds on the hidden Mac.
  11. ⌘⌥Esc stops everything.
- `CLAUDE.md`, `docs/shell-protocol.md`, the spec and `docs/design/agent-environment/index.html` (Implementation status table) are updated to match what shipped.

## Status (Session 5, 2026-10-27)

| Task | State | Evidence |
|---|---|---|
| A1 agentd | done | `tests/unit/test_agentd_*.py`; mutual HMAC (agent proves itself too) |
| A2 image v2 | done | all modules (pinned modloop), `agent-init` stage 1→tmpfs→`switch_root`; boot ~1.4 s (`virtio_rng` first) |
| A3 vsock lanes + `selftest` | done | `agentvm selftest` core checks pass in the real VM |
| A4 app streaming + signals | done | `VMRunOutput`; Stop = INT then KILL |
| B1–B4 clone-and-land | done | `ClonedWorkspace`, FSEvents collector, `lander.py`, `workspaces.py`; selftest edit checks pass |
| B5 landed row + conflict card | done | `shell.landed` event (undo tokens, conflicts with clones); `LandingUndoRow`/`ConflictCard`/`LandingStore` (Views/AgentEnvironment) at the end of the chat timeline; Session 4 places them in its run inspector |
| C1 egress policy / C2 tunnel + relay | done | `vm_egress.py`; selftest `--network` passes |
| D1 persistent disk / D2 snapshots | done | `env.img`, `EnvironmentSnapshots`; selftest `--persist` passes |
| D3 Settings › Environment | done | Settings › Agent Environment: helper, environment status, history with Roll Back (asks first; stops the VM; refused while commands run) |
| E1 access state | done | per workspace, `access.*`, sealed, Full resets on start |
| E2 enforcement | done | shell, files, and computer use (`computer_use/access.py`): Read Only only looks; Full skips cards except purchase, send/submit, credential (Touch ID) and the SHELL latch card (deviation: the app runs a computer-use command only with the bytes the owner approved on screen, Ruling 75). Bound end to end: the prompt handler binds the `workspace_id` a prompt names (the chat sends `general`; `PromptRunExecutor` passes each run's `RunSpec.workspace_id`), `tests/unit/test_access_workspace_binding.py`; a Read Only workspace's folder is refused for every run and re-checked per path by the lander |
| E4 workspaces with several folders | slice A done (store, `access.add_folder`/`remove_folder`/`set_folder`, edit clones, lander, hidden Mac, app model; `docs/access-protocol.md`); slice B done (files tool reads/changes only a project's folders; host shell `write_roots` + other-workspace refusal; `LandingUndo.tokens_for` for rewind); slice C done (a project's VM run sees only its folders: shell.run `visible_roots`, agentd `visible`; lanes see the shared environment read-only; installs see no owner folder; guest image v5 installed, selftest 59/59) | `tests/unit/test_access_folders.py`, `test_access_folder_writes.py`, `test_access_folder_files.py`, Swift `ShellWriteRootsSandboxTests` (real sandbox); Session 4 builds the folder UI |
| E3 mode pill | model done; pill is Session 4's | `AccessModesModel` (refresh, set with owner auth on loosening, `access.changed`); Session 4 binds its `AccessModePill` |
| F1–F3 `mac` bridge | done | tickets, guest `mac`, agentd stamp, `BridgeRelay`, `bridge.redeem`, `HostActionExecutor` (web page, view copy re-checked at use, reveal, clipboard, notify, `mac port N`); selftest `--bridge` passes |
| F security | done | every VM run has its own network namespace; `mac port` tunnels are signed; port grants end with their run |
| G1–G2 helper + Full host execution | done in code; **[OWNER]** to turn on | `runtime/AIAgentHelper` (LaunchDaemon via SMAppService, same-team code signing both ways, Touch ID-signed Full token per app process, fork-and-drop to the owner, `mac sudo` as root, own process group, restore points); launcher bundles and signs it (`frontend --assemble-only` verified: team 3624QVY239, hardened runtime, meets the app's requirement) |
| H1 hidden macOS VM spike | installed and boots | `MacMachine` (persisted hardware model, machine id, auxiliary storage; VirtioFS automount share; vsock), `agentvm mac-install` / `mac-boot`; macOS 27.2 (26B123) installed in 8 min into ~/Library/Application Support/AIAgent/macvm/base (25 GB used of an 80 GB sparse disk); boots headless and runs; the Xcode-over-VirtioFS step needs the guest set up |
| H2 guest agent + setup | done in code; **[OWNER]** one-time setup | `agentd-mac` (`runtime/AgentVM/Sources/AgentdMacCore`): agentd's protocol on vsock 10100 + lane, `/bin/sh -c` in its own process group as the hidden standard user `aiagent` (as root it drops with the helper's fork-and-drop; never runs a command as root), nothing a run started outlives it, a Stop sent while a run starts is held; 27 end-to-end tests drive the app's real lane client against the real agent. Setup kit (`MacSetupKit`: the agent, its LaunchDaemon, the secret, `install.sh`; 11 tests) and Settings › Agent Environment › Hidden Mac: Install… (downloads and installs macOS), Set Up… (a window with the hidden Mac's screen and the one command; Done marks it ready only once the agent proves the secret), Ready/Running/Stop. `agentvm mac-selftest` proves a set-up machine; the launcher bundles and signs `agentd-mac` |
| H3 routing | done | below Full, `mac <cmd>` runs in the hidden Mac (`HiddenMac`: boots on the first call; a call sees only its run's folders, read-only, or its VM edit run's workspace clones writable so changes land with the run's other edits; never another run's (calls overlap only with the same folders); cwd mapped, stdin up to 128 KB, 120 s, two lanes, stops after 5 idle minutes; deviation: it stops rather than suspends, since a saved state is the size of its memory, 8 GB of disk); Full: the host via the helper. Every call sees the host's Xcode read-only (`DEVELOPER_DIR`; owner: share host Xcode, keep the disk small); setup accepts its licence and runs its first launch once. The model is told how to use `mac` (system prompt) |
| I1 parallel files reads | done | files read/find/info in batches through the card path; concurrent cards |
| I2 parallel shell in the VM | done | VM runs release the chat lock; workspace edits and installs stay serial; `ShellSession` runs VM runs side by side |
| I3 governor → VM | done | `shell.governor`; lane limit + balloon (guest loads `virtio_balloon`); selftest proves both |
| J1 retire `sandbox-exec` | blocked by design | [OWNER] sign-off, M1 run, a week of use |

Decisions made in this session (the owner can revisit):
- A workspace's mode is enforced only after the owner sets it (`enforced: false` before); today's cards apply until then. An unbound run never borrows a looser mode.
- In every chosen mode the harm guards (purchase, send, credential) and code they can't see into ask for Touch ID.
- Package registries that accept uploads ask once per task outside Full; only read-only mirrors are free.
- `mac port N`: only the run that opened it reaches it (per-run network namespace), never the backend's own IPC port.
- Host commands start in the folder the call came from only when it is inside a granted folder; else the owner's home.
- The Full Access helper needs one Touch ID per app launch (and again after leaving Full); `mac sudo` still carries the backend's own per-command card.

[OWNER] steps:
1. Settings › Agent Environment › Full Access Helper › Turn On, then allow "AI Agent" in System Settings › General › Login Items (S4: confirms SMAppService with the Apple Development identity).
2. Hidden Mac (H): Settings › Agent Environment › Hidden Mac › Set Up…: finish its Setup Assistant, run the one command the window shows in its Terminal, click Done. Then `agentvm mac-selftest`: its "the host's Xcode runs in the hidden Mac" check decides O2 (only if it fails).
3. Phase checkpoints after B and E (launch the app, edit a file in a granted folder, switch modes).

Requests to other sessions:
- **Session 1:** done (f07c8613): `PromptRunExecutor` passes a run's `skill_mode`, `skills` and `workspace_id`; the prompt handler binds the workspace.
- **Session 4:** bind the workspace pill to `AccessModesModel`; place `LandingUndoRow`/`ConflictCard` in the run inspector.

Known gaps:
- Harm guards read command text: a script file can still hide a send in Full Access (spec "Known gaps").
- In Full Access a host command can still reach a Read Only workspace's folder by a path the classifier can't see (inside a script); `files` and VM edits are checked per path.
- The hidden Mac has no network (by design, like the Linux VM before its egress proxy): Swift packages and other downloads must already be present.
- The hidden Mac keeps its own home and installs between runs, like the Linux environment's disk (owner: keep what the agent installs). A command there that starts its own session (`setsid`, a daemon) leaves its process group; the idle stop ends it.
- The "prefix with mac" hint for Mac-only programs typed without `mac` waits for J (until then they run in the Mac's sandbox).
