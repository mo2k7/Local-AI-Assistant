# Terminal features requiring an owner decision

Task 13 of `../plans/2026-10-23-codex-terminal-upgrade.md`. Design only: none of the
options below changes a default or grants authority. Tasks 0–12 are implemented;
their evidence is under `../plans/2026-10-23-codex-evidence/`.

The owner has allowed REPLs in principle and rejected other interactive programs.
REPL policy details remain to be chosen. The owner also required **no fallbacks**:
unsupported host-scoped network runs fail closed, and incompatible Swift builds
are reported honestly. No automatic network widening or alternate build retry is
proposed. The separate backend session owns `docs/backend-plan/`, including its
P0 app-private-data read finding; that work is not implemented or reassigned here.

## Boundaries every option must preserve

`CLAUDE.md` treats the model, command output, repositories and downloaded packages
as untrusted. Schema validation, `tools/executor.py`, the contracts → core →
adapters dependency rule, approval ownership, audit-before-act, path revalidation,
Git auto-run protection, redaction and owner Stop remain mandatory. A proposal or
model-supplied grant ID cannot authorize itself. Audit records contain identifiers,
hashes, lengths, rights and outcomes, never output, sent code or credentials.

A terminal feature cannot inherit computer-use authority. Every computer-use
shell action still needs its own exact native latch and Touch ID. Task grants do
not replace the files tool's reviewed-plan approval, or Plan Mode's state machine.
The redesigned terminal retains C23/C24 in `handoff/status/CONFLICTS.md`: Open in
Terminal copies a safe quoted `cd` line and never passes a path to Terminal;
Denied means an app/backend refusal, and an owner-denied command never enters
ShellState. A new Swift source or test must also enter `ui/AIAgent.xcodeproj`.

## 1. REPL start and send policy

**Problem.** A fresh `bash -c` cannot retain Python/Node interpreter state. A
persistent interpreter can also run arbitrary code and retain earlier side
effects, so a generic stream of unapproved input would be a new authority grant.

**Options.** A: approve interpreter start and each exact send. B: approve start
plus a visible, expiring session scope; subsequent sends consume that grant.
C: retain one-shot scripts until the session design is ready. REPL support itself
is already allowed; option C is a staging choice, not a new rejection.

**Recommendation.** A first. Start with Python and Node adapters, network off,
allowed-root writes only, no sudo, outside-root writes, app opening or Git grants.
Propose a five-minute idle timeout and a thirty-minute absolute lifetime; each
send uses the existing bounded run timeout. A later move to B requires the task
grant design below. Approval must show the exact code safely, not only a summary.

**Security analysis.** The interpreter's sandbox stays fixed for its lifetime;
changing its rights requires killing it and creating a separately approved one.
Each send is authorized before bytes reach stdin. Framing is a correctness aid,
never permission: stdout/stderr, prompt text and in-band markers cannot acknowledge
an approval, release another send or change rights. Use host-owned request IDs,
sequence numbers and connection/session epochs over IPC. Language-adapter
completion signals from an interpreter are untrusted observations; timeout and
Stop remain authoritative. One send is in flight at a time. Redact captured bytes
before selecting model text, keep bounded buffers, and never feed drawer text
back to the model. Denial, Stop, disconnect and chat deletion revoke pending sends
and kill/reap the interpreter and descendants. Secrets are not sent as REPL code.

**Implementation after the policy is approved.**

- Extend `schemas/shell.json` and the plugin schema with `repl_start(program, argv)`,
  `repl_send(repl_id, code, timeout_s)` and `repl_stop(repl_id)`. Create frozen
  types in `agent_host/contracts/types/shell_repl.py`; capability IDs and epochs
  are server-owned, not a property the model can forge.
- Create `agent_host/adapters/tools/shell/repl.py`; route approval through
  `plugin.py` and `agent_host/adapters/ipc_approval.py`. Extend `session_client.py`
  and `ipc_handlers.py` with strict ownership, ordering and cancellation checks.
  Keep interpreter path identity checks in `program_paths.py`; writable binaries
  never become trusted merely because they are called `python` or `node`.
