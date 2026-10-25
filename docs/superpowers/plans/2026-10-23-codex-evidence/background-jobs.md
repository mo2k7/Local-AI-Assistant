# Task 9 — background readiness, logs and actual exit status

Worktree: `ai-agent-codex-audit`, branch `codex/infra-audit`. Reconciled with the
owner-authorized inbound main merge `17eba53` (main `7f15ef0`). Task 9 is complete; its final gates and limitations are recorded below.

## Behavior

- Background runs may wait for a regex in their redacted log. The pattern is at
  most 200 characters; the readiness deadline is 1–120 seconds. The already-locked
  `regex` dependency is now direct, with an enforced 25 ms match deadline off the
  event loop. There is no unbounded-regex fallback. Timeout leaves the job running;
  cancellation stops it. Audit stores the pattern's hash and length.
- `logs` reads only a job belonging to this chat, through an ordinary sandboxed,
  network-denied shell run. A fixed Perl reader opens with `O_NOFOLLOW|O_NONBLOCK`
  and checks the original device/inode, current uid, regular-file type and one link.
  The app validates `log_read_job_id` against its held logs and retains the original
  descriptor until the read finishes. Missing, expired or replaced logs fail closed.
  No backend raw-file read or extra sandbox access is introduced.
- Filtering/redaction happens before line paging or readiness matching. Logs keep
  the original job's Git section filter. Snapshot offsets count redacted lines;
  an unfinished live line is replayed after appends. An observed shrink sets
  `log_reset`. This is not lossless paging across unseen rotation. A snapshot must
  fit the contiguous 4 MB wire capture; gaps/overflow fail explicitly.
- The native engine keeps each background command as an owned child. Real waitpid
  metadata supplies exit code or signal, and Stop/chat end terminates and reaps its
  process tree. The former command-writable status file is removed. The existing
  200 ms early-exit window, safe 16 KiB failure tail, pinned fd 4 and 8 MiB two-file
  log rotation remain. A job cannot spoof its status with log text.
- Backend registration precedes sending the run, preserving a completion that
  arrives immediately after `done`. Completed jobs are shown once by `jobs`; native
  snapshots retain bounded completions so IPC coalescing does not lose them. Live
  jobs are never evicted to make space; both sides cap them at 50. Native log
  retention evicts completed logs rather than a still-running service's descriptor.
- The redesigned terminal keeps a background row Running until completion and
  displays its actual exit/signal, elapsed time and cwd. C23 Open in Terminal and
  C24 Not run behavior are preserved. No Terminal launch or real app launch occurred.
- Known `python -m http.server` launches request network approval. The single
  corresponding frozen classifier case was updated intentionally; unrelated
  snapshot entries were not regenerated.

## Bugs reproduced and repaired

- **Security/resource:** cancelling the state-report reader could close a descriptor
  before its queued read began; that read could consume a later run's reused fd.
  A suspended-queue regression reproduced the loss. DispatchSource cancellation now
  owns read-fd closure, after the reader has stopped.
- **Security:** path-only log reads could reveal a replacement file. Actual symlink,
  hard-link and ordinary-file replacements are rejected. Native binding keeps the
  inode pinned for the entire read, including retention/lifecycle changes.
- **Resource:** completed-job churn evicted an older live log, disabling its bounded
  rotation. A 65-job native regression proved it; retention now preserves live logs.
- A snapshot taken while an owned child finished could erase its real exit code
  with an unknown legacy status. A deterministic interleaving reproduced exit 3
  becoming null. Snapshot selection now captures legacy ownership under the lock;
  actual owned-child status is updated only by its waitpid path.
- Background startup was displayed as a completed run with no exit status. Native
  IPC tests now require the actual completion to update that same terminal row.
- Reconciliation initially lost early-exit fields and timeout signals; main's
  existing native tests reproduced each loss and remain in the gate.
- The new log identity initially used Int64/UInt64 values unsupported by the existing
  IPC AnyCodable encoder. A real wire-fixture test and native bridge tests failed.
  Wire construction now uses exactly representable Int values.

## Evidence

Logs and exact commands/exit statuses are under
`.superpowers/sdd/2026-10-23-codex-terminal-upgrade/`.

Initial RED evidence: `task9-python-red` (13 failures), `task9-swift-red` (missing
status interface), `task9-log-cursor-red`, `task9-pipe-red`. Reconciliation RED:
`task9-reconciled-swift-red` (17 issues), `task9-retention-red` (2 failures),
`task9-pinned-log-red` (5 failures), `task9-log-lifetime-python-red`,
`task9-native-log-binding-red` (4 failures), `task9-job-status-race-red` (exit 3
became null). `task9-swift-reconciled-green` was an
attempt, not a passing gate: 9 issues exposed unsupported integer wire encoding.

Intermediate GREEN evidence: `task9-python-reconciled` (175 passed, 20.71 s),
`task9-pinned-log-green` (25 passed), `task9-protocol-python` (61 passed),
`task9-log-lifetime-python-green`. `task9-real-jobs-green` was an attempt with
12 passed and one stale approval-wording assertion; it is not the final gate.
The main review's AX fixture readiness repair was already committed in `17eba53`.

`task9-swift-full-final` ran 1,672 tests with one protocol-field documentation
mismatch; all behavior tests passed. The new `log_read_job_id` is now also in the
app's declared field set. `task9-readiness-signal-red` reproduced numeric signal
metadata leaking into a model-result field documented as a signal name; the GREEN
counterpart confirms `SIGTERM`, consistent with ordinary run results.

Final frozen-source gates:

- `task9-swift-full-green`: Swift Testing reports **1,672 tests passed, zero issues**,
  250.336 s test time (329.563 s wrapper including build). Ten existing opt-in tests
  were skipped: one file-Keychain test, two AX-action tests, the child AX-trust test,
  and six snapshot-render tests. Ordinary AX window tests passed; no AX failure is
  being accepted as a baseline. No real application launch or Keychain test occurred.
- `task9-perf-equivalence-green`: every frozen classifier/redaction case matches,
  with the single reviewed network-classification change above.
- `task9-shell-gate-green`: **2,375 passed, zero skips/failures**, 181.44 s
  (182.594 s wrapper), strict ResourceWarning/unraisable warnings. This includes all
  34 shell performance checks, 14 real-engine job workloads and 6 real-engine session
  workloads. A delayed real log becomes ready between 1 and 3 seconds; services are
  stopped/reaped, replacement logs are refused, paging/reset works, and chat end and
  disconnect leave no owned processes. The earlier `task9-shell-gate` had 2,374 passes
  and one outdated doc-test envelope assertion; the test now exercises the optional
  binding, and the entire gate was rerun green.
- `task9-static-final`: zero mypy issues in 193 source files. `task9-lint-final`:
  whole-repository Ruff clean. `task9-lock-check`: lockfile valid, only existing
  Poetry metadata deprecation warnings. No package artifacts or versions changed;
  the existing locked regex package became a direct dependency offline.
- `git diff --check` clean; `main.py` remains 1,395 lines. The new Swift test file is
  registered in the Xcode project. The prior guarded macOS Xcode build passed at the
  integration checkpoint; the plan's final gate will build the final app again.

The pre-integration Task 9 stash is retained as a recovery checkpoint. These are
headless engine and unit/integration results, not a live application/visual review.
