# Terminal upgrade handoff

Worktree: `/Users/muhammadabdullah/Developer/ai-agent-codex-audit`

Branch: `codex/infra-audit`

Plan: [2026-10-23-codex-terminal-upgrade.md](../2026-10-23-codex-terminal-upgrade.md)

**Tasks 0–14 complete. Every required final gate exited 0 (2026-10-25).**
The Task 14 commit is the commit containing this handoff; obtain its immutable ID with
`git log -1 --format=%H -- docs/superpowers/plans/2026-10-23-codex-evidence/handoff.md`.
No commit was amended. Work was performed alone. Nothing was pushed or merged into another
branch, and the GUI app was never launched. The authorized integration merges came into this
branch only. Final checks use isolated homes, offline dependencies and local fixture origins;
they do not use production Keychain entries or the owner's dotfiles/Library.

## Delivered behavior and commits

| Task | Commits | Result |
| --- | --- | --- |
| 0 | `fd5e504` | Recorded the failing baseline and isolated native homes before accepting test evidence. |
| 1 | `7234a02` | Measured actual terminal workflows and reproduced T1–T6. |
| 2 | `29ad82f` | Reproduced thirteen infrastructure findings; recorded scope and negative results. |
| 3 | See finding register below; gate closure `3795f3d` | Fixed the thirteen findings and subsequently exposed baseline/test-resource failures. Full strict Python gate became green. |
| 4 | `058b818`, `ab0ff85` | Merged local integration state into this branch and repeated the baseline. Later authorized redesign sync `17eba53` brought in local main `7f15ef0` before Task 9. |
| 5 | `ee88451`, `7189671`, `20c862b` | Detect prompts after the capture cap, release completed collectors promptly, bind native home/temp/toolchain paths and give truthful Swift compatibility guidance. |
| 6 | `0496b41`, `434f5fe` | Preserve one computer-use reply across owner holds; preserve bounded head/tail/error context for model output. |
| 7 | `bc23ac1` | Structured results for sixteen runner/compiler families; 45 versioned real captures, bounded diagnostics and CPU budgets. |
| 8 | `01b4cba` | Retrieve already-redacted output from this chat (20 runs × at most 4 MB); execute 1–8 read-only commands after complete batch preflight and per-command recheck. |
| 9 | `45b2065` | Bounded regex readiness, pinned-file job logs, real exit/signal status and owned background process cleanup; integrated the redesigned terminal views. |
| 10 | `59739d2` | Validated owner-only persistent tool caches; two independent offline environments prove actual cache reuse. |
| 11 | `47a6cf3` | Default-off authenticated host-scoped egress, exact host checks plus SSRF protection, bounded proxy resources and per-run/job revocation. Unknown scope fails closed when enabled. |
| 12 | `63bad7f` | Seven real backend/native-engine missions; three complete workload runs; fixed long-line clipping that displaced buried compiler diagnostics. |
| 13 | `885a594` | Eight owner decisions with concrete designs, security analysis and proposed interfaces/tests. Documentation only. |
| 14 | Commit containing this file | Final review, three further regression fixes, complete final gates and this handoff. |

The later “no fallbacks” instruction governs implementation. In particular, scoped networking
never retries with unrestricted networking, SDK timeout configuration never silently substitutes
a default for an invalid value, and Swift build failures never trigger another engine automatically.

## Final verification

| Gate | Final result | Suite / wrapper wall time | Evidence stem |
| --- | --- | --- | --- |
| Full pytest, strict resource/unraisable warnings | **5,966 passed, 8 existing skips, no failures/errors; 84% coverage** | 588.96 / 612.290 s | `task14-full-pytest-final` |
| `pytest -m e2e_shell`, three consecutive runs | **74/74 passed each; no skips; zero leftover processes/refused app RPCs; harness exit 0 each** | 78.34, 80.93, 78.24 s suite; 262.522 s total wrapper | `task14-three-workload-runs` |
| Mypy | **Zero errors in 194 source files** | 1.644 s wrapper | `task14-mypy` |
| Ruff, entire repository | **Clean** | 0.628 s wrapper | `task14-ruff` |
| Swift build | **Passed** (existing compiler warnings retained in log) | 12.95 / 15.535 s | `task14-swift-build` |
| Full serial Swift tests | **Swift Testing reports 1,686 tests passed, zero issues; 10 opt-in test skips logged. AX baseline suite passed.** | 278.427 / 291.783 s | `task14-swift-tests` |
| Xcode macOS build, signing/network disabled | **BUILD SUCCEEDED** | 26.249 s wrapper | `task14-xcode-build` |
| Architecture and protocol documentation | **25 architecture + 10 computer-use protocol + 3 shell protocol documentation tests passed** inside full pytest; all **11 native wire fixture tests passed** inside full Swift | Included above | Full JUnit XML and Swift log |
| Source/project checks | `main.py` **1,395 lines**; all **10 new Swift files** have PBX file/build references and source membership; `git diff --check` clean | — | `task14-project-membership.json` |

