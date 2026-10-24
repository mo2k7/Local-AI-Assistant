# Terminal upgrades — Tasks 6 onward

Task5 closed with `20c862b` (native paths/toolchain compatibility), after `ee88451`
(prompt detection past the cap) and `7189671` (completed collector lifetime).
The default beta Swift Build limitation remains as documented in `terminal-review.md`;
this work does not claim that build engine succeeds under the strict sandbox.

## Task 6 — diagnostic-preserving output

The original final Python head/tail cap was only the last of three loss points.
Swift stopped raw model capture at 1 MiB, and the backend kept only the first/last
200,000 characters. A final selector alone could not recover errors already lost.

The pipeline now has distinct bounds:

1. Drawer: existing 1 MiB raw-input cap, with its existing streaming redactor.
2. Model: at most 32 MiB contiguous raw capture, one complete Swift redaction pass.
3. Wire: diagnostic-preserving selection of that redacted text, at most 4,000,000
   UTF-8 bytes. This stays within the server's 16 MiB JSON-frame limit even when
   Unicode is escaped. Per-line metadata is allocated only for retained lines.
4. Backend: retains a compliant wire string whole, applies sensitive-section
   filtering and the independent redactor, then selects at most 30,000 characters.

Both selectors prioritize the first 40/last 120 LF-delimited lines, then errors and
file:line diagnostics with two context lines, then warnings. Gaps identify omitted
line ranges. Oversized mandatory lines are clipped within the same budget. A tiny
budget that cannot hold mandatory lines plus markers retains a bounded prefix.
Python `SelectedOutput.omitted_ranges` reports completely omitted lines. The
legacy fast `cap_output` helper and its existing performance assertion remain.

Raw-capture loss, drawer loss, and already-redacted selection omissions are separate
counters. `output_has_gaps` explicitly reports non-contiguous wire selection.
**Security:** section filters cannot safely process fragments whose identifying
diff headers may have been omitted. A required section filter plus a true/malformed
gap flag withholds the output and requests a narrower diff/log. A contiguous payload
is filtered before model selection. No drawer text is used as model output.

### Evidence

All exact commands, statuses and logs are under
`.superpowers/sdd/2026-10-23-codex-terminal-upgrade/`:

- RED: `task6-python-red` (missing selector API), `task6-pipeline-red` (eight
  diagnostic/section-filter failures), `task6-swift-red` (missing wire selector),
  `task6-e2e-red` (real 20 MB log loses its first buried error).
- Review RED/GREEN: `task6-review-python-red` / `task6-review-python-green` and
  corresponding Swift logs cover exception names such as `ModuleNotFoundError`
  and context crossing the first-40/last-120 boundaries. Python: 18 tests passed.
- `task6-e2e-green1`: all seven real-engine output workloads passed, 33.13 s;
  includes 20 MB with three buried compiler errors, 10 MB mixed output, secret
  masking, Unicode/binary handling and a prompt after the drawer cap. No app launch.
- `task6-swift-final`: 1,004 passed, zero issues, 35.449 s (91.083 s wrapper).
- Additional full-check repairs are committed as `0496b41` and documented in
  `task6-gate-repairs.md`.

Final gates on frozen source: `task6-shell-python-final` **2,004 passed, zero
failures/errors/skips**, 224.26 s (226.238 s wrapper), including all shell unit tests,
the full real-engine workload suite and architecture rules. The 20 MB regression
took 4.981 s in this covered run. `task6-ruff-final` checks the entire repository
cleanly; `task6-mypy-final` reports zero issues in 189 source files. Protocol fixtures
and both languages' documentation checks are included in the passing suites.

### Toolchain preparation authorized by the owner

After the missing-toolchain question, the owner explicitly authorized safe work
without restrictions. Official Go/Rust/Node archives were downloaded into the ignored
worktree scratch area and verified against the official SHA-256 manifests. No
downloaded installer has been executed. `toolchains/download-plan.json` records
versions, URLs, hashes and npm package integrity metadata; `toolchain-preparation`
and `node-toolchain-preparation` logs record success. Captured fixture generation
and Task7 implementation begin after Task6 commits. Tests continue to use local
projects/origins and isolated homes.

## Task 7 — structured test and compiler diagnostics

The shell result now optionally includes `structured`, parsed only from the exact
final, filtered/redacted/selected `output` seen by the model. The parser neither
executes tools nor reads files. Approval decisions and card summaries remain
independent of output. Unknown or incomplete counts stay null. At most 50 unique
diagnostics are returned; missing locations use line 0/column null. Background
startup, missing output, refusals and withheld section-filter output do not gain
invented diagnostics.

Forty-five real captures cover passing and failing pytest (verbose, quiet, xdist,
two failures, setup and collection errors), unittest, Jest, Vitest, Go, Cargo
test/build, Swift build/XCTest/Testing, TypeScript, both ESLint formats, mypy,
both Ruff formats, Apple GCC/Clang and make. Their source projects, exact commands,
exit codes, hashes and versions are committed under `tests/fixtures/shell/tool_outputs/`.
The capture README records normalization and environment limitations: Apple's GCC
driver is Clang, the launcher can print a denied temporary-cache write, and beta
XCTest discovery can print a nested-sandbox denial. Positive commands nevertheless
exit 0 and execute both tests; intended negative commands fail with the captured
source diagnostics. No GNU GCC or default SwiftBuild success is claimed.