- Add `ShellREPLSession.swift` in `ui/AIAgentUI/Services/Shell/`, using the existing
  `ShellProcess`, `SandboxProfile` and redaction/collector boundaries. Extend
  `ShellWire.swift`, `ShellIPCHandler.swift` and `Views/Shell/TerminalPanelModel.swift`
  for the distinct interpreter/send lifecycle. Update `docs/shell-protocol.md` and
  its fixtures before enabling the new capability.
- Add `tests/unit/test_shell_repl.py`, native `ShellREPLTests.swift` and a real
  workload. Test retained variables, multi-line input, syntax errors, forged
  completion markers, split secret output, duplicate/stale sends, denial before
  stdin, rights changes, idle expiry, Stop during output and zero descendants.

## 2. One approval for a bounded task

**Problem.** Repeated approvals interrupt a known build/test sequence. Approving
“do anything in this folder” would bypass the classifier and could authorize
commands or hosts the owner never reviewed.

**Options.** A: keep per-command approval and exact-command Always Allow.
B: approve a finite ordered command plan with explicit capability limits and
expiry. C: approve a folder/program/host scope for arbitrary later commands.

**Recommendation.** B, as an optional reviewed plan, initially ten minutes and
at most thirty minutes. A remains available. C is too broad for the current
classifier: dynamic scripts do not provide a reliable bounded effect set.

**Security analysis.** Bind the grant to the owner-approved command byte hashes,
canonical cwd/folder identities, executable identities, exact network hosts,
connection, chat, plan revision and expiry. Reclassify each command immediately
before launch; a grant satisfies an approval only when every required right is
within that reviewed scope. Unknown effects, changed symlinks, changed executable
identity, different command bytes or additional hosts refuse the run and require
a new review. No blanket “approved task” boolean. Keep sudo, outside-root writes,
protected Git operations and computer use on their existing individual approval
paths initially. `run_many` stays read-only. Exact Always Allow remains separate
and revocable. Stop, disconnect, expiry or a plan edit revoke unused grants and
cancel active granted work. Audit grant creation/use/revocation as metadata only.

**Implementation after approval.** Create frozen `TaskShellGrant` in
`agent_host/contracts/types/shell_grant.py` and a port in
`agent_host/contracts/ports/shell_grant.py`. Add an adapter-owned expiring store at
`agent_host/adapters/tools/shell/task_grants.py`, wired in `agent_host/main.py`;
core imports only contracts. Extend `plugin.py` to compare reclassification with
the grant and `session_client.py`/`ShellWire.swift`/`ShellIPCHandler.swift` to bind
native execution to the exact approved rights. Add a review/revoke surface in
`ui/AIAgentUI/Views/Shell/TerminalTaskGrantView.swift` using existing approval
controls; no synthesized owner click. Extend the protocol/schema fixtures. Add
`test_shell_task_grants.py`, native `ShellTaskGrantTests.swift` and a workload
covering partial consumption, changed cwd/argv/host/path identity, replay from a
second connection, restart, expiry and Stop. Assert that rejected plans execute
zero commands, and that computer-use and files approvals remain independent.

## 3. Interactive programs other than REPLs

**Problem.** Editors, `git rebase -i`, password prompts and full-screen TUI tools
need terminal input/resize semantics that the current command interface does not
provide. A PTY is not itself permission to answer prompts or edit Git control files.

**Options.** A: retain the owner's rejection and use explicit non-interactive
commands or reviewed files-tool changes. B: owner-controlled handoff to Terminal
using the existing C23 copy-and-open flow. C: a future bounded PTY capability with
separate approval for input, resize and lifetime, only if the owner reverses the
rejection. Non-interactive test watchers can already use background jobs when
classified and approved normally; interactive watcher commands remain rejected.

**Recommendation.** A; B is an owner action for exceptional cases. C is an option
only, not an implementation request or a hidden extension of REPL approval.