The full Python run also includes all **74 real shell workloads**. Its teardown reports harness
exit 0, zero leftover processes and no refused app RPCs. The three separate runs below are
additional repeatability evidence, not substitutes for that full gate.

Raw command receipts (`*.json`), complete logs, JUnit XML and workload measurements are retained
locally under `.superpowers/sdd/2026-10-23-codex-terminal-upgrade/`. The directory is ignored;
the reports linked here contain the durable evidence summary. Python gates use Poetry/Python
3.13.16 with inherited virtualenv variables unset. Full Python gates promote ResourceWarning
and PytestUnraisableExceptionWarning to errors. Swift tests run serially without launching the
app; the Xcode gate is **build**, not `xcodebuild test`.

The generated workload report records parent commit `885a594`; its run also includes this
Task 14 commit's regression fixes. The frozen source manifest is
`task14-tested-source-sha256.json` in the scratch evidence directory (1,160 source/test/schema/
build-script files; manifest SHA-256 `9f8ca6329c069eb06d71b75677ec41fafd5c96a7c3e578542f989fe9a0d552ae`).
All 1,160 checksums matched again after the final build and before committing.

### Before and after

Compared with the final isolated Python 3.13.16 Task 0 measurements in
[baseline.md](baseline.md) and [baseline-workload.md](baseline-workload.md):

| Measure | Task 0 | Task 14 |
| --- | --- | --- |
| Full Python | 4,890 passed, 25 failed, 8 skipped | **5,966 passed, 0 failed, 8 skipped** |
| Python suite time | 467.52 s | 588.96 s (1,051 more collected cases) |
| Mypy | 1 error | **0 errors** |
| Ruff | 7 errors in original scope | **0 errors in whole repository** |
| Full Swift tests | 954 reported tests, 8 headless AX issues | **1,686 reported tests passed, zero issues; AX suite passed** |
| Complete shell workload suite | 45 passed | **74 passed × 3**, no skips |
| Cardless round trip p50 / p95 | 35.0 / 37.2 ms | **45.3 / 50.4 ms** (p50 budget 150 ms) |
| Native engine duration p50 / p95 | 29.0 / 32.0 ms | 39.5 / 44.0 ms |
| Backend/IPC overhead p50 / p95 | 5.6 / 6.3 ms | 5.8 / 7.1 ms |
| Classifier CPU p50 / p95 | 0.272 / 0.592 ms | **0.201 / 0.581 ms** (median budget 2 ms) |
| 1 MB to model text median / max | 0.534 / 0.536 s | **0.525 / 0.537 s** (budget 1.5 s) |
| Forty quick commands | 1.14 s | 1.55 s, every reply delivered |
| Leftover harness processes | 0 | **0 in every run** |

The final generated report is [final-workloads.md](final-workloads.md). Its three-run mission
p50/p95 values (ms) are: build-log triage 2,449.7/2,585.0; disconnect/restart 1,061.8/1,089.4;
5,000-file exploration 420.7/427.9; fix-tests-and-commit 620.8/641.6; mixed 40-command burst
1,473.3/1,599.4; offline toolchain/cache 5,040.5/5,542.4; service health 679.1/997.3.

The suite expanded substantially, and host load varied. These measurements establish the stated
budgets and added behavior, not a controlled speedup claim. Task 12's seven mission distributions
are in [complex-missions.md](complex-missions.md).

### Final review fixes and unsuccessful attempts retained as evidence