Review fixed concrete new-parser defects before commit: unbounded integer counts,
XCTest assertion totals mistaken for failed-test counts, an empty unittest traceback
crash, repeated unfinished Swift/Rust tokens causing excessive CPU, an orphan Rust
error reusing an unrelated location, and missing pytest collection/class locations.
All have RED/GREEN regression evidence. Rust doc-test summaries are aggregated;
Swift's additional empty test engine does not erase the real test counts. Redaction
is unchanged, including its masking of Go PASS test names.

Evidence under `.superpowers/sdd/2026-10-23-codex-terminal-upgrade/`:

- RED: `task7-parsers-red`, `task7-pipeline-red` (including the real pytest engine
  workload), `task7-malformed-red`, `task7-xctest-count-red`,
  `task7-incomplete-red`, `task7-collection-red`.
- `task7-robustness-green`: **121 parser tests passed**, with coverage enabled,
  including exact fixture results, command/signature recognition, count/location
  edge cases, bounded diagnostics and CPU assertions for every parser.
- `task7-parser-cpu`: nine process-CPU samples per case, 16 command detections ×
  two 1 MB shapes. Largest median **1.574 ms** (limit 5 ms). The repeated unfinished
  Swift token regression previously took 277.13 ms for just 28 KB; it now passes
  its unchanged 5 ms assertion.
- `task7-shell-python-reviewed`: **2,129 passed, zero failures/errors/skips**,
  164.83 s; strict resource/unraisable warnings, all shell tests, complete real-engine
  workloads and architecture rules. The earlier 2,123-test gate also passed before
  the six final robustness regressions were added.
- `task7-mypy-final`: zero issues in 190 source files; `task7-ruff-final`: entire
  repository clean. `git diff --check` clean. No Swift production code changed.

The real-engine pytest workload receives exit 1, one pass, one failure and the
exact failing test/file/line through backend → Swift sandbox → model response.
Protocol documentation includes a structured-value fixture checked against both
the Markdown example and the actual parser. Tests use only local fixtures; no app
launch, Keychain access, owner-file modification, push or merge-back occurred.

## Task 8 — saved output and ordered read-only batches

Each chat now retains up to 20 redacted output snapshots, at most 4,000,000 UTF-8
bytes each. `output` pages that safe text without executing a command; its literal,
case-sensitive `grep` runs before line paging. Unknown, evicted or unavailable output
produces a clear error. Storage cannot recover text omitted before it reached the
backend. The initial result retains its 30,000-character selection limit.

`run_many` accepts 1–8 commands. Every command and its preceding command prefix must
pass the normal read-only/confidence/permission checks before any command runs. The
whole batch holds the session lock, executes in order, and rechecks each command
against the actual carried cwd/PATH. A changed risk is refused without an approval
fallback. Ordinary nonzero exits remain individual results; cancellation, missing
outcomes, refusal, timeout or Stop prevents the remaining commands. Each result has
its run id and each executed command has the existing before/after audit pair.

Security-relevant regression repairs in this task:

- A batch could reuse its old session object after chat deletion, disconnect or
  connection replacement. The IPC client now checks object identity before sending
  any command; all three lifecycle cases have failing-then-passing tests.
- The new command-array and grep arguments could appear verbatim in audit records,
  including malformed arguments and validation errors. Shell values are now stored
  as hashes/lengths; shell error messages and schema diagnostics are hashed too.
  Encryption, HMAC chaining, append-only history and non-shell logging are unchanged.
- The backend's schema-validation warning could echo a rejected batch's private
  argument. A real backend/engine regression reproduced that leak. The warning now
  records the exception class and a fixed shell rejection message; model repair
  feedback is unchanged. This minimal fix touches `core/orchestrator.py` under the
  owner's instruction to fix all reproduced failures, without an adapter import.

Evidence under `.superpowers/sdd/2026-10-23-codex-terminal-upgrade/`:

- RED: `task8-store-red`, `task8-batch-red`, `task8-retention-red`,
  `task8-run-id-red`, `task8-session-closure-red`, `task8-audit-red`,
  `task8-validation-log-red`.
- `task8-reviewed-focused`: **241 passed, 7 deselected**, 8.07 s (8.940 s wrapper).
  Includes all audit integrity/encryption/rotation tests, architecture rules, the
  real six-command batch plus paging beyond the initial cap, log privacy and the
  earlier structured-pytest workload. Only unrelated workload functions were
  deselected in this focused invocation.
- `task8-mypy-final`: zero issues in 191 source files. `task8-ruff-final`: entire
  repository clean. No Swift production source changed in this task.

Final frozen-source gate `task8-python-full`: **5,599 passed, 8 existing skips,
zero failures/errors**, 476.11 s (477.665 s wrapper), strict resource/unraisable
warnings, 83% coverage. `main.py` remains 1,395 lines. Diff whitespace checks pass.