**Security analysis.** Never answer a password prompt with model-visible text,
auto-run a copied Terminal command, grant Git sequencer/config writes broadly,
or reinterpret output as an owner instruction. A PTY path must preserve the same
sandbox and process-tree Stop semantics. Existing refusals remain intact.

**Conditional work if the owner later chooses C.** Design separate actions and
limits in `schemas/shell.json`/`docs/shell-protocol.md`; add
`agent_host/adapters/tools/shell/interactive.py` and native
`Services/Shell/ShellInteractiveSession.swift`, with explicit dispatch in
`plugin.py`, `ShellWire.swift` and `ShellIPCHandler.swift`. Add
`test_shell_interactive_policy.py` and `ShellInteractiveSessionTests.swift` before
any feature flag can enable it. Cover password-prompt refusal, escape/control
injection, forged output, stale input, resize floods, Git auto-run protections and
Stop. No such files or runtime behavior are introduced by Task 13.

## 4. Git push and package-service credentials

**Problem.** `~/.ssh`, credential files and Keychain data are deliberately outside
the sandbox. Handing a token to an arbitrary shell command would allow that
command to print, transform, persist or exfiltrate it; redaction alone cannot
establish that the model never receives it.

**Options.** A: owner completes authenticated operations outside the agent.
B: a dedicated trusted operation broker performs an exact approved push or
service action without giving credentials to the model or shell. C: expose a
restricted SSH-agent socket to the command. C avoids raw private keys but still
grants signing authority to arbitrary code and does not solve HTTPS/npm tokens.

**Recommendation.** B only as a separately approved feature; A until then. Start
with exact Git push operations, not arbitrary authenticated `gh`/`npm` commands.

**Security analysis.** The broker receives a canonical repository, exact remote,
refspec and operation, validates them, shows an owner card, and obtains credentials
through a native owner-controlled interface. It never returns credentials or a
credential-bearing environment to shell/model processes. Its fixed transport
cannot execute repository hooks, credential helpers, shell aliases or injected
Git configuration. Network destinations, redirects and TLS verification are
validated inside the broker; a broad sandbox/network grant is not a substitute.
Force push, deletion and new destinations require distinct explicit review.
Limit credential scope/lifetime, do not persist plaintext, and revoke on Stop.
Typed secrets and authentication transcripts never enter audit, drawer or model
output; expose sanitized outcomes only. No test uses the production Keychain.

**Implementation after approval.** Add an operation-specific schema
`schemas/credential_action.json`, a contracts port at
`agent_host/contracts/ports/credential_broker.py` and an adapter at
`agent_host/adapters/tools/credential_action.py`, wired through `main.py` and the
normal executor. Add `ui/AIAgentUI/Services/Credentials/CredentialOperationBroker.swift`
and an explicit owner sheet under `Views/Settings/`; keep secret transport separate
from chat/tool arguments. Pin approved repo/remote/ref identities, isolate Git
configuration and use fixed argv. Add fake-key-store/loopback-server tests in
`tests/unit/test_credential_action.py`, `CredentialOperationBrokerTests.swift` and
an integration suite: hostile hooks/config, remote swapping, transformed output,
redirects, denied/revoked approvals and no secret in model/audit/IPC logs. Any
future `gh`/`npm` support needs its own narrow operation contract and tests.

## 5. Host-scoped network enabled by default

**Problem.** Task 11's flag is off. Today an approved network run uses the existing
whole-network permission. With the flag on, recognized commands use a per-run
proxy and exact hosts; unknown destinations refuse. Some tools ignore proxies,
use additional registry/CDN hosts, or need local server/listen semantics that this
outbound-only proxy does not support.

**Options.** A: retain default-off opt-in. B: default-on, with clear unsupported
results and no widening. C: default-on after adding owner-reviewed exact host
selection and separately designed local-service permissions for unsupported cases.