1. **Security/privacy:** malformed shell argument keys, invalid action values and free-text
   run/job IDs could enter audit arguments before schema validation. The audit sink now retains
   only validated enum/boolean/integer metadata in clear, hashes known text fields, and hashes
   the entire unknown-field object under a fixed key. It does not mutate the input or change
   other tools' audit behavior. Server-generated shell audit correlation IDs remain available.
2. **Security/data integrity:** a diagnostic logger's `OSError` after successful rotation
   entered rollback and deleted the only committed archive. The commit boundary now precedes
   notification: handler failure propagates, the archive remains byte-identical, and subsequent
   appends start a valid new segment. Copy/flush/unlink failures still preserve the active segment.
3. Swift Testing's current footer can omit “in N suites.” The structured parser now recognizes
   both forms. Failed-test counts still require individual outcomes; issue counts are never
   misrepresented as failed tests, and incomplete evidence remains unknown.

`task14-regressions-red` records twelve failing assertions before these fixes. The green run
passes all 156 selected audit/parser/Git benchmark tests. The actual current Swift footer was
also reproduced directly from `task12-native-selector-green.log` before the parser edit.

The first Task 14 full Python attempt recorded **5,946 passed, one failed, eight skipped**
(572.73 s suite; 574.851 s wrapper). The failure was Apple's Git returning `Invalid argument`
while creating a temporary object in the 4,000-file benchmark fixture, **before** its timing
assertion. A similar incident is preserved in [task6-gate-repairs.md](task6-gate-repairs.md).
Available disk space was 141 GiB at Task 14 diagnosis. The identical focused benchmark passed
without edits, retries or relaxed limits. The cause of the intermittent Git/filesystem error
has not been established; it is not presented as a repaired production defect. The final complete
suite also passes the unchanged benchmark. No benchmark retry or skip was added.

Self-review covered this branch's production changes, tests/fixtures, schema/protocol updates,
build/project membership and evidence against the plan and CLAUDE security/redesign rules.
The review preserved C23/C24, the backend session's P0 ownership, and existing read-only and
approval boundaries. It found the three issues above and an outdated abbreviated model-call
reference, now updated with the readiness/log fields and audit privacy behavior. No application
launch or live account action was used as evidence.

## Reproduced finding register

“Security” marks changes to privacy, authority, audit integrity or cleanup ownership. Detailed
RED/GREEN evidence, additional reproductions and limits are in [infra-audit.md](infra-audit.md),
[terminal-review.md](terminal-review.md) and the task reports linked below.

