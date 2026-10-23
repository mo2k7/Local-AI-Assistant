# Task 2 — infrastructure audit

Reviewed base: `7234a02ca41cf13cd9f6c0d138a5a10351c0c0b0` on `codex/infra-audit`.
This is a focused reliability review across the requested areas, not a claim that every line or
every possible security failure has been audited. No production code changed in Task 2.

Current Task3 checkpoint: all13 original findings and the additional failure repairs below
are committed. After the owner-authorized read-only dependency copy, real WebKit checks pass47/47
and full strict pytest passes5,120 tests with8 existing skips and no warnings/errors/failures.
Mypy and repository-wide Ruff are clean. Swift build passes; its full test suite retains exactly
the8 expected headless AX issues. Both final45-test shell workload runs pass, with no measured
performance regression and zero leftover processes. The Task3 gate is passed. See
[the baseline gate closure](baseline.md#task-3-gate-closure-after-authorized-dependency-restoration).

## Evidence and boundaries

Probes: `/tmp/codex-review/infra/test_findings.py`. They assert the required behavior and deliberately
fail on the reviewed revision. Final run: **17 failed, 2 passed in 1.32 s**, wall **2.258 s**, exit 1.
All 17 failures were inspected: they reproduce the 13 findings below. The two controls verify an
intact encrypted audit chain and whole-reply Plan Mode approval matching. Initial probe setup errors
(an incorrect MemoryMode enum name) were corrected before the accepted run.

Reproduction command, from the assigned worktree:

```sh
/opt/homebrew/bin/python3.13 .superpowers/sdd/2026-10-23-codex-terminal-upgrade/run_check.py task2-probes-final-all env -u VIRTUAL_ENV -u CONDA_PREFIX poetry run python -m pytest /tmp/codex-review/infra/test_findings.py --confcutdir=/tmp/codex-review/infra -p tests.conftest --no-cov -q --tb=short --junitxml=/tmp/codex-review/infra/results-final-all.xml
```

The wrapper supplies a temporary HOME and CFFIXED_USER_HOME, no real API credentials, no external
dependency resolution, and the worktree's isolated environment. Databases and logs use pytest temp
directories and random fixture keys; no Keychain call is needed. Gemini construction is stubbed
before any SDK client can contact a service. The startup probe executes only copied, unchanged
process-selection functions with a fake `ps`; it never starts an app or signals a real process.

Existing controls: **116 passed in 8.10 s**, wall **9.170 s**, exit 0. Files: IPC framing/regression
flows, memory store/manager/session/history regressions, startup reliability, hot reload, Gemini
privacy, and all architecture rules. Log: `.superpowers/sdd/2026-10-23-codex-terminal-upgrade/task2-existing-controls.log`;
XML: `/tmp/codex-review/infra/existing-controls.xml`.
The passing controls do not override the full-baseline failures documented in `baseline.md`.

## Findings, in fix order

### I1 — High: audit verification reports unreadable history as valid

- Location: `agent_host/audit_logger.py:344`, `:403`.
- Reproduce: `test_audit_damage_must_fail_verification` (three cases). Append malformed JSON to a
  valid log; or read encrypted records with a different fixture key; or append a JSON array.
- Observed: malformed and wrong-key logs return `(True, "ok")`; the array raises AttributeError.
  `verify_integrity_chain` calls the tolerant display reader, which silently skips damaged records.
- Expected: verification fails closed on any unreadable/non-object record or read failure and gives
  a bounded diagnostic without copying audit contents into ordinary logs.
- Impact: a damaged final record or entirely undecryptable file can receive a false integrity pass.
  This is a verifier defect, not proof of keyed cryptographic protection against rewriting an entire
  log. This revision uses `sha256-chain-v1` with optional AES-GCM encryption.
- Fix in Task 3: separate strict streaming verification from best-effort display reads; validate
  record shape and contain decode/decrypt/I/O errors. Keep existing event bytes unchanged.
- Fix commit: `4a6d465` (strict streaming verification, bounded diagnostics, known-tail checks).

### I2 — High: retention rewrites and breaks a valid audit chain

- Location: `agent_host/audit_logger.py:427–473`; constructor `:132` invokes retention automatically.
- Reproduce: `test_retention_keeps_a_verifiable_history`: append a valid old event then a current
  event; verify; prune 30 days; verify again.
- Observed: valid before pruning, `Hash-chain mismatch at event #1` afterward. The current event
  still references the removed event. The active file is rewritten with mode `w` without the writer
  lock, also exposing concurrent appends to loss.
- Expected: maintenance preserves immutable audit history and verifiable segment boundaries.
- Fix in Task 3: never remove individual records from an existing chain. Preserve mixed-age
  segments; archive a wholly expired segment unchanged under the same lock as writes. Explicitly
  document that this archives history rather than reclaiming its bytes; do not silently rehash or
  erase old events to obtain a green verifier.
- Fix commit: `8f03d05` (mixed-age segments preserved; expired segments archived unchanged).

### I3 — High: same-second rotations overwrite an earlier audit archive

- Location: `agent_host/audit_logger.py:481–512`.
- Reproduce: `test_rotations_preserve_both_archives`: freeze the timestamp; write/rotate, then
  write/rotate again with a small threshold.
- Observed: both rotations choose the same path and POSIX rename replaces the first archive.
- Expected: each archive remains byte-for-byte intact; rotation and concurrent writing are
  serialized, and a new active segment has a defined independent chain start.
- Fix in Task 3: collision-safe no-overwrite archive creation, writer synchronization and active
  tail reset. Test collision, subsequent append/verify, and failed rotation preservation.
- Fix commit: `5f9116c` (unique, synchronized and flushed archival; active chain reset).

### I4 — High: startup cleanup selects backends belonging to another checkout

- Location: `scripts/start_latest_app.sh:249–263`, `:292–312`, `:319` onward.
- Reproduce: `test_startup_cleanup_does_not_select_another_checkout`: feed the actual selection
  functions a fake process `99991 /tmp/unrelated-project/.venv/bin/python -m agent_host.main --server`.
- Observed: PID 99991 enters the termination list despite a different PROJECT_ROOT. Global matches
  include `-m agent_host.main` and `AIAgentApp`, followed by child/process-group collection.
- Expected: starting one checkout never stops an unrelated checkout or its work.
- Fix in Task 3: require evidence of checkout/run ownership before adding any process; remove broad
  global name matching and do not expand a proven process into an unproven shared process group.
  Validate with stubbed process inventories and kill recording, never a live app.
- Follow-up reproductions found the same ownership error in the exit trap, active-lock replacement,
  backend-port eviction and frontend PID lookup. Temporary checkout fixtures also confirmed shared
  build, app-bundle and toolchain-cache paths; macOS-style leading PID padding prevented owned
  process discovery. All probes execute setup/selection functions with simulated OS process data.
- Implemented: checkout-derived identity, exact root-qualified command or matching identity before
  cleanup, verified descendants without process-group signals, a clear busy-port/active-lock refusal,
  exact checkout bundle PID lookup, and distinct default lock/build/bundle/toolchain paths. Explicit
  build-directory overrides remain owner-controlled. A legacy app without ownership proof is left
  running; live LaunchServices/TCC behavior is untested because app launch is forbidden.
- Fix commit: `bbe9468`.

### I5 — High: concurrent note appends acknowledge success while losing one addition

- Location: `agent_host/adapters/tools/manage_notes/handler.py:128–165`;
  `agent_host/memory/store.py:2104`.
- Reproduce: `test_note_appends_do_not_overwrite_each_other`: two creates targeting the same note,
  with a barrier after both actual SQLite reads and before their updates.
- Observed: both return `ok=True`; final content contains the original and just one addition.
- Expected: both additions survive, or an explicit conflict is returned. A deleted target must
  return a clear unsuccessful result, not `updated['title']` on None.
- Fix in Task 3: put append/read/version/write in one SQLite write transaction behind a memory
  operation; retain encrypted versions and deletion semantics. Do not use an event-loop-only lock
  that fails to protect other threads or store instances.
- Implemented: store/manager append operation with a SQLite write transaction spanning the current
  content read, encrypted history snapshot and replacement. The handler uses the fetched note only
  for formatting metadata, then reports failure if the append target vanished or became unreadable.
  Existing replacement/pin/title edits share the transaction to avoid overwriting an overlapping append.
  Tests use independent stores and force one append to pause after reading, while another tries to write.
- Fix commit: `c48a7d4`.

### I6 — High: Gemini timeout settings are interpreted 1,000 times too short

- Location: `agent_host/gemini_client.py:93–118`, `:168–173`.
- Reproduce: `test_gemini_timeout_has_seconds_semantics` with 180 and 0.25 seconds, capturing client
  options without constructing a real SDK client.
- Observed: 180 becomes `HttpOptions(timeout=180)` = 180 milliseconds; 0.25 raises Pydantic
  ValidationError because the SDK accepts integer milliseconds.
- Local dependency evidence: installed `google/genai/types.py:1927–1928` documents milliseconds;
  `_api_client.py:219` divides the value by 1000 for the transport. No internet lookup was needed.
- Expected: 180 seconds becomes 180000 milliseconds; valid fractional seconds work; invalid and
  non-finite values receive a clear configuration error before constructing the SDK client.
  The owner later required no fallbacks; this supersedes the original default-on-invalid proposal.
- Fix in Task 3: validate finite positive seconds and convert once at the SDK boundary, covering
  both configured timeout variables and both client modes.
- Implemented: finite-positive validation, overflow check, and one ceiling conversion from seconds
  to integer milliseconds at the SDK boundary. Both API modes and both configuration variables are
  covered; an invalid primary value cannot silently select the secondary/default timeout. Unset
  configuration retains the SDK's normal default. No real SDK client or network request was created.
- Fix commit: `6497280`.

### I7 — High: mixed text/tool responses lose Gemini continuation metadata

- Location: `agent_host/gemini_client.py:997–1024`; consumer
  `agent_host/core/orchestrator.py:477–486` (read only).
- Reproduce: `test_text_plus_function_preserves_thought_signature`: real SDK response object with
  text plus a function-call part carrying a fixture thought_signature.
- Observed: text and function call are parsed, but `model_content` is None because content capture
  is inside the no-text fallback. The orchestrator therefore reconstructs the call without the
  original signature.
- Expected: preserve the full model content regardless of whether `.text` succeeds.
- Fix in Task 3: capture/coerce candidate content independently from text fallback. Keep tests for
  tool-only and wrapped SDK objects; do not modify the off-limits orchestrator.
- Limit: signature loss is reproduced locally; no live API rejection was attempted.
- Implemented: preserve the full first candidate content independently of visible-text extraction,
  including all tool parts and their signatures. SDK content retains object identity; wrapped content
  is validated with the existing SDK conversion. The original response is not mutated. The text
  property is read once, and private thought text remains excluded in the real SDK fixture.
- Fix commit: `fe1be3f`.

### I8 — Medium: a global delta cursor compares unrelated per-session counters

- Location: `agent_host/memory/store.py:882–894`, `:1008–1039`, other version increments;
  `ui/AIAgentUI/State/AppState.swift:3302–3315` (consumer).
- Reproduce: `test_session_delta_includes_new_and_less_active_sessions`: rename one session five
  times, obtain the cursor, create another session, then request changes since that cursor.
- Observed: the new session is absent. Each session starts at 1 and increments independently, but
  the client treats the highest value as a database-wide cursor and returns after the delta fetch.
- Expected: a change in any session must sort after the cursor from previous changes.
- Fix in Task 3: use a transactional global monotonically increasing revision for session changes,
  preserving HMAC verification and migration compatibility. Cover interleaved sessions, pagination,
  restart and deletion of the highest-version session so cursors cannot move backward.
- Implemented: a persistent SQLite revision clock allocates a unique revision in the same write
  transaction before reading/updating each session. Creation returns its actual revision; deleting
  all sessions never rewinds the clock. Legacy rows migrate atomically to distinct revisions above
  the old maximum, preserving encrypted contents and HMAC fields. Concurrent initializers migrate
  once. Invalid clock metadata or migration overflow raises without quarantining/replacing the DB.
  Physical deletion semantics remain unchanged; this is not a deletion-tombstone protocol.
- Fix commit: `37480b4`.

### I9 — Medium: failed/cancelled screenshot request sends leave pending futures

- Location: `agent_host/adapters/tools/read_screen/handler.py:36–51`.
- Reproduce: `test_capture_send_failure_releases_future`, disconnect and cancellation variants.
- Observed: `pending_screen_captures` retains the request/future after the task exits. Both sends
  occur before the cleanup try/finally and before the 30-second timeout begins.
- Expected: every exit releases the request, and the deadline includes dispatch as well as reply.
- Fix in Task 3: place the complete send/wait lifecycle under timeout and unconditional cleanup;
  cancel an unfinished owned future and preserve cancellation propagation.
- Implemented: one timeout covers both sends and the reply. Every exit cancels the unfinished
  owned future and removes only its own registration; external cancellation and transport errors
  propagate. A typed reply plus explicit timeout flag replaces the incompatible object sentinel,
  also clearing the original mypy error. Tests use fixture payloads only, never a screen or app.
- Fix commit: `8287543`.

### I10 — Medium: cancellation while dispatching a device tool leaks its future

- Location: `agent_host/ipc/device_tool_router.py:114–156`.
- Reproduce: `test_device_send_cancellation_releases_future` cancels while the send callback waits.
- Observed: a pending proxy remains; the first try catches Exception, not cancellation. Its send
  is also outside the configured proxy deadline.
- Expected: pending state is cleaned on every exit, even during dispatch; Stop remains cancellation.
- Fix in Task 3: one lifecycle try/finally and deadline around send plus reply, cancel unfinished
  futures, and propagate CancelledError rather than turning owner cancellation into normal success.
- Implemented: the configured deadline covers dispatch and reply, with unconditional owned-future
  cleanup for send errors, reply errors, timeout and cancellation. Stop propagates as CancelledError.
  A failed device operation never reexecutes on the local machine. Replies arriving during dispatch
  remain valid; late replies after timeout are rejected.
- Active-path follow-through: this checkout does not instantiate DeviceToolRouter. The actual mobile
  branch duplicates its lifecycle in `core/orchestrator.py:2300`. Local IPC tests reproduced the
  same five failures there (cancel during send/reply, send failure, deadline during send/reply),
  with a successful wire reply as control. The owner later requested all failures repaired; the
  matching lifecycle correction is therefore applied narrowly to that branch as well, overriding
  its earlier report-only scope for this defect. No routing fallback or adapter import was added.
  Tests use a scripted model, loopback IPC and temporary encrypted stores, never the GUI app.
- Fix commit: `0f407be`.

### I11 — Medium: Teacher Mode runs synchronous note storage on the asyncio loop

- Location: `agent_host/adapters/modes/teacher/handler.py:110–115`; active hook callers in
  `agent_host/core/orchestrator.py:1281`, `:1389`, `:2483`, `:2498`, `:2551`, `:2568` (read only).
- Reproduce: `test_teacher_storage_keeps_the_event_loop_responsive`: recording fixture store takes
  150 ms and records the thread executing create_note.
- Observed: database work executes on the event-loop thread. Real SQLite contention can therefore
  stall other chats, IPC replies, and Stop for the duration of storage.
- Expected: storage runs off the event loop; note-captured state is set only after success.
- Fix in Task 3: offload the synchronous call, retain status/error reporting, verify cancellation and
  success/failure behavior with a gate-controlled storage double.
- Implemented with `asyncio.to_thread`; a falsey persistence result remains a visible failure and
  leaves capture retryable. Set the saved-state flag before sending the success status so a
  disconnected status sink cannot duplicate the stored note. Cancellation still propagates; an
  already-started synchronous write can finish, and the handler does not claim to roll it back.
- Fix commit: `7efeb0c`.

### I12 — Medium: note reorder says it succeeded without changing display order

- Location: `agent_host/adapters/tools/manage_notes/handler.py:248–266`;
  `agent_host/memory/store.py:2073–2078`.
- Reproduce: `test_note_reorder_changes_the_display_order`: create tabs A/B and request B/A.
- Observed: success message, but list_notes still returns A/B. The handler changes timestamps,
  while the store sorts by tab_order before timestamp.
- Expected: order is persisted atomically, with the default tab and pinning rules preserved.
- Fix in Task 3: a store reorder operation updates tab_order in one transaction; preflight missing,
  deleted and duplicate IDs; reject partial work rather than returning success.
- Implemented as one SQLite writer transaction, including the session revision/HMAC update.
  Requests with missing, deleted or duplicate IDs, or contradictory pad/pin priority, have no
  partial effect. Listed tabs move to the front of their existing priority group; unlisted tabs
  retain their order. Content, pin flags, note timestamps and history are preserved. The handler
  invokes the store once and does not fabricate timestamps or claim partial success.
- Fix commit: `efad705`.

### I13 — Medium: deleting a watched file during scanning kills hot reload

- Location: `agent_host/ipc/hot_reload.py:133–148`, `:219–235`, `:265–274`.
- Reproduce: `test_hot_reload_tolerates_a_file_deleted_during_scan`: actual temp file is removed
  between the directory inventory and FileState.from_path.
- Observed: uncaught FileNotFoundError. In the watch loop this terminates the background task;
  stop() later re-raises its exception, potentially interrupting subsequent shutdown cleanup.
- Expected: normal editor deletion/rename races are tolerated and later changes are still observed.
- Fix in Task 3: treat vanished files as deletions, contain recoverable per-file errors, and ensure
  watcher shutdown cannot abort the server's remaining cleanup.
- Implemented with one stat snapshot per discovered file. A vanished tracked file is reported as
  deleted once; a vanished new file is ignored. Other per-file OS errors are logged and retried
  without discarding prior state. Shutdown logs a failed watch task and clears its reference so
  subsequent server cleanup can continue. No module reload or running app was invoked by these tests.
- Fix commit: `7b05a45`.

## Owner-requested baseline failure repairs and dependency prerequisite

The owner's later instruction, "fix all failures as well no fallbacks", authorizes narrow root-cause
repairs for the failing baseline beyond the earlier report-only code boundary. Privacy, offline
execution, no app launch and the full-green gate still apply. No skip/xfail, weakened assertion or
substitute output is accepted as a repair.

**R1 — cold native OCR exceeds both the wall and temporary-file limits.** Two baseline tests fail
under the required isolated native home. Controlled probes deny the real owner home, all network
and securityd, and use the same accurate Vision OCR. With the original4MiB file limit, even90s wall
fails with `TextRecognition.CRImageReaderError.unknownError`. With16MiB file limit, the actual
worker returns the exact fixture text in47.539s cold and1.099s from a new process sharing that
throwaway cache. CPU10/12s, RSS512MiB and returned-output4MiB limits remain unchanged. The original
15s wall limit also cannot accommodate cold model compilation. Required repair: propagate the
explicit native-home/preferences environment, allow bounded90s/16MiB initialization for image
formats, keep every other parser's limits, and verify actual OCR text with no fallback. Implementation now passes six focused regressions, including real cold/warm OCR; both original reader failures also pass in the full suite. Commit ID is recorded below. Earlier assumptions that native OCR is inherently incompatible with isolation
are superseded by these measurements.

**R2 — an accepted proxy socket can outlive shutdown.** The full I8 run reproduced an idle peer
read timeout. A deterministic loopback probe pauses CPython3.13.16 acceptance before transport
registration, closes the proxy, then resumes: the peer never receives EOF and the server emits an
unraisable detach error. `Server.close_clients()` cannot close a transport not registered yet.
A scratch implementation with synchronously owned accepted sockets and cancel/await cleanup passed
12 lifecycle/protocol controls. The production implementation now owns accept/registration in
one event-loop turn, closes sockets even for tasks cancelled before starting, and shuts down
explicitly after listener/task-creation errors. Five permanent lifecycle regressions and existing
protocol/security/architecture controls pass with resource/unraisable warnings treated as errors.
Full verification found no proxy failures or new failure category; the commit ID is recorded
below. HTTP authentication, SSRF policy, address pinning and byte/request budgets are unchanged.

**R3 — coverage instrumentation inflates the replay benchmark's wall-time budget.** Full runs
observed rename_files92.66–104.9ms/turn against80ms and send_form81.6ms/turn; later runs alternated
pass/fail. Neither iterative fixture traversal nor bounded parser/fingerprint caches met the budget,
so none was applied. A controlled CTracer/SysMonitor/CTracer/SysMonitor comparison then ran the
unchanged seven-scenario benchmark with coverage enabled throughout. CTracer rename timings were
96.62/81.40ms; SysMonitor48.38/24.56ms. Both engines recorded exactly the same2089 executed source
lines, with zero missing/extra lines in either repeat, and every non-host benchmark metric was
identical. The installed coverage library supports Python3.13 `sys.monitoring` for this project's
existing line coverage; branch/dynamic-context options are not currently enabled. Required fix:
configure that supported low-overhead engine, prove the actual collector is selected and make an
unsupported-core fallback fail visibly. Do not alter timing thresholds, code validation or coverage
scope. The supported engine is configured, and unsupported-core warnings now raise before tests
can run with a substitute collector. Both regression tests and all20 existing benchmark tests pass;
the unchanged benchmark also passes in the full suite. Raw comparison retained in scratch
`coverage-core-comparison.json` and `task3-benchmark-core-probe.log`.

**R4 — diagnostic SQLite test fixtures leave connections open.** The I12 full run emitted36
warnings. A focused run forcing collection at each test teardown and treating resource/unraisable
warnings as errors produced29 passed/12 teardown errors, all in the new note-reorder and session
revision fixtures. A SQLite connection context commits/rolls back but does not close the handle.
Expanding the same strict probe to the older cursor-sync and session-HMAC fixtures produced
46 passed/20 teardown errors in2.52s. Thirteen transaction contexts across these four files own
unclosed handles. Each now has explicit close ownership outside its transaction context,
preserving commit/rollback behavior. The same strict check now passes all46 tests in2.36s without
warnings. Full-suite validation with resource/unraisable warnings elevated to errors found no
SQLite leak; it exposed two additional fixture ownership failures documented below. No warnings
are suppressed, and production behavior is unchanged.

**R5 — the browser launch environment drops native-home isolation.** Before enabling any real
browser test, an intercepted launch and an actual Foundation subprocess using the exact filtered
environment reproduce two failures: missing `CFFIXED_USER_HOME`, and `NSHomeDirectory()` resolving
the real owner path despite a temporary `HOME`. The probe denies all owner-home access except
worktree reads and ancestor metadata, all network and native preference/security services; it
only observes the returned path string. No real browser or owner Library access occurs. Required
fix: preserve both explicit native-home/preference settings, keep secrets excluded, and extend the
test-only native file sandbox to browser workers. Implemented and passing28 focused checks,
including actual Foundation home resolution and architecture controls. The older parser isolation
test now retains the full shared owner-home boundary. An OS sandbox probe successfully loads the
exact generated browser policy with a harmless Python worker; no WebKit/browser is substituted
for rendering evidence. The strict full suite has only the missing-WebKit failures and no
resource warnings/errors.

**R6 — the shell workload harness leaves its subprocess pipes open.** The stricter R4 run
exposes unclosed stdin/stdout when the shared harness fixture is released. Three focused real
temporary Python-worker tests fail: clean exit, already-exited child, and failed spawn leaking
the separately opened stderr log. Both pipes now close after process/reader shutdown, all three
streams have cleanup ownership, and failed spawn closes the log before propagating the error.
All three regressions pass with resource/unraisable warnings treated as errors; the strict full
run also confirms the pipe warnings are gone. No GUI app is used by these probes.

**R7 — mixed async test runners lose an implicitly created event loop.** A minimal transition
from one pytest-asyncio test to one AnyIO test reproduces an unclosed event loop and both of its
Unix self-pipe sockets (2 tests pass, 1 teardown error). AnyIO-only controls pass. The installed
pytest-asyncio1.3 policy context calls `get_event_loop()` before installing its runner, creating
an otherwise unused Python3.13 default loop; AnyIO later replaces it. Required fix: ensure the
test session begins with no implicit ambient loop and verify real plugin transition/cleanup.
The session now explicitly starts without an ambient default loop, so each runner owns the
loop it creates. The real child-pytest regression and120 focused integration/scenario/adapter/
architecture checks pass under strict resource/unraisable handling. The strict full suite now
has only missing-WebKit failures and no resource warnings/errors. No warning suppression or
application event-loop changes are involved.

**R8 — five remaining baseline Ruff import failures.** I1/I6 already removed two of the
original seven failures. The remaining lint run identifies the implicit `BrowseWebPlugin`
re-export, late `sys` imports in browse_web DNS/handler modules, the unused handler-level
`drawbridge` import, and the logger statement preceding canonical error re-exports in
`tool_parser.py`. Required fix: make the re-export explicit, move imports before executable
statements, and remove the redundant import while preserving the imported client/policy types.
Implemented with no added lint suppression or runtime fallback. Ruff across the plan baseline
scope (`agent_host tests`) and mypy now pass. The strict full-suite check passes all import/behavior controls but exposes an
independent30s timeout in the R7 child-pytest regression. R10 separately repairs child cleanup
ownership, with its original limit and resource assertions retained.

**R9 — the headless workload harness does not bind its native home.** Its explicit launch
environment includes a temporary `HOME` but omits the Foundation home/preference settings.
An actual Foundation worker launched through `HarnessApp`, with the owner home, network and
preference/security services denied by an independent sandbox, returns the real owner path.
That proves the path-resolution error, not a historical owner-file access. Three additional
negative cases show missing/empty/relative homes reach process creation. The helper now requires
an explicit absolute home before opening resources and copies the supplied environment with
native home/preferences bound to it; the caller's dictionary is unchanged. Seven focused native
home and stream-cleanup checks pass; the full strict suite has only missing-WebKit failures. This
changes the headless test driver; no GUI application launch or production shell-policy change
is involved.

**R10 — the child pytest regression inherits cleanup of unrelated runs.** R8's full run
exposes its30s subprocess guard. A diagnostic completes the actual two plugin checks in0.37s
but takes 24.137 s overall; the visible import profile records 0.272 s. The installed pytest
allocates its default shared temporary root and registers old-run deletion at interpreter exit.
A deterministic reproduction creates five synthetic earlier runs under a private temporary root:
the child passes both async checks but deletes their evidence. The regression now passes a private
`--basetemp` below its own test directory, preserving those sentinel files. The original30s guard,
real plugin transition and strict resource assertions remain unchanged. The cleanup mechanism is
confirmed; the original timeout's stack was not captured, so its exact time split is not claimed.
Focused async-runner, coverage and architecture checks pass28/28. The full strict suite
passes this regression in0.451s and has only the missing-browser failures.

**R11 — repository-wide lint also covers three older evidence/report scripts.** The plan's
`agent_host tests` scope is clean after R8, but `ruff check .` exposes20 additional errors in
two historical native-verification scripts and `scripts/generate_architecture_report.py`.
The repairs expand grouped imports/compound statements and remove five unused local bindings,
retaining every chart call. Syntax compilation and normalized AST comparison confirm only these
changes; none of the report or native-verification scripts was executed. Repository-wide Ruff
now passes with no exclusions, ignores or runtime fallback added. The final strict full-suite result is recorded below.

The missing isolated WebKit2370 dependency is now restored by the owner's explicitly authorized
read-only cache copy. All47 real local-origin renderer/containment tests and the full5,120-test
suite pass (8 existing skips, no warnings/errors). No renderer workaround, test skip, substitute
engine or external download was used. Earlier missing-browser runs remain in the verification
log as history; they are not browser acceptance evidence. The original native-worker isolation
limits remain recorded in `baseline.md`.

## Review coverage and negative results

| Area | Work performed and limits |
| --- | --- |
| IPC | Reviewed server connection/auth/framing/dispatch/disconnect paths, proxy router and streaming lifecycle; hot-reload lifecycle fully read. Existing framing/regression controls pass. Rate limiter is off limits; queued terminal rate-limit fixes were not re-reported. |
| Audit | Full logger and adapter read; strict/tolerant parsing, rotation, retention, writer locking and encrypted fixture probes. No production audit data or master key was read. |
| Memory | Reviewed SQLite connection/repair boundaries, session lifecycle/versioning, note read/update/order/version paths, manager threading and embedding cache behavior. Real temp SQLite probes reproduced I5/I8/I12. CryptoBox and embedding service read; not a cryptographic implementation audit. |
| Modes | Direct/Plan/Teacher handlers read; Plan clarification/approval/alignment helpers and orchestrator call sites inspected. Whole-reply approval control passes; no state-machine bypass established. |
| Gemini | Init/privacy/timeout, sync/async retry, response conversion and continuation metadata reviewed against the installed SDK. No paid or live request, catalog lookup or external network call. |
| Startup | Composition wiring, main startup/shutdown/task cancellation, run_backend/dev_env/daemon scripts and restart process selection inspected. Startup helper tests pass; selection-only probe confirms I4. `start_latest_app.sh` is under scripts/, not at the repository root named in the plan. No launcher was executed. |
| Swift state | Separate ChatState/ConnectionState/UIThemeState and conversation buffering inspected; AppState startup/reconnect/session delta/history token checks reviewed. Backend fixture confirms the cursor defect used by the UI. No live SwiftUI/AX behavior was claimed. |
| Swift IPC | SocketManager connection generations, parser reset, timeout, continuation cleanup and TLS delegate read; IPCClient pending RPC registration/failure/timeout paths inspected. No independently reproduced Swift-only defect is asserted. |
| Chat views | MessageListView lifecycle/scroll tasks, ResponseBubble parse cancellation/result guards, input/content composition reviewed. Not a visual or frame-time evaluation. |

The StateReportPipe FD-reuse hypothesis from Task 1 remains unconfirmed and is not an infrastructure
finding. No source was changed merely because it looked suspicious. No app, daemon, Keychain,
external site, real user document or other worktree was modified by these probes.

## Task 3 verification log

- I1 `4a6d465`: RED 9 failures/1 control; added tail RED 2 failures/11 passes; final focused 27 passed in 0.43 s. Full pytest: 4904 passed, 24 failed, 8 skipped, 484.81 s (wall487.465 s). XML comparison: no new failures; one missing-WebKit timing-related baseline failure passed on this run. Changed-file ruff clean; mypy exactly the original read_screen line49 error. Task 3 baseline gate remains unmet.
- I3 `5f9116c`: RED6/6 failures; durability RED1/1; focused32 passed in0.46s. Full4911passed24baselinefailed8skipped470.95s (wall473.558s), XML confirms no new failures; changed-file ruff clean. No live crash/power-loss test; fault injection verifies ordering and preservation.
- I2 `8f03d05`: RED9 failures/1 control; focused42 passed in0.52s. Full4921passed24baselinefailed8skipped476.13s (wall478.749s), XML confirms no new failures. Ruffclean, mypy exactly baseline1. Retention no longer reclaims disk space or repairs prior damaged chains; original archives are preserved.
- I4 `bbe9468`: final added RED8 failures/16 controls after initial ownership and cache reproductions; focused28 passed in1.34s. Final full4944passed25failed8skipped389.94s (wall391.759s). All failures remain in WebKit/OCR suites; the 0.25s timeout case now reaches the missing-WebKit error before its deadline, accounting for the fluctuating failure count. Ruffclean, all three edited shell scripts pass bash syntax checks. No app or real OS process was launched/signalled by the startup regression probes.
- I5 `c48a7d4`: RED8 failures (lost append and deleted-target crash, plus missing atomic API); final focused65 passed in4.73s, including architecture checks. Full4953passed25WebKit/OCRfailed8skipped478.38s (wall505.807s); XML confirms no other failure categories. Ruffclean; mypy still has the original read_screen assignment error, now scheduled for repair under the owner all-failures instruction. One encryption assertion initially assumed bytes rather than the actual JSON string storage; corrected to test plaintext absence in the stored string.
- I6 `6497280`: RED50 failures/2 controls; focused76 passed in0.72s. Full5005passed25WebKit/OCRfailed8skipped385.33s (wall387.372s); XML confirms no other failures. Ruffclean, including the pre-existing late-import issue in the edited client; mypy still one pending read_screen error. Invalid explicit settings fail clearly per the owner no-fallback instruction.
- I7 `fe1be3f`: RED3 failures; focused79 passed in1.30s. Full5008passed25WebKit/OCRfailed8skipped416.20s (wall418.486s); XML confirms no other failures. Ruffclean; mypy remains the one pending read_screen error. Native and wrapped SDK fixtures retain every signed part without mutating the response or exposing its private-thought text as visible text.

- I8 `37480b4`: RED11 failures/1 control; expanded focused42 passed in1.16s (14 new tests).
  Full5021passed26failed8skipped403.44s (wall405.252s). No session/memory failure;25 remain the known
  WebKit/OCR failures, plus newly observed idle-proxy shutdown timeout at
  `test_browse_render.py:438`. That additional failure is queued for required root-cause repair under
  the owner all-failures instruction; it is not dismissed as an acceptable baseline. Ruffclean;
  mypy remains the one pending read_screen error. Concurrent legacy migration and failed-migration
  preservation are covered.

- I9 `8287543`: RED8 failures/2 controls; focused37 passed in1.56s, including lifecycle and
  architecture checks. Full5032passed25failed8skipped467.43s (wall469.237s). This run had24 known
  WebKit/OCR failures (the0.25s deadline case passed), and a newly observed replay-benchmark timing
  failure: rename_files92.66ms/turn exceeds its80ms budget. Keep that budget intact and investigate;
  the prior proxy race still requires its reproduced fix even though this run passed that test.
  Ruffclean; mypy now succeeds with zero errors across187 source files.

- I10 `0f407be`: router RED5/3 controls; actual prompt-path RED5/1 control; final focused49
  passed in6.46s, including local IPC and architecture checks. Final full5046passed25failed8skipped
  446.52s (wall448.959s):24 known WebKit/OCR failures plus the replay timing failure. A temporary
  observer measured GC/CPU timings without changing assertions, budgets, coverage or GC settings;
  its evidence is diagnostic, and the final baseline must also pass without it. Earlier router-only
  full5040passed25failed499.00s is superseded. Ruffclean; mypy zero errors. The lifecycle repair covers
  both the standalone router and the actual inline mobile dispatch, with no local reexecution.

- I11 `7efeb0c`: RED4 failures/1 control; focused30 passed in1.50s, including architecture
  checks. Full5051passed25knownWebKit/OCRfailed8skipped401.47s (wall403.442s); XML confirms no new
  failure category. The unchanged replay timing check passed on this run, but its earlier timing
  failures remain recorded and must be checked in the final full baseline. Ruffclean; mypy zero.

- I12 `efad705`: RED14 failures; a further pre-pad creation regression failed in the first
  implementation and then passed after unique tab positions were fixed. Final focused69 passed
  in3.80s (15 new tests), including memory/architecture controls. Full5066passed25knownWebKit/OCRfailed
  8skipped497.37s (wall500.479s); XML confirms no new failure category and the unchanged benchmark
  passed again. Ruffclean; mypy zero. Both note-write and session-metadata failure injection prove
  rollback, including the global revision. No content/history rewrite or partial-success fallback.

- I13 `7b05a45`: RED6 failures; focused32 passed in2.03s, including scanning and architecture
  controls. Full5072passed25failed8skipped582.45s (wall584.705s):24 known WebKit/OCR failures plus the
  recurring replay timing failure (rename_files94.55ms/turn against80ms). No hot-reload failure. Ruffclean; mypy zero. No running app or
  module reload used; real temporary-file race and task-lifecycle checks only.

- R1 `66ad4d5`: RED4 failures/2 non-image controls in17.47s; focused6 passed in49.64s,
  with exact real fixture text from cold and warm workers. Full5079passed24failed8skipped657.81s
  (wall659.858s):23 missing-WebKit-related failures and1 known replay timing failure. Both original
  OCR failures and all new OCR checks pass. Ruffclean; mypy zero. Native home, output, CPU, memory
  and no-network controls remain explicit; the temporary test-only env override is removed now
  that production preserves the native-home settings. Cold compilation adds real work to the suite;
  no cache from the owner's Library or substitute OCR output was used.

- R2 `3bc565e`: RED5 failures, including the idle peer EOF
  timeout; focused39 passed in1.60s (wall23.35s), with resource/unraisable warnings elevated to
  errors. Full5085passed23failed8skipped36warnings595.36s (wall597.049s):22 missing-WebKit cases and
  the known replay timing failure (rename_files105.03ms/turn against80ms). No proxy regression or
  new failure category; changed-file ruff clean and mypy zero. Loopback fixtures only.

- R3 `9e25f91`: RED2 configuration failures in2.94s
  (wall3.607s); focused22 passed in7.73s (wall29.381s), including all20 unchanged benchmark tests.
  Full5088passed22missing-WebKit-failed8skipped36warnings481.48s (wall490.198s). XML confirms no
  non-browser failure, and source line coverage remains82%. Changed-file ruff clean. No benchmark
  threshold, functional assertion, coverage scope or application source was changed.

- R4 `2bb0eac`: strict diagnostic RED46 passed/20 teardown
  errors in2.52s; the same check after13 explicit connection closes passes46/46 in2.36s
  (wall26.177s). Changed-file ruff clean. Full with resource/unraisable warnings as errors:
  5085passed24failed8skipped1error480.44s (wall482.271s). The23 browser failures are the missing
  dependency; the remaining failure/error are R6/R7 cleanup warnings, not functional or
  architecture assertion failures. None of the36 prior SQLite warnings recurs. Those newly
  exposed owners are scheduled for separate fixes; the full-green gate remains unmet.

- R6 `b46955c`: RED3 failed in0.64s (wall1.342s); focused3
  passed with strict resource/unraisable handling in0.53s (wall1.21s). Ruff clean. Full strict:
  5089passed24failed8skipped462.56s (wall464.378s). XML confirms23 browser-dependency failures and
  only the known R7 event-loop finalizer. The first computer-use integration test, previously
  interrupted by harness pipe finalizers, now passes. No SQLite or Popen stream warning recurs.

- R7 `da91029`: the isolated real-plugin regression failed
  with the abandoned loop and two sockets (repo RED1 failure in15.73s, wall22.601s). Focused120
  passed in21.34s (wall22.118s), including real plugin transition, integration/scenario/adapter
  and architecture checks with diagnostic GC and strict warnings. Ruff clean. Full strict:
  5091passed23missing-WebKit-failed8skipped464.87s (wall466.644s), no warnings/errors. XML confirms
  every non-browser check passes, including the unchanged replay timing check.

- R5 `b5573ca`: RED2 failures in0.61s (wall20.979s),
  missing native override and actual Foundation home resolving outside the temporary directory.
  The first fixed run exposed only Foundation's `/var` spelling for `/private/var`; the test now
  allows those two exact temporary names and verifies they identify the same inode before
  accepting the result. Focused28 passed in1.70s (wall8.469s); the generated browser sandbox loads
  successfully in the OS with a harmless worker (1 passed,0.36s). Ruff clean, mypy zero. Full
  strict5094passed22missing-WebKit-failed8skipped484.52s (wall486.341s), no warnings/errors.

- R9 `19293be`: RED4 failures in0.51s (wall1.959s);
  actual native-home mismatch and unsafe home values reaching process creation. Focused7 passed
  with strict resource/unraisable handling in0.91s (wall1.56s), including all existing stream
  cleanup regressions. Ruff clean. Full strict5097passed23missing-WebKit-failed8skipped500.77s
  (wall524.825s), no warnings/errors. All45 real shell workloads and the benchmark pass. This
  confirms the test launch boundary's native home; it does not retroactively prove which paths
  earlier harness executions accessed.

- R8 `9911432`: plan-scoped Ruff RED5 import failures
  (wall1.177s), green zero (wall0.647s); mypy zero across187 source files (wall2.498s).
  Full strict5097passed23failed8skipped629.73s (wall632.323s), no warnings/errors. XML
  attributes22 failures to the missing browser and one to the R7 child-pytest subprocess
  exceeding its30s guard. All other checks, including the replay benchmark and real shell
  workloads, pass. The unrelated child-runner timeout remains a separate repair; no lint
  ignore, test skip, assertion relaxation or runtime fallback was added.

- R10 `7713321`: synthetic old-run retention RED1 failed
  in2.19s (wall4.007s); focused28 passed in4.87s (wall5.915s), including real async plugins,
  coverage configuration and architecture. Full strict5097passed23missing-WebKit-failed8skipped
  460.32s (wall462.000s), no warnings/errors. XML confirms only18 render and5 containment
  failures, all in the unavailable-browser suites; the async regression takes0.451s. This
  validates its private temporary-directory ownership without changing the30s guard.

- R11 `ef77e09`: broader repository-wide Ruff RED20 errors
  (wall0.717s), green zero (wall0.518s). Three files pass syntax compilation and an AST
  comparison permitting only split imports and the five unused-local removals; chart calls
  and native verification control flow are retained. Those standalone scripts were not run.
  The same frozen-source full run validates R10/R11:5097passed23missing-WebKit-failed8skipped,
  460.32s (wall462.000s), no warnings/errors. Only R10 and these lint repairs were uncommitted
  during that run; they are committed separately by finding. No repeated full run is needed
  for the intervening report/commit bookkeeping.

- Task3 gate closure: authorized WebKit cache copy; focused47 passed38.70s (wall57.455s).
  Full strict5,120 passed,8 existing skips,zero failures/errors/warnings in473.16s
  (wall475.274s). All final non-browser checks above use identical source; performance does
  not regress. No code change or assertion/threshold relaxation accompanied the dependency copy.