**Recommendation.** C, implemented in stages; retain today's default until that
compatibility work and the owner decision are complete. It must never retry a
refused connection with whole-network access. B is the smaller immediate option
if the owner accepts unsupported tools and services being refused.

**Security analysis.** Maintain the public-address validation, DNS rebinding
checks, exact host membership before resolution, per-run credentials, IPv4/IPv6
port reservation and prompt-independent cleanup. TLS stays verified. CONNECT
limits the requested destination and resolved address; it is an opaque tunnel,
not TLS-SNI/HTTP-Host inspection or tenant isolation on a shared IP. A stricter
origin policy needs a dedicated fetch broker, not a silently installed interception
certificate. Do not claim arbitrary proxies enforce read-only HTTP or URL paths.
Owner Stop must revoke egress immediately. The existing P0 private-data read
finding remains owned by the backend session; enabling a proxy does not fix it.

**Implementation after approval.** Extend `classifier.py::infer_network_hosts`
only with evidence-backed mappings; add explicit canonical host selections to
`schemas/shell.json`, `plugin.py` and the approval model, not model-controlled
proxy URLs. Keep `egress_proxy.py`, `session_client.py`, `ShellNetworkScope.swift`
and `SandboxProfile.swift` bound to the approved capability. Design any local
listen grant separately before adding it. Switch the default in `plugin.py` only
after updating `docs/shell-protocol.md`, `.env.example`, approval copy and the
compatibility table. Extend `test_shell_egress_proxy.py`,
`test_shell_tool.py`, `ShellScopedNetworkTests.swift` and real local-origin
workloads for each tool: redirects, extra hosts, IPv6, proxy bypass, TLS failure,
limits, revocation and zero leaked credentials. Keep flag-off behavior separately
tested while it remains an explicit supported mode.

## 6. Persistent cache size and deletion policy

**Problem.** The app-owned mode-0700 cache persists across chats and has no quota.
It contains untrusted packages and possibly user/project-identifying metadata.
Deleting active tool files can corrupt installs; retaining everything can fill disk.

**Options.** A: manual clear only with visible size. B: a visible configurable
quota, default 2 GiB, with idle-only eviction plus manual clear. C: per-chat caches
that are destroyed at chat end, losing cross-chat reuse.

**Recommendation.** B. The size and eviction policy are proposed product choices,
not existing behavior; the owner can choose A for the first release.

**Security analysis.** Do not touch sibling caches, repair unsafe modes, follow
symlinks or execute cached code as trusted. Only app-owned fixed leaves may be
cleared, with descriptor/identity checks. Eviction must coordinate with all live
sessions and background jobs; refuse or defer while a leaf is leased. Display the
pending clear and actual reclaimed size. Audit counts/bytes, not package contents.
A cache quota is not a general home cleanup permission or protection against the
separate backend P0 data-read finding.

**Implementation after approval.** Extend `ShellToolCaches.swift` with usage,
leases and an explicit clear/evict API; acquire/release leases in `ShellSession.swift`
and `BackgroundJobs.swift`. Add `Views/Settings/ShellCacheSettingsView.swift`, wire
it through `PrivacySettingsPane.swift`, and introduce strict owner-setting IPC in
`ShellIPCHandler.swift`/`ShellWire.swift` plus the protocol document. Add
`ShellToolCacheQuotaTests.swift` and a real two-chat install workload covering
quota boundaries, concurrent jobs, interrupted cleanup, symlink replacement,
wrong ownership, denied sibling writes and a subsequent clean install.

## 7. Swift build compatibility with the installed beta

**Problem.** The beta default Swift Build engine drops the native home/temp
variables before spawning compiler/linker children. The linker then fails in the
strict sandbox. Task 5 fixed the app's environment and SDK/toolchain selection;
its explicit `--build-system native` workload passes, but that engine is deprecated.
See `terminal-review.md` T4. Default Swift Build success is not claimed.

**Options.** A: qualify and use a stable installed toolchain whose default engine
preserves isolation. B: retain the explicit owner-selected native-engine command
for this beta, with its deprecation limitation. C: wait for an upstream default-
engine fix and report the incompatibility when encountered.