| Finding | Fix / outcome | Commit |
| --- | --- | --- |
| I1 — **Security:** unreadable/truncated audit history reported valid | Strict streaming verification fails closed; no history rewriting. | `4a6d465` |
| I2 — **Security/data:** retention rewrote a valid chain | Preserve mixed-age segments and archive whole expired segments unchanged. | `8f03d05` |
| I3 — **Security/data:** same-second rotation replaced prior archives | Exclusive owner-only archive, file/directory flush, serialized rotation and new-chain boundary. | `5f9116c` |
| I4 — **Security/ownership:** startup selected other checkouts' processes/artifacts | Require checkout ownership for cleanup, descendants, locks and bundles; refuse ambiguous busy resources. | `bbe9468` |
| I5 — concurrent note appends lost acknowledged data | Atomic SQLite append/read/version/write across independent writers; explicit vanished-target failure. | `c48a7d4` |
| I6 — SDK timeouts were 1,000× too short | Validate finite positive seconds and convert once to integer milliseconds. | `6497280` |
| I7 — **Security/protocol:** mixed model replies dropped signed continuation metadata | Preserve the complete SDK content independently from visible-text extraction. | `fe1be3f` |
| I8 — global delta cursor compared per-session counters | Durable global session revision allocation and migration. | `37480b4` |
| I9 — failed/cancelled screenshot sends leaked futures | Bound the complete lifecycle and remove pending state on every exit; repair mypy error. | `8287543` |
| I10 — device/mobile cancellation leaked pending requests | Own send/reply timeout and cancellation cleanup in both router paths. | `0f407be` |
| I11 — Teacher note persistence blocked IPC | Run synchronous persistence off-loop; preserve visible save failure semantics. | `7efeb0c` |
| I12 — note reorder acknowledged without changing order | Persist all ordering/session metadata in one transaction. | `efad705` |
| I13 — deleted watched files/failed watcher tasks broke reload cleanup | Tolerate stat/delete races and drain failed tasks without hiding lifecycle errors. | `7b05a45` |
| R1 — isolated cold OCR exceeded wall/file limits | Real Vision OCR with explicit native home, image-only 90 s/16 MiB initialization limits; other resource limits retained. | `66ad4d5` |
| R2 — **Security/resource:** proxy accepted sockets escaped shutdown ownership | Register socket ownership synchronously; cancel/drain accepted clients and close on listener failures. | `3bc565e` |
| R3 — coverage instrumentation distorted replay benchmark | Use supported Python 3.13 monitoring coverage; prove equivalent executed lines; unsupported collector selection is fatal. | `9e25f91` |
| R4 — SQLite fixture connections leaked | Explicit close outside transaction contexts. | `2bb0eac` |
| R5 — **Security/test privacy:** browser workers lost native fake-home settings | Preserve native-home/preferences settings and enforce fixture sandbox isolation. | `b5573ca` |
| R6 — harness pipes/failed-launch logs leaked | Explicit stdin/stdout/stderr ownership through shutdown and failed spawn. | `b46955c` |
| R7 — async test runners abandoned an implicit event loop | Start the test session without an ambient implicit loop; each real runner owns its loop. | `da91029` |
| R8 — baseline lint imports failed | Correct imports/re-exports without suppressions. | `9911432` |
| R9 — **Security/test privacy:** native harness used the real Foundation home | Require an absolute explicit fixture home and bind native home/preferences. | `19293be` |
| R10 — child pytest cleaned unrelated temporary runs | Private `--basetemp`; preserve the original 30 s guard and resource checks. | `7713321` |
| R11 — old evidence scripts failed whole-tree lint | Mechanical syntax/import/unused-binding fixes, validated by normalized AST; scripts not executed. | `ef77e09` |
| Missing WebKit dependency | Owner-authorized read-only cache restoration; 47 real local-origin renderer/containment checks passed; no substitute browser. | Evidence closure `3795f3d` |
| T1 — buried compiler errors disappeared | Bounded head/tail and error context in native and backend selectors. | `434f5fe` |
| T2 — **Security/interaction:** prompt detection stopped at the output cap | Inspect incoming bytes throughout the run, including final queued output. | `ee88451` |
| T3 — completed collectors lived until old deadlines | Weak deadline ownership with deterministic lifetime regression. | `7189671` |
| T4 — native home/temp/toolchain failures and missing Swift guidance | Correct native paths/toolchain selection; preserve actual failure status. Swift 6.4 beta default-engine limitation remains documented. | `20c862b` |
| T5 — ended background jobs had no reliable result | Owned child reaping, exit/signal notifications and pinned retained logs. | `45b2065` |
| T6 — isolated pip installs could not reuse persistent caches | Validated fixed cache root and explicit per-tool cache variables. | `59739d2` |
| S1 — **Safety-state correctness:** holds duplicated/lost computer-use replies | Atomically claim replies before asynchronous transport; retain committed replies through holds, cancel all on Stop/disconnect. | `0496b41` |
| S2 — stale AX equality expected traversal metadata from a single read | Independent fake-tree oracle and accurate equality assertions; production behavior unchanged. | `434f5fe` |
| Task 7 — malformed counts, empty unittest traceback, and repeated unfinished Swift/Rust tokens | Bound integer parsing, handle empty tracebacks, and keep unfinished-token CPU within the unchanged budget. | `bc23ac1` |
| Task 7 — wrong diagnostic/count attribution | Count failed tests rather than XCTest assertions, do not reuse an orphan Rust location, preserve pytest collection/class locations, aggregate Rust doc-test counts and retain counts across Swift's empty second engine. | `bc23ac1` |
| Task 8 — **Security/authority:** queued batches reused closed/replaced sessions | Verify session object identity before every IPC run; preflight/recheck never recreates authority. | `01b4cba` |
| Task 8 — **Security/privacy:** batch/search text leaked through audit and validation logging | Hash command arrays/search/error diagnostics; backend warnings use a fixed rejection message and exception class. | `01b4cba` |
| Task 9 — **Resource/ownership:** report-pipe descriptor reuse race | Dispatch cancel handler alone closes the read FD after queued readers complete. | `45b2065` |
| Task 9 — **Security/privacy:** path-only logs could read replacement files | Hold native inode identity through reads; reject symlink, hard-link and ordinary-file replacement. | `45b2065` |
| Task 9 — completed-job churn evicted live log ownership | Preserve live log pins and bounded rotation when more than 64 completed jobs churn. | `45b2065` |
| Task 9 — legacy snapshot overwrote real child status | Capture legacy ownership under the lock; only waitpid updates owned-child status. | `45b2065` |
| Task 9 — readiness/job registration could race early exit | Register pending job before IPC; ended state cannot be revived by a late start result. | `45b2065` |
| Task 9 — native bridge/status reconciliation lost fields | Preserve early exit and timeout signals, use representable Int wire identities and keep the terminal row running until actual job completion. | `45b2065` |
| Task 10 — **Security:** unsafe cache modes/links or cached programs could be trusted | Descriptor-relative validation rejects unsafe ownership/modes/links; cache executables remain writable/untrusted and cannot enter the trusted base PATH. | `59739d2` |
| Task 10 — valid canonical cache spelling and approved Git cache grants were refused | Compare the canonical spelling directly and place cache rules before exact approved Git grants. | `59739d2` |
| Task 10 — first cache access checked an immutable parent | Precreate and validate each fixed tool leaf; retain immutable cache-root protection. | `59739d2` |
| Task 10 — two stale native cache environment assertions | Assert the newly documented fixed cache variables and carried-variable exclusion. | `59739d2` |
| Task 11 — **Security:** IPv6 could occupy a proxy-authorized localhost port | Reserve the same IPv6 loopback port without listening; fail closed if either endpoint cannot be established. | `47a6cf3` |
| Task 11 — **Security/resource:** reservation failure leaked IPv4 listener | Close the listener and any reservation on every factory error. | `47a6cf3` |
| Task 11 — **Security/privacy:** bare proxy password escaped masking | Add the shared proxy-token pattern and streaming anchor; existing redaction corpus remains equivalent. | `47a6cf3` |
| Task 11 — **Security/authority:** scoped network could combine with app opening, and Stop left capability alive | Reject the combination at parser and engine entry; connection-owned Stop revokes egress immediately. | `47a6cf3` |
| Task 11 — native override/SBPL integration and stale fixture expectations | Bind exactly eight proxy keys to one validated capability, use the proven localhost port rule, and update only deliberately changed fixture contracts. | `47a6cf3` |
| Task 12 — very long first/last lines displaced middle errors | Reserve a bounded diagnostic context budget before clipping individual lines. Both Python and Swift regressions pass. | `63bad7f` |
| Task 12 — mission driver treated terminal files.apply as a model continuation | Check the real terminal success and resulting files/tests; preserve production files semantics. | `63bad7f` |
| Task 12 — backend restart fixture lost stable local identity | Reuse fixture-only pairing token/key and restart configuration; prove fresh session state and cleanup. | `63bad7f` |
| Task 14 — **Security/privacy:** unknown/malformed shell audit text leaked | Fixed-field metadata allowlist and hash-only free text/unknown fields. | This commit |
| Task 14 — **Security/data:** post-rotation diagnostic failure deleted history | Separate committed rotation from diagnostic notification. | This commit |
| Task 14 — Swift footer without suite count lost structured counts | Support both actual summary formats, preserving unknown-count semantics. | This commit |

