# Task 0 baseline — 2026-10-23

Original Task0 status: **baseline collected; not green**. Current Task3 gate: **passed**; see the gate-closure evidence at the end. Every requested baseline command has run.
Task 0 records the failures; it does not approve an exception to the full-green gate after Task 3.
The full Python suite has unresolved environment failures, so no later gate is represented as passed.
The Task 3 checkpoint at the end supersedes the original failure state below; Task 0 evidence
is preserved as measured.

## Checkout and isolation

- Worktree: `/Users/muhammadabdullah/Developer/ai-agent-codex-audit`.
- Branch: `codex/infra-audit`; initial clean HEAD: `f2bab3938d9b5ac80c4da87fe8df13a641483d69`.
- Solo execution. The owner's later permission to merge applies to Task 4's integration merge
  into this branch. No push, application launch, or merge has occurred.
- `.venv` was absent. Installed Python packages were copied read-only from the integration
  worktree, then `env -u VIRTUAL_ENV -u CONDA_PREFIX poetry install` completed offline with
  “No dependencies to install or update”. Swift dependency checkouts were likewise copied
  read-only into `.build/codex`; package resolution and updates were disabled.
- Checks use a temporary HOME/CFFIXED_USER_HOME, worktree-local Poetry/Swift/Playwright caches,
  disabled dotenv/keyring, unset inherited virtualenv/provider variables, and offline pip.
  Existing test fixtures replace production Keychain access. Only local fixture origins are used.
- Build/install and direct OCR probes additionally use `sandbox-exec` restrictions. Test suites
  cannot use an outer sandbox because their real shell-engine tests themselves invoke
  `sandbox-exec` (macOS rejects nesting).
- The first Python run used Python 3.13.9 inherited through PATH. The venv has since been rebuilt
  with `/opt/homebrew/bin/python3.13` (3.13.16), preserving the installed offline dependencies.
  OCR reproduces with both runtimes. The full suite was repeated with this interpreter and the native-home guard;
  its result is the acceptance baseline below.
- One preflight test repair changes `defaultsWriteCannotEscapeThroughCfprefsd` from actual
  preferences writes/deletes to a compiled Mach-service lookup probe. Its unsandboxed control
  establishes that the service exists; the real shell sandbox must deny lookup. It sends no
  preferences request and cannot change the owner's preferences, even on regression.
- A second preflight repair retains `CFFIXED_USER_HOME` in document-parser **test** subprocesses,
  points it at a per-test temporary home, denies access to the owner's home except read access
  to this worktree and ancestor directory metadata, and denies securityd lookup. Production
  `files/` code is unchanged. The regression test first resolved `/Users/muhammadabdullah`
  instead of its temporary home, then passed with the test guard.
- Initial OCR runs did not prove isolation: the production worker drops `CFFIXED_USER_HOME`,
  and Foundation resolves the real home despite `HOME`. The exact native cache accesses of
  those earlier runs were not traced. Their passing results are excluded from isolated
  acceptance evidence. Subsequent parser probes/tests enforce the home boundary with SBPL.

The command wrapper and complete logs are retained locally in
`.superpowers/sdd/2026-10-23-codex-terminal-upgrade/`. All durations below are measured,
not estimates. The wrapper records actual child exit codes in adjacent JSON files.

## Required commands and observed results

Python commands use `env -u VIRTUAL_ENV -u CONDA_PREFIX poetry run`.
Swift commands use `--package-path ui --scratch-path .build/codex`, with local cache/config/security
paths and `--skip-update --disable-automatic-resolution`. The build adds `--disable-sandbox`
for SwiftPM manifest evaluation inside the outer offline sandbox; the shell engine still uses
its production sandbox in all real-engine tests.