**Recommendation.** A if qualification proves it; C otherwise. B is an explicit
per-command choice, never an automatic retry or a long-term compatibility claim.

**Security analysis.** Keep the private native home/temp mappings, exact cache
root and nested-sandbox guidance. Never allow the owner's Library, shared temp
writes or unsigned interposers to make a build appear green. A toolchain change
needs compiler identity/SDK checks and actual builds under the unchanged sandbox.
No toolchain is downloaded or switched by this document.

**Implementation after an owner toolchain choice.** Update the evidence-backed
mapping in `ShellSession.swift` only if needed; keep refusal/hint handling there
and in `plugin.py` honest. Extend
`tests/integration/shell_workload/test_toolchain_workloads.py` with a default-engine
build on the selected version, a real Foundation atomic write and native path
assertions; retain tests for the incompatible engine's real error. Update
`docs/shell-protocol.md` with the qualified version and command. Re-run the native
sandbox tests and Xcode build without launching the app.

## 8. Output retention beyond the current bounds

**Problem.** Foreground capture, wire text, retained pages and background logs are
bounded. The current design does not guarantee recovery of every diagnostic in an
arbitrarily large log. In-memory output is chat-scoped and does not survive a
backend restart; this avoids silently persisting command output.

**Options.** A: keep the documented bounds and explicit truncation/expiry results.
B: owner-opt-in encrypted, quota-limited full-log storage with visible retention
and deletion. C: raise in-memory limits, increasing memory pressure without durable
recovery.

**Recommendation.** A for this release. B needs its own privacy review and owner
choice; model text would still be bounded and redacted.

**Security analysis.** A truncation marker is not a successful complete capture.
Never use the drawer as model input or silently rerun a command to recover output.
If B is chosen, raw secrets must not be written to the retained log; apply the
shared redaction boundary first, encrypt using a dedicated storage abstraction,
and keep retrieval bound to chat/owner identity. No command text/output in audit.

**Conditional implementation for B.** Add a contracts retention port, an encrypted
adapter at `agent_host/adapters/tools/shell/log_retention.py`, and explicit storage
policy in `output_store.py`, `jobs.py` and `plugin.py`. Extend `RunCollector.swift`
only with bounded transport and backpressure, not unbounded capture. Add owner
controls to `PrivacySettingsPane.swift` and specify the protocol/schema lifecycle.
Add `test_shell_log_retention.py` and native collector tests for restart, quota,
delete, cross-chat denial, secret splits, corrupt storage and honest missing pages.

## Questions for the owner

1. REPL approval: approve each send, approve an expiring session, or stage support later? **Recommend each send**, five-minute idle timeout and thirty-minute lifetime initially.
2. Task approval: keep per-command cards, approve an exact bounded plan, or allow arbitrary commands in a scope? **Recommend an exact plan**, ten-minute default expiry, with per-command reclassification and revocation.
3. Other interactive programs: keep rejected, owner handoff, or reconsider a separate PTY design? **Recommend keep rejected**, with the existing owner-operated handoff available.
4. Credentials: owner-operated authentication, a dedicated exact-operation broker, or restricted SSH-agent access? **Recommend the broker as separate work**, owner-operated authentication until then.
5. Scoped network default: retain opt-in, turn on now with refusals, or qualify explicit hosts/local-service scopes first? **Recommend qualify first, then default-on**, with no whole-network fallback.
6. Cache policy: manual clear, a configurable quota, or per-chat caches? **Recommend a visible 2 GiB quota with idle-only eviction and manual clear** after implementing safe leases.
7. Swift beta compatibility: qualify a stable toolchain, explicitly choose deprecated native mode, or wait for upstream? **Recommend a qualified stable toolchain; otherwise wait**, without an automatic fallback.
8. Larger logs: keep current bounds, add opt-in encrypted retention, or raise memory limits? **Recommend current bounds** until an explicit privacy/retention choice.