## Rebase map for the backend-plan session

The backend plan under `docs/backend-plan/` was not implemented here. The following is the
complete set of files touched by this branch's own non-merge commits under
`agent_host/adapters/tools/shell/*`, plus both requested native files. Imported main changes
are not attributed to this work. Compare against main `7f15ef0`, and retain both sides when
rebasing P0/P3/P4. New Swift files already have Xcode project source membership.

| File | Behavior to preserve when resolving changes |
| --- | --- |
| `agent_host/adapters/tools/shell/classifier.py` | Recognize literal Python http.server as network use; fixed cache root is an ordinary writable area without granting executable trust; separate bounded exact-host inference for supported package managers, literal curl/wget URLs and HTTPS git clone. Host inference does not expand read-only classification. |
| `agent_host/adapters/tools/shell/egress_proxy.py` (new) | Authenticated per-run/job proxy using existing DNS/SSRF/numeric-IP transport, exact host checks before DNS including CONNECT, 32 hosts/512 requests/128 MiB per connection/512 MiB total/120 s connection limit, bounded accepts, IPv6 reservation and explicit revocation. |
| `agent_host/adapters/tools/shell/ipc_handlers.py` | Forward the actual job exit signal into session-client lifecycle updates. |
| `agent_host/adapters/tools/shell/jobs.py` (new) | Readiness regex length 200 and engine CPU deadline 25 ms; timeout 1–120 s; bounded log paging; fixed Perl reader opens NOFOLLOW/NONBLOCK and verifies retained device/inode/UID/regular-file/single-link identity. |
| `agent_host/adapters/tools/shell/output.py` | Pure bounded model selector, first 40/last 120 lines and error ±2 context, explicit omissions, deterministic clipping with diagnostic space reserved before long head/tail lines. |
| `agent_host/adapters/tools/shell/output_store.py` (new) | Thread-safe immutable per-chat snapshots, FIFO eviction at 20 runs × 4 MB, zero-based LF paging and literal grep without execution or filesystem access. Only filtered/redacted text enters this store. |
| `agent_host/adapters/tools/shell/plugin.py` | Structured result parsing after final redaction/filtering; `output`, read-only `run_many`, `logs`, readiness and exit/signal results; whole-batch preflight plus per-command reclassification, session identity and lock; no approval fallback for a rejected batch. Scoped-network flag defaults off; flag-on unsupported scope refuses before execution; exact hosts in card, proxy starts only after approval/audit, closes on foreground completion or job/session teardown. Original audit-before-run and privileged/git/path grant restrictions remain. |
| `agent_host/adapters/tools/shell/program_paths.py` | Native/toolchain state variables and cache-variable families cannot be inherited as trusted carried overrides; fixed cache binaries remain untrusted. |
| `agent_host/adapters/tools/shell/redact.py` | Shared streaming-redaction anchor for the new proxy credential prefix; the corresponding Python and Swift secret fixtures agree. |
| `agent_host/adapters/tools/shell/result_parsers.py` (new) | Sixteen runner/compiler families, at most 50 diagnostics/message length 2,000, bounded summary, exact observed counts or null. Parse only final selected safe text; no tool invocation. Task 14 additionally accepts Swift summaries without suite counts. |
| `agent_host/adapters/tools/shell/session_client.py` | Preserve contiguous selected wire output up to 4 MB; track raw loss versus selection gaps; per-chat output store and proxy lifetimes; pending background registration, real exit/signal, log identity, bounded completed job retention and non-revival; revoke egress on Stop/end/disconnect/client replacement. Drawer chunks never become model input. |
| `ui/AIAgentUI/Services/Shell/SandboxProfile.swift` | Reopen only the validated exact cache subtree under the broader Library deny; retain later git/direnv/final HEAD denials. Scoped mode allows only the authenticated localhost proxy port and does not allow arbitrary outbound DNS/network or trustd lookup. Unscoped flag-off semantics remain as before. |
| `ui/AIAgentUI/Services/Shell/ShellSession.swift` | Prompt checks remain active beyond capture limits; native home/temp/selected Xcode toolchain are explicit and carried overrides excluded; weak collector deadline; bounded 32 MiB raw capture and 4 MB selected wire output; validate scoped proxy at engine entry; cache validation before spawn; directly own/reap background children with pinned log descriptors and status; refuse unpinned internal log reads. State-report pipe cancellation owns FD closure. Preserve validated cwd/export report handling, git grant/quarantine rules, process-group Stop and session teardown. |