| Check | Exit | Observed result | Wall seconds |
| --- | ---: | --- | ---: |
| `pytest --junitxml=<scratch>/baseline-pytest.xml` | 1 | 4,890 passed, 24 failed, 8 skipped; 11 warnings; suite 479.80 s | 482.578 |
| `mypy agent_host` | 1 | Exactly 1 pre-existing error; 187 files checked | 9.338 |
| `ruff check agent_host tests` | 1 | 7 pre-existing errors listed below | 0.873 |
| `swift build` | 0 | Successful build; reported build time 41.94 s | 48.832 |
| `swift test` | 1 | 954 tests, exactly 8 expected AX issues; execution 40.827 s | 159.557 |
| `pytest -m e2e_shell --junitxml=<scratch>/baseline-shell-e2e.xml` | 0 | 45 passed, 4,877 deselected; suite 36.34 s | 62.312 |
| `python scripts/shell_workload_report.py --out docs/superpowers/plans/2026-10-23-codex-evidence/baseline-workload.md` | 0 | Independent 45/45 pass, no skips; suite 26.26 s | 50.142 |
| `swift test --filter defaultsWriteCannotEscapeThroughCfprefsd` | 0 | Repaired isolation test including positive control: 1/1 pass | 47.220 |
| Workload report repeated on Python 3.13.16 | 0 | 45/45 passed, no skips; suite 25.79 s | 27.172 |
| Native-home regression + both reader test files, with the home guard | 1 | 51 passed, 2 OCR failures; suite 46.69 s | 47.759 |
| Full pytest repeated on Python 3.13.16 with native-home guard | 1 | 4,890 passed, 25 failed, 8 skipped; 12 warnings; suite 467.52 s | 469.926 |
| Mypy repeated on Python 3.13.16 | 1 | Same one baseline error | 1.781 |
| Ruff repeated on Python 3.13.16 | 1 | Same seven baseline errors | 0.645 |

The full Swift run's eight issues are only in `AXElementMapTests`, at lines 135, 191, 232, 280,
309, 329, 370 and 411: the headless host has no accessibility window. Opt-in Keychain/live-AX tests
remain disabled. This is automated/headless evidence, not a live application validation.

The expected mypy error is `agent_host/adapters/tools/read_screen/handler.py:49`:
an `object` is incompatible with `dict[str, Any] | None`.

Existing full-tree ruff findings:

- `browse_web/__init__.py:1`: F401 implicit re-export.
- `browse_web/dns.py:213`: E402 late import.
- `browse_web/handler.py:61`: E402 late import; line 66: F401 `drawbridge`.
- `audit_logger.py:28`, `gemini_client.py:25`, `tool_parser.py:15`: E402 late re-export imports.

No Python production file has been changed. The two changed Python test files pass ruff.
`main.py` has 1,395 lines. Architecture tests passed
within the full Python run.

## Python failures and pending environment decisions

Twenty-three failures in the final isolated run are in `test_browse_render.py` and `test_browse_render_containment.py`.
Their common cause is the missing Playwright WebKit executable in the isolated browser cache:
`webkit-2370/pw_run.sh`. No browser download was attempted. No browser copy was found in the
integration, Lane B, integration-trial, workload or shell worktrees. A narrowly scoped request
to copy the installed dependency read-only from the owner's Library cache is pending; the plan's
explicit `~/Library` prohibition remains in force until answered.

Two failures are the PNG OCR cases:

- `tests/unit/test_files_read.py::test_reads_each_document_type[sample.png-READER]`
- `tests/unit/test_files_read_formats.py::test_isolated_worker_still_reads_every_format`

They return empty text after the reader's parser time limit. A diagnostic with a fake HOME,
real-Library access denied, and all network denied imports Foundation/Quartz/Vision successfully
in less than 0.7 s, then reaches the limit in `image_ocr.py:33` (`performRequests_error_`).
Both Python 3.13.9 and 3.13.16 reproduce it. A native sample shows active Espresso/ANE model
compilation, rather than waiting in a Python import. Giving the guarded diagnostic 60 seconds
still timed out; explicit CPU-device selection also failed to complete within 15 seconds.
The ordinary tests briefly passed after switching runtimes, but the worker's dropped native-home
override made that evidence unsuitable. With the isolation repair, both OCR tests fail again
and the other 51 selected checks pass. This is not an application fix or an approved baseline
exception; the isolated full-suite rerun confirms the same two OCR failures.

## Shell performance baseline

The generated [full workload report](baseline-workload.md) contains per-test timings and
recorded behavior, including known queued upstream fixes. Its Python 3.13.16 run measured:

| Measure | Median | p95 / maximum |
| --- | ---: | ---: |
| Cardless round trip, 50 commands | 35.0 ms | p95 37.2 ms |
| Engine duration | 29.0 ms | p95 32.0 ms |
| Round trip minus engine | 5.6 ms | p95 6.3 ms |
| Classifier, 200-command corpus sample | 0.272 ms CPU | p95 0.592 ms CPU |
| 1 MB output to model text, 3 runs | 0.534 s | max 0.536 s |

Backend CPU: 5.26 ms per cardless run; headless Swift harness CPU: 3.8 ms per run.
Forty commands in one prompt completed in 1.14 s with every reply delivered.
Harness teardown found **zero leftover processes**. The
[initial Python 3.13.9 report](baseline-workload-initial.md) is retained separately.