Related conflict surfaces outside that requested set: `audit_logger.py` (safe argument hashing,
immutable history), browser `ssrf_proxy.py` (socket ownership reused by egress),
`schemas/shell.json`, `docs/shell-protocol.md`, `ShellWire.swift`, `ShellIPCHandler.swift`,
`BackgroundJobs.swift`, `RunCollector.swift`, and new `ShellToolCaches.swift`,
`ShellNetworkScope.swift`, `ShellOutputSelector.swift`. Protocol fixture tests cover both sides.

The known P0 finding remains owned by the backend session: classifier-proven reads of app-private
pairing/outbox/journal/audit data can be cardless under existing rules. No new private-data
allowlist was added here. Batch execution uses the same classifier plus additional restrictions;
cache configuration does not turn cached programs into trusted read-only commands. P0 must
apply its checks to every single-command and batch preflight/recheck path.

C23 remains intact: Open in Terminal copies a quoted `cd` line, refuses apostrophe/backslash
and unsafe controls, and never gives Terminal the path to execute. C24 remains intact: the
Denied filter means app/backend refusal (not run); owner denials never create ShellState rows.

## Limits and skipped work

- Automated native harness and build evidence do not establish live GUI behavior, real account
  authentication, live model-provider reliability or uninterrupted real-Mac operation. The app
  was not launched. Production Keychain/live AX opt-in checks remain disabled.
- All eight formerly failing headless AX tests passed in the final serial run. The ten unchanged
  opt-in Swift skips are the file-Keychain round trip; live AX replace-selection and button-press
  actions; the disclaimed-child trust probe; and six T02/T03/T08 snapshot-render tests. They remain
  disabled under the work constraints. This does not establish production Keychain/TCC behavior
  or a visual review of a running app.
- The Swift build succeeds with pre-existing warnings: Combine import visibility in
  `StatusIndicator`, `BubbleThinkingIndicator`, `StatusPill` and `AssistantMessageBubble`, plus
  deprecated `String(cString:)` in ShellSession's existing user-temp lookup. No compiler warning
  was suppressed; this is not a warning-free-build claim.
- The eight unchanged Python skips are four golden-tool-call cases for the absent historical
  `get_metadata_001.json` fixture and four schema-tier checks for the two meta-schemas
  `grant_folder_access.json` / `request_permission.json`, whose tiers are omitted by design.
  No test was newly skipped or marked xfail to obtain a passing gate.
- Swift 6.4 beta's default SwiftBuild engine removes native-home/temp overrides before a linker
  child, producing sandbox permission failure. Explicit deprecated native build mode was proven
  separately, but is never selected automatically. No permissions were broadened to mask this.
  See [terminal-review.md](terminal-review.md#t4-native-paths-selected-toolchain-and-explicit-compatibility-guidance).
- Scoped egress is opt-in. It checks destination hosts/IPs, not HTTPS contents, TLS SNI, service
  tenant identities or arbitrary package-manager registry configuration. CONNECT is opaque;
  there is no MITM certificate installation. Unsupported commands refuse with the flag on.
- Cache quota/eviction, REPL/PTY support, task-wide approval, credential brokering and larger
  persistent logs are designs only. Cache bytes have no eviction quota yet. Current output
  retention is bounded and in memory; a truncation marker never promises complete capture.
- Restored offline dependencies and earlier owner-authorized toolchain downloads are documented
  in the baseline and fixture capture report. Final verification did not download dependencies
  or contact external sites. No production files were used as test fixtures.

## Owner decisions

Full alternatives, risks and implementation contracts:
[2026-10-23-terminal-gated-features.md](../../specs/2026-10-23-terminal-gated-features.md).
No answer is needed to accept this branch's implemented scope; these decisions govern later work.

1. REPL: approve each send, approve an expiring session, or stage later? Recommend each send,
   five-minute idle timeout and thirty-minute lifetime initially.
2. Task approval: keep per-command cards, approve an exact bounded plan, or arbitrary scope?
   Recommend an exact plan, ten-minute expiry, per-command reclassification and revocation.
3. Other interactive programs: keep rejected, owner handoff, or a separate PTY design?
   Recommend keep rejected with the existing owner-operated handoff available.
4. Credentials: owner-operated authentication, exact-operation broker, or restricted SSH agent?
   Recommend a separate broker project; owner-operated authentication until then.
5. Scoped network default: retain opt-in, turn on now with refusals, or qualify hosts/local-service
   scopes first? Recommend qualification before default-on, with no whole-network fallback.
6. Cache policy: manual clear, configurable quota, or per-chat caches? Recommend a visible 2 GiB
   quota with idle-only eviction and manual clear after safe lease ownership is implemented.
7. Swift beta: qualify a stable toolchain, explicitly choose deprecated native mode, or wait?
   Recommend a qualified stable toolchain; otherwise wait without an automatic fallback.
8. Larger logs: current bounds, opt-in encrypted retention, or more memory? Recommend current
   bounds until an explicit privacy/retention choice.