Host: Apple M2 Pro, macOS 27.2 (26B118), Apple Swift 6.4, Apple Git 2.54.0.
The refreshed suite collected 4,923 tests including the new native-home regression.
The 23 browser failures include one containment assertion that passed in the initial run;
with the executable missing it has no valid browser evidence. No failures are waived.

Task 0 interpretation: its actions are to run and record the baseline. Those actions are complete.
The expected green result is unmet. Report-only Tasks 1 and 2 can investigate without changing
production behavior; Task 3's explicit full-green gate must not be crossed until resolved.

## Task 3 validation checkpoint

Historical checkpoint `1e3cbb8`, before the authorized dependency copy. Superseded by the
Task3 gate-closure result below; its measured results are retained.

All 13 original infrastructure findings have separate fix commits and reproduced RED/GREEN
checks in [the infrastructure report](infra-audit.md). The later owner instruction to fix all
failures also covers the original mypy/Ruff failures, actual cold OCR, accepted-socket cleanup,
coverage overhead, native-home isolation and the resource/fixture failures exposed during
verification. No test was newly skipped or xfailed, no pass threshold was weakened, and no
substitute runtime output or silent fallback was introduced. Tasks 0–2 are complete; Task 3's
implementation/verification actions are recorded, but its **full-green gate remains unmet**.
Tasks 4–14 have not started, and no Task 14 handoff exists.

Verified source is now committed through `ef77e09`. The final Python run used the same frozen
source later committed in R10/R11; intervening changes are report/commit bookkeeping. All checks
below used the isolated wrapper from the assigned worktree. Swift live-AX and Keychain opt-ins
were explicitly disabled; this does not change the eight ungated AX baseline issues.

| Check | Exit | Observed result | Wall seconds |
| --- | ---: | --- | ---: |
| Full pytest, resource/unraisable warnings as errors | 1 | 5,097 passed, 23 missing-WebKit failures, 8 existing skips; no warnings/errors; suite 460.32 s | 462.000 |
| `mypy agent_host` | 0 | Zero errors across 187 source files | 2.498 |
| `ruff check .` | 0 | Clean across the repository, including older evidence/report scripts | 0.518 |
| `swift build` | 0 | Build complete in 25.88 s | 28.039 |
| Full `swift test` | 1 | 954 tests, exactly the same 8 AX issues; suite 30.585 s | 35.483 |
| `pytest -m e2e_shell` | 0 | 45 passed, 5,083 deselected; suite 23.97 s | 25.191 |
| Workload report, separate run | 0 | 45 passed, no skips; suite 20.30 s, zero processes left | 21.280 |

The 23 Python failures are 18 in `test_browse_render.py` and 5 in
`test_browse_render_containment.py`. The first direct renderer failure is the missing
`webkit-2370/pw_run.sh` prerequisite; timing and containment assertions cannot establish browser
behavior without that executable. No browser was downloaded or replaced with another engine.
The exact cache path in the owner's Library has not been inspected. A specific exception to
check/copy that dependency read-only, if present, remains unanswered. The initial native-worker
isolation limitations recorded above are historical evidence and are not retroactively cleared
by the later native-home fixes.

The Swift issues are still only `AXElementMapTests.swift` lines 135, 191, 232, 280, 309, 329, 370, 411,
all `AXTestWindow.axWindow() == nil`. They are the plan's explicitly expected headless baseline,
not claimed as passing. Architecture checks pass; `main.py` remains 1,395 lines. No app launch,
external dependency download, push or merge occurred.

### Shell performance comparison

The generated [Task 3 workload report](task3-workload.md) retains all measurements and behavior.
The same report command and unchanged workload budgets produced the following comparison:

| Measure | Task 0 | Task 3 |
| --- | ---: | ---: |
| Cardless round trip p50 / p95 | 35.0 / 37.2 ms | 27.0 / 29.5 ms |
| Engine duration p50 / p95 | 29.0 / 32.0 ms | 22.0 / 24.0 ms |
| Round-trip overhead p50 / p95 | 5.6 / 6.3 ms | 4.6 / 5.2 ms |
| Classifier CPU p50 / p95 | 0.272 / 0.592 ms | 0.241 / 0.577 ms |
| 1 MB output median / maximum | 0.534 / 0.536 s | 0.427 / 0.439 s |
| Backend / harness CPU per command | 5.26 / 3.8 ms | 4.2 / 3.0 ms |
| Forty-command burst | 1.14 s | 0.96 s |
| Processes left after teardown | 0 | 0 |

No measured shell performance regression is present. These are observations from this host,
not a controlled causal claim that every improvement comes from the infrastructure changes.
They do not waive the missing-browser gate.

Raw logs/JSON: `task3-checkpoint-pytest`, `task3-final-mypy`, `task3-all-lint-green`,
`task3-final-swift-build`, `task3-final-swift-test`, `task3-final-e2e-shell`,
`task3-final-workload` in `.superpowers/sdd/2026-10-23-codex-terminal-upgrade/`.
The pytest checks additionally retain JUnit XML; the full run records 82% line coverage.

## Task 3 gate closure after authorized dependency restoration

The owner answered the explicit cache-copy request by authorizing completion with all necessary
permissions. Only `~/Library/Caches/ms-playwright/webkit-2370` was read and copied into the
worktree's isolated Playwright cache; its source was not modified. All symlinks resolve within
the dependency. The copy contains6,983 files /299,531,327 bytes; the launcher SHA256 is
`a85baad3d8c07173ac387a59b41500c382b21ed692afe0964d29aac247ccc63b`.
No download, browser-engine substitution or application-source workaround was needed.

The actual local-origin browser/containment suites pass **47/47** in38.70s (wall57.455s), with
resource/unraisable warnings as errors. The subsequent full suite passes **5,120 tests,8 existing
skips,zero failures/errors/warnings** in473.16s (wall475.274s). Its source is unchanged from the
final Swift/build/type/lint/e2e/performance checks above. Those checks remain valid: mypy zero,
repository Ruff clean, Swift build pass, only the8 expected AX issues,45/45 shell workloads,
no measured performance regression and zero leftover shell processes. Task3's gate is passed.

Logs/JSON/XML: `task3-webkit-restored` and `task3-gate-pytest`; copy manifest: `browser-copy.json`
in the worktree scratch evidence directory. Earlier blocked runs and native-isolation limits
remain historical evidence. The permission applies to this dependency copy; all other global
constraints remain in force.

## Task 4 post-merge baseline

Merged the newer local integration commit `a979b524171ad23273b394d51546eee2849e0ee3`
into this branch as `058b818`; local main `c4dc0b3` was its ancestor. No conflicts,
other-worktree writes, remote access or push. Updated protocol and module headers were
re-read; the upstream/follow-up matrix is in [terminal-review.md](terminal-review.md).
All checks below ran against the same frozen merged source.

| Check | Exit | Observed result | Wall seconds |
| --- | ---: | --- | ---: |
| Full pytest, resource/unraisable warnings as errors | 0 | 5,390 passed, 8 existing skips; 545.62 s; 83% coverage | 547.596 |
| Repository Ruff | 0 | Clean | 1.042 |
| Mypy | 0 | 189 source files, zero errors | 3.077 |
| Swift build | 0 | Build complete, 11.89 s | 15.062 |
| Full Swift test | 1 | 981 tests, only the 8 existing AX issues; 30.962 s | 106.532 |
| Shell e2e | 0 | 46 passed, 5,352 deselected; 38.84 s | 63.284 |
| Separate workload report | 0 | 46 passed, no skips; 25.17 s | 26.854 |

Swift issues remain the same eight `AXElementMapTests` lines listed above. Swift build
warnings remain visible in the logs; the build is not claimed warning-free. Existing
Python skips are unchanged. The separate performance run began after the e2e tests had
finished; the earlier pytest process was still completing exit housekeeping briefly.

The [Task 4 workload report](task4-workload.md) measures cardless p50/p95 **28.9/35.0 ms**
(Task 0:35.0/37.2), overhead4.7/5.9 ms, classifier0.203/0.587 CPU ms, 1MB output
median/max0.394/0.396 s, backend/harness CPU4.4/3.4 ms per command, and40-command burst
0.98 s. All budgets pass and teardown leaves zero processes. No measured regression
against Task0; small differences against Task3 are observations, not causal claims.
The report still records the known sticky-denial and loopback-server gaps, to be made
assertions and repaired by the planned mission tests. Full raw logs/JSON/XML use the
`task4-` prefix in the scratch evidence directory. Task4 is complete.


## Owner-requested local main refresh during Task 9

Incoming commit: `7f15ef0`; branch remains `codex/infra-audit`. Tasks 7 (`bc23ac1`)
and 8 (`01b4cba`) were already committed. Unfinished Task 9 was preserved separately
before this one inbound merge. The redesigned terminal and `CONFLICTS.md` C23/C24 are
unchanged relative to incoming main; `docs/backend-plan/` was imported without edits or
implementation. No other worktree was edited, and nothing was pushed or merged back.

The merge keeps upstream sticky denials, distinct approval timeout/undelivered results,
cancellation/disconnection audit, clean-environment notices, job-control parsing, git
protection and post-run validation, pinned job logs/rotation, status/signal reporting,
and the rolling drawer. Task 6's 32 MiB model capture, 4 MB selection and fail-closed
Git gap filtering remain; overflow now retains the raw head and rolling tail. Within
the raw budget, capture stays contiguous. The drawer's independent UI window rolls;
`truncated_bytes` now counts raw capture omissions, not a stopped drawer stream.

A merge regression test caught a batch running its first command before rejecting a
later command with forbidden bidi text. Another caught trailing CR being normalized
away before validation. All commands now pass the shared text and foreground-job rules
before any batch command executes; normal runs validate before trimming too. RED:
2 failures/1 pass. GREEN: all 21 batch tests. No approval or classifier bypass was added.

The workload harness now fails on a compile/extraction/version error; those errors can
no longer turn a macOS workload gate into skips. Only absent platform tools retain the
unavailable-platform skip. The new regression fails with the old exception; the resource
and output workloads then pass all 14 cases, with no skips. The long-line/counter tests
now assert the intended expanded capture and continuously rolling drawer.

The own-process AX fixture waits for its actual accessibility window, pumping its runloop
for at most 15 seconds. It does not substitute elements or skip assertions. Four Task
5/6 Swift test files and `ShellOutputSelector.swift` were added to the Xcode project.

Verification uses the same isolated environment as earlier tasks. The full Python run
is not wrapped in a second OS sandbox because its real-engine tests install their own
profiles. The Xcode build is wrapped: outbound network, the owner's real Library reads,
home writes outside this worktree and securityd lookup are denied. Its local package
manifest and compiler macro subprocesses cannot install nested sandboxes, so the installed
Xcode/Swift options `-IDEPackageSupportDisableManifestSandbox=YES` and
`OTHER_SWIFT_FLAGS='$(inherited) -disable-sandbox'` disable those inner build-only sandboxes.
The outer sandbox stays active. These are verification command options, not changes to
the app's shell sandbox or shipping compiler configuration. DerivedData and package caches
are inside this worktree; automatic package resolution/updates and code signing are off.

| Check | Result | Wall seconds |
|---|---|---:|
| Full pytest, strict ResourceWarning and unraisable warnings | 5,828 passed, 8 existing skips; 84% coverage; 556.30 s test time | 558.499 |
| Full-tree Ruff | Clean | 0.500 |
| Mypy | Zero issues, 192 source files | 1.361 |
| Swift build | Passed | 39.013 |
| Guarded macOS `xcodebuild build` | Passed, no app launch | 38.986 |
| Full Swift test, explicit `--no-parallel` | 1,668 tests reported passed, zero issues; 248.916 s test time | 266.798 |

The full Swift run has seven existing opt-in test skips and three skipped suite notices:
`disclaimedChildIsNotAXTrusted`, `renderLiveLogStates`, `renderMinimumPanel`,
`renderComposerStates`, `renderPaletteStates`, `renderLiveCatalog`, and `renderDrawerStates`;
the suite notices are T02, T03 and T08 snapshot rendering. The ordinary AX window tests
pass. This remains headless verification, not a launched-app/live desktop validation.
The workload report is [main-sync-workload.md](main-sync-workload.md): all 55 workloads
passed without skips in 75.24 s (77.383 s wrapper). Read-only round trip p50/p95 is
70.1/86.6 ms, engine 56.5/71.0 ms, overhead 12.1/20.6 ms; classifier CPU 0.202/0.547 ms;
1 MB output p50/max 0.897/0.941 s; 40-command burst 2.43 s, with every reply delivered.
The six-command batch took 411.4 ms. All explicit workload performance budgets pass.
These measured timings are slower than the original Task 0 35.0/37.2 ms round trip and
0.534/0.536 s 1 MB output; both the incoming security/rolling-output behavior and machine
load differ (report-start load average 8.4/5.9/8.2), so this is not a controlled attribution
of that difference. Final task verification will record the final same-host numbers.
The pre-Task-9 HTTP-server workload still records the expected network-denied launch;
Task 9's classifier/readiness tests address it next. All integration gates are complete.
The first concurrently loaded Swift run reported 10 issues across output-budget expectations
and timing/process tests. The output expectations and privileged test-helper budget were
corrected; all seven affected Swift tests passed in isolation with `--no-parallel` (7.842 s).
The initial 40k-tree wall-clock test failed during concurrent compilation/rendering; it
passed in the full Python gate above, without changing its safety limit. Initial failures
and unsuccessful Xcode isolation probes remain in `main-sync-*.log` under the evidence scratch
folder. No failed or skipped initial probe is counted as a successful gate.
