# Task 1 — terminal review, 2026-10-23

Reviewed state: `fd5e5041a89a73ca23ad2edc5e950c61179bbc68`, before the Task 4 integration merge.
This task changes documentation only. Findings below are reproduced, not static suspicions.
The baseline remains non-green for the environment reasons in [baseline.md](baseline.md).

## Method and limits

Read the complete Python and Swift production shell modules, their resource rules, CLAUDE.md,
and both protocol documents. Reviewed the Python/Swift test inventories and relevant regression
bodies, and the complete real-engine workload harness. This is a focused engineering review,
not a claim that every possible security bypass or every test body was independently audited.

Probes and raw results are in `/tmp/codex-review/terminal/`. `test_review.py` uses the real backend,
classifier, approval protocol, shell plugin, WebSocket IPC and headless Swift shell engine. Only
model turns and owner responses are scripted. Concurrent-chat testing additionally injects two
transport events into the real Swift handler; it does not test concurrent Gemini turns.

Final probe run: **8 passed, 0 skipped, 42.98 s** (44.140 s including the command wrapper).
The passing probes validate recording and lifecycle behavior; they deliberately record the
product failures listed below instead of asserting that those failures have already been fixed.
Final teardown: harness exit 0, **zero leftover processes**, no refused app RPCs.

Reproduction command, from this checkout, through the Task 0 environment wrapper:

```text
SHELL_WORKLOAD_METRICS=/tmp/codex-review/terminal/teardown-final.json
  poetry run python -m pytest /tmp/codex-review/terminal/test_review.py
  --confcutdir=/tmp/codex-review/terminal -p tests.conftest
  -p tests.integration.shell_workload.conftest --no-cov -q
  --junitxml=/tmp/codex-review/terminal/probes-final.xml
```

The actual shell command uses `env -u VIRTUAL_ENV -u CONDA_PREFIX`; the wrapper sets the
fake home, local caches and offline environment described in baseline.md.

**Isolation correction:** the initial ordinary harness SwiftPM invocation resolved real-Library
paths despite fake HOME. Its native reads were not traced, so that run is not accepted as proof
of home isolation. No app was launched. Subsequent probes compile a temporary copy of the real
harness with only two additional terminal sandbox restrictions: deny the owner's entire home
and deny all networking. The headless process also gets CFFIXED_USER_HOME. The production
profile is unchanged. `isolation.py` preserves the exact added rules and compilation command.
All fixture data is temporary. Network approval card behavior is observed, but this stricter
probe never grants a terminal process network access. This is not external-network validation.

## Measurements

| Measurement | Samples | Median | p95 / maximum |
| --- | ---: | ---: | ---: |
| Cardless `pwd` model round trip | 100 | 25.05 ms | p95 26.07 ms |
| Engine duration | 100 | 20 ms | p95 21 ms |
| Round trip minus engine | 100 | 5.06 ms | p95 5.65 ms |
| First command in a new chat | 5 | 27.38 ms | p95 29.44 ms |
| Classifier, entire checked-in corpus | 897 | 0.327 ms thread CPU | p95 0.822 ms; max 300.43 ms |
| Python redaction, mixed 1 MiB | 3 | 375.06 ms thread CPU | max 377.12 ms |
| Python redaction, mixed 10 MiB | 3 | 3,433.14 ms thread CPU | max 3,452.54 ms |

The classifier maximum reaches its deliberate bounded filesystem-walk budget; it is not a
median classification cost. Redaction timing is the pure Python pipeline without coverage,
not the end-to-end 1 MiB workload metric in Task 0. Different commands/coverage settings mean
these results must not be represented as an optimization over Task 0.

A background job's final timestamp-to-`running=false` observation took **1,005.79 ms** in the
final sample (1,066.46 ms in the preceding sample). This includes process exit and polling;
it is not an exact kernel-exit timestamp. Owner Stop-to-done took **2.35 ms** for a run stopped
immediately after dispatch; teardown proves cleanup, not that every long-lived child dies in 2 ms.
Thirty commands in one prompt completed in **0.767 s**, all replies ordered, zero cards.
Two independent one-second engine sessions completed together in about **1.05 s** and kept
separate working directories. Backend restart, reconnect and two fresh `pwd` responses completed
in **0.212 s**; the existing chat honestly restarted at fake HOME.

## Workflow observations

| Workflow | Observed result |
| --- | --- |
| `python3 -m venv .venv` | Exit 0; real venv created inside allowed project |
| Local `pip install --no-index -e .`, dependency-free package | Exit 0; no network; pip disables its unwritable home cache with a warning |
| Editable package with an unavailable fixture dependency | Exit 1; clear `No matching distribution` error; no shell-specific network/cache hint |
| `make` | Local fixture target succeeds |
| `npm test` | Real Node test runner succeeds, one test; npm offline/audit/update switches prevent external work |
| Tiny `swift build` | Fails; see T4 below |
| Git init, branch, add, commit, checkout, non-interactive rebase | All succeed through normal cards; init uses the exact protected-argv path; fixtures only |
| ANSI/carriage-return progress | Model receives `build 100%` followed by `done`, no terminal controls |
| Non-UTF-8 bytes | Replacement characters followed by intact `ok`; no crash |
| Deleted cwd | Falls back to fake HOME with an explicit notice |
| Concurrent chats | Real handler/engine keeps cwd/output separate; commands overlap |
| 30 commands in one prompt | 30 successful replies, in order |
| Stop mid-run | `stopped=true`; no process survives teardown |
| Backend restart mid-run | In-flight work terminates; reconnect works; next command reports fresh cwd |

The dependency-free pip result is intentional: a fully local install need not fail merely because
network is off. A separate missing-dependency fixture exercises the failure case. The 100 latency
samples use two 50-command prompts to respect the existing tool-chain-depth guard. The required
30-command scenario has its own probe.

## Reproduced findings, ranked by practical impact

### T1 — High model-accuracy impact: all buried errors disappear

- Reproduction: `test_07_buried_errors`, `buried_errors.json`: a 50,000-line, 2,699,936-byte log
  containing `src/a.c:17`, `src/b.c:29`, `src/c.c:41` errors at lines 10,001/20,001/30,001,
  returned through a real `cat build.log` run.
- Expected: the model can identify all three compiler errors and retrieve omitted details.
- Observed: **zero of three errors** in model text. The engine reports 1,651,385 bytes omitted
  from done output. Changing only the final 30,000-character display cap cannot recover this data.
- Locations: `ui/AIAgentUI/Services/Shell/RunCollector.swift:162`, `:184`;
  `agent_host/adapters/tools/shell/session_client.py:65`;
  `agent_host/adapters/tools/shell/plugin.py:570`.
- Proposed change: preserve diagnostic content with bounded capture before irreversible truncation;
  retain the one-pass redacted done-output boundary, then select errors/context and offer bounded
  redacted output retrieval. Never use drawer chunks as model text or join disconnected raw spans.
- Covered by **Tasks 6 and 8**, validated by Task 12. Their implementation must include the Swift
  capture boundary, not just the Python selector.

### T2 — Medium reliability impact: prompt detection stops after the output cap

- Reproduction: `test_03_prompt_after_cap`, `prompt_after_cap.json`: Python writes a newline,
  `Password: `, flushes and waits on stdin. Compare zero preceding bytes with 1,100,000 `x` bytes.
- Expected: both runs promptly refuse an unsupported interactive prompt.
- Observed: the small run reports `Interactive prompt detected` around 0.4 s; the large run
  reports only its two-second timeout, with no prompt refusal. At the normal timeout this can
  waste 120 seconds; an approved longer timeout can waste more.
- Location: `ui/AIAgentUI/Services/Shell/RunCollector.swift:162` and `:171`: cap branches return
  before `schedulePromptCheck()` at line 177, despite updating the bounded last-line buffer.
- Proposed change: keep prompt detection independent of output retention/forwarding, including
  the chunk that first crosses the cap, and retain generation checks and Stop precedence.
- **New task needed → Task 5.** Regression: prompt before/at/after cap and ordinary noisy output.
  This concerns the interactive-program refusal boundary; it grants no extra privilege.

### T3 — Medium resource impact: completed output remains alive until its original timeout

- Reproduction: `retention.py` compiles the real engine with a temporary weak-reference observer
  in RunCollector's initializer; all other execution logic is unchanged. Eight completed 64 KiB
  output runs use a five-second timeout, then the session is terminated.
- Expected: collectors can be released when their completed results are released.
- Observed: `finished_runs=8 retained_after_termination=8`; only after the original deadlines:
  `retained_after_timeout_deadlines=0`. `retention/result.log` records the result; exit 0.
- Location: `ui/AIAgentUI/Services/Shell/ShellSession.swift:1052`: the delayed timeout closure
  captures `collector` strongly. The collector retains raw output, redacted model output and
  forwarding state even though its completion has been cleared.
- Proposed change: make the deadline callback weak or explicitly cancellable, while preserving
  a strong owner for active runs and the cancellation path. Add a weak-lifetime regression and
  real long-timeout/Stop tests. No claim of permanent leakage or exfiltration is made.
- **New task needed → Task 5.** Important before increasing retained output in Tasks 6/8.

### T4 — Medium workflow/UX impact: ordinary Swift builds have no supported failure guidance

- Reproduction: `test_02_workflows`, `workflows.json`, a dependency-free package with one
  `print` statement. Default `swift build --package-path tiny-swift` exits 1. Explicit local
  cache/config/security/scratch paths plus `--disable-sandbox` also exit 1; the native build
  system variant fails too. All runs still use the terminal's outer production sandbox.
- Expected: a supported local build succeeds, or the result identifies the sandbox/toolchain
  limitation and a safe supported invocation.
- Observed: default invocation cannot create xcrun's shared temp cache, reports inaccessible
  SwiftPM home caches, then `sandbox_apply: Operation not permitted` for its nested sandbox.
  Local-path variants progress further but fail writing/reading build manifest/output-map files.
  No terminal hint explains the limitation. Root cause of the latter build-system failure is
  **not yet isolated**; it is not asserted to be solely a cache problem.
- Locations: `ui/AIAgentUI/Services/Shell/ShellSession.swift:965` (fixed child environment),
  `ui/AIAgentUI/Services/Shell/SandboxProfile.swift:139` (write/service policy),
  `ShellSession.swift:953` (existing hints are TCC-specific).
- Proposed change: reproduce against the merged engine/toolchain; test exact temp/cache mappings
  and a documented nested-sandbox-compatible invocation, preserving the shell sandbox. If this
  host/toolchain cannot support the build safely, return a precise limitation rather than broaden
  unrelated paths or services. Keep the default engine sandbox enabled.
- Cache portion: **Task 10**. Remaining safe build compatibility/guidance: **new task needed →
  Task 5**, unless upstream already resolves it. No proposed permission expansion is approved here.

### T5 — Medium service observability gap: ended jobs have no result status

- Reproduction: `test_04_job_lag_and_stop`, `job_and_stop.json`: start a finite background
  Python job, wait for its exit, then poll `jobs` through the model tool.
- Expected: an ended job exposes exit code/signal and usable log/readiness information.
- Observed: the job correctly becomes `running=false`, but `exit_code` remains null and the
  result only gives its raw log path. This is **not** the excluded stale-running finding.
- Locations: `agent_host/adapters/tools/shell/session_client.py:136`;
  `ui/AIAgentUI/Services/Shell/BackgroundJobs.swift:15`;
  `ui/AIAgentUI/Services/Shell/ShellIPCHandler.swift:450`.
- Proposed change: preserve exit metadata and expose bounded, redacted logs/readiness through
  the existing model-text boundary. Covered by **Task 9**.

### T6 — Low UX/performance gap: local pip disables the default cache

- Reproduction: both editable-install probes, with network explicitly off.
- Expected: package operations use a writable, bounded-purpose cache, without misleading warnings.
- Observed: pip warns that fake `~/Library/Caches/pip` is unwritable and disables caching. The
  dependency-free package still installs; the unavailable dependency fails clearly. There is no
  additional engine hint about requesting an approved network run or using a local wheel.
- Locations: `ShellSession.swift:965`; `SandboxProfile.swift:48`.
- Proposed change: exact-purpose tool caches, immutable against carried exports, and targeted
  guidance for unavailable dependencies. Covered by **Tasks 10 and 11**. A missing package alone
  does not prove that a network request was blocked.

## Investigated but not reported as defects

A StateReportPipe descriptor-reuse hypothesis did **not** reproduce on this host. The old writer
received EPIPE after cancellation; the replacement pipe retained all 25 bytes. See `pipe_race.swift`
and the scratch `task1-pipe.log`. No race finding or fix is justified by that probe.

Initial probe failures from chain-depth assumptions, initial cwd assumptions, differing monotonic
clock bases between Python versions, and reset fixture auth/master-key values were corrected in
the probes. They are not product findings. No queued Ruling 76b–76i, stale-running-status or 77g
finding is duplicated here. Every T1–T6 item must be rechecked after Task 4 before changing code.

## Fix tracking

| Finding | Planned task | Status / commit |
| --- | --- | --- |
| T1 | 6, 8, 12 | Reproduced; pending merge and implementation |
| T2 | 5 | Reproduced; pending merge and regression/fix |
| T3 | 5 | Reproduced; pending merge and regression/fix |
| T4 | 5, 10 | Native paths/toolchain fixed and precise guidance added in Task5; default beta Swift Build limitation remains explicit. Persistent caches remain Task10. |
| T5 | 9 | Reproduced; pending merge and implementation |
| T6 | 10, 11 | Reproduced; pending merge and implementation |

## Task 4 upstream recheck

Merged immutable local integration head `a979b524171ad23273b394d51546eee2849e0ee3`
into this branch as `058b818`. It descends from local main `c4dc0b3d` and is newer.
The merge applied without conflicts; the only automatic same-file merge combined the upstream
browser navigation-rate-limit change with the earlier import repair. All infrastructure fixes
and the execution plan remain present. `CLAUDE.md`, `AGENTS.md`, the full shell protocol and the
Python/Swift shell module headers were reread after the merge.

| Finding / planned feature | Merged state and next action |
| --- | --- |
| T1 / Task6 diagnostic preservation | Still required: RunCollector retains the first output-cap bytes; backend keeps only200,000-character ends and applies head/tail display capping. The rolling drawer change `05d5f42` does not change this model-text path. |
| T2 / Task5 prompt detection | Still required: RunCollector.append returns at/after the cap before schedulePromptCheck. Reproduce with a permanent regression, then repair. |
| T3 / Task5 collector retention | Still required: ShellSession.perform's delayed callback strongly captures the collector. Reproduce lifetime/Stop behavior, then repair. |
| T4 / Tasks5,10 Swift toolchain | No SwiftPM compatibility or cache environment was added upstream. Reproduce on the merged engine; retain the outer sandbox and truthful failure guidance. |
| T5 / Task9 ended jobs | Still required: BackgroundJobs drops dead jobs without exit metadata; no readiness or log paging API exists. |
| T6 / Task10 tool caches | Still required: no purpose-built package cache root or package-manager cache environment exists. |
| Task7 structured summaries | Still required: no result_parsers module or structured shell result. |
| Task8 output retrieval/batches | Still required: execute/schema expose only run/jobs/stop; no output store, paging or batch API. |
| Task11 host-scoped proxy | Still required: no EgressProxy, host inference or scoped-network feature flag/profile variant. |

Relevant queued work already merged: separate run-reply/owner-control rate-limit buckets are
**fixed upstream (`001efca`)** and protected git config execution/grants are
**fixed upstream (`fd9d197`, `29ed8a7`, `4e9b61a`, `ae039d5`, `4a02b2c`)**. Keep these implementations
and their cross-language fixtures; do not duplicate them. The drawer now rolls its bounded
output window (`05d5f42`). Other queued76-series behavior is not assumed complete merely because
it was listed in the old plan: the current workload still records denial retry behavior and
cards git blame; complex missions will assert the required behavior directly. No new claim that
those excluded Task1 findings were independently discovered is made.

## Task 5 repairs

### T2: prompt refusal beyond the capture cap (security boundary)

Permanent collector regressions cover prompts before, across and after the cap,
completed/noisy lines invalidating a pending prompt, and Stop winning. The original
engine failed three cap-boundary cases. The real-engine workload additionally prints
1.1 MB then waits at `Password:`; the original code timed out at3.223s with no refusal.
The fix schedules the bounded last-line check before either cap-related early return.
Generation checks, weak timer ownership and Stop precedence are unchanged.

An initial Swift real-engine timing assertion also included concurrency/return-delivery
cost from hundreds of other Swift tests (the refusal itself was correct). An attempted
first-output measurement still included result delivery. The strict two-second timing
assertion was moved, not removed or loosened, into the sequential backend-to-real-engine
pytest workload; the collector checks remain in Swift. Both failed measurements and the
new workload's RED run remain in `task5-t2-*` raw evidence. Final gate results follow.

T2 final verification: the real 1.1MB prompt workload passes the unchanged2s budget
(`task5-t2-e2e-green`,1 passed,26.57s including harness compilation). Full Swift runs
984 tests in33.880s, with exactly the8 expected AX issues (wall73.963s). Full strict
Python passes5,391 tests,8 existing skips,zero failures/errors/warnings in487.60s
(wall489.420s);83% coverage. Changed-file Ruff and `git diff --check` pass. T2 is fixed;
its commit id will be recorded in the next finding's evidence commit.

T2 fix commit: `ee88451` (interactive refusal boundary; no new privilege).

### T3: release completed collectors before their deadline

`ShellCollectorLifetimeTests` observes the real engine through the forwarding closure's
weak owner: a command emits20KB and finishes with a60s timeout, then the session ends.
After only500ms for completed continuation frames to release, the owner must be gone.
No production test seam, source-text assertion, or wait until the original deadline.
RED: the owner remained alive (`task5-t3-red`,39.482s including build). The minimal fix
makes the delayed deadline callback capture the collector weakly; the process, active
session and continuation box still own active runs. GREEN:25 focused tests pass, including
real timeout, Stop, sandbox and process-cleanup controls (12.565s,wall21.679s).

T3 final gate: full Swift985 tests in30.550s (wall34.005s), only the8 expected AX issues;
strict full Python5,391 passed,8 existing skips,zero failures/errors/warnings in514.52s
(wall516.365s),83% coverage. `git diff --check` passes. No Python implementation changed.
Logs/JSON/XML: `task5-t3-*`. The commit id will be recorded with the next finding.


T3 fix commit: `7189671` (completed collector ownership).

### T4: native paths, selected toolchain and explicit compatibility guidance

Root causes reproduced after the merge:

- Setting only `HOME` did not bind Foundation's native home. The fixed environment
  now supplies `CFFIXED_USER_HOME` and avoids the preferences daemon.
- Foundation's native temporary directory ignored `TMPDIR`. A standalone Foundation
  fixture could read/write ordinary files but failed an atomic write and item-replacement
  directory creation. `DIRHELPER_USER_DIR_SUFFIX` directs it into the existing private
  session temp directory. The native root is resolved with `confstr` and canonical paths;
  unsupported temp roots fail closed. No sandbox allow was added.
- Full Xcode puts Swift/Clang under `Toolchains/XcodeDefault.xctoolchain/usr/bin`, not
  `Developer/usr/bin`. The base PATH now includes that non-writable toolchain first;
  the fixed `SDKROOT` supplies its matching installed macOS SDK. Without the SDK,
  direct Swift compilation reproduced `unable to load standard library`; retaining
  xcrun's shim reproduced a denied shared-temp cache write. Both are avoided by the
  explicit compiler path and SDK mapping, not a shared-temp grant.

The current beta's **default Swift Build engine remains incompatible** with the strict
terminal sandbox. A temporary diagnostic interposer in the isolated fixture logged only
its own compiler spawn paths and four path variables: manifest processes inherit the
session mapping; build frontend and linker processes receive none of those variables.
The exact failing linker argv succeeds when called directly with the session environment.
`-save-temps`, `SWIFT_EXEC`, `XCODE_XCCONFIG_FILE`, and xcrun's no-cache option did not
repair the external engine; none was added as a workaround. Raw evidence is
`/tmp/codex-review/terminal/task5-toolchain/{link-probe,spawn-probe}.json` and the
`task5-t4-*` command logs. No interposer is in production code.

Task1's accepted T4 remedy explicitly permits precise limitation guidance when a safe
build is unsupported. The result now explains the nested SwiftPM sandbox failure and
this distinct linker-environment failure, retaining the real failed exit code. There is
no automatic retry, engine fallback, or permission expansion. A separately, explicitly
configured `--build-system native` package is the positive end-to-end test; it must build,
run real Foundation atomic writes, and prove native home/temp match the fake home/private
temp. Direct `swiftc` must also compile and run it. Native mode is deprecated by this
SwiftPM version, so its success does not establish default-engine or future-version
compatibility. This toolchain limitation will be carried to the final handoff and owner
options, not described as a successful default build.

RED evidence: native home exports (2 failures); native temp mapping/family filter (3
issues); missing nested-sandbox hint; missing Xcode toolchain PATH (1 failure); missing
SDK/linker hint (3 issues); real package builds failing on cache/atomic/linker paths.
Two test-oracle corrections are explicit: `getconf` returns the unsuffixed root (the
native suffix is applied by Foundation), and native home paths must be compared after
canonicalization (`/tmp` and `/private/tmp` are aliases). The real Foundation executable
checks the resulting paths and atomic write; environment strings alone are insufficient.
Swift Testing optional-chain expectations were replaced by `#require` before positive
hint assertions so a nil hint cannot short-circuit the assertion.

Final T4 gate: full strict Python **5,394 passed,8 existing skips**, zero failures,
errors or warnings,564.78s (wall566.633s),83% coverage. Full Swift **993 tests**,30.915s
(wall70.386s), with only the8 expected headless AX issues. Repository-wide Ruff passes
(wall0.533s); mypy passes189 source files (wall1.594s). The supported real native-package
and direct-compiler workload passes in9.36s (wall10.264s), with additional owner-home and
network denies in its focused proof; it also passes in the full suite. The environment
whitelist remains exact, with the three intentionally added fixed variables enumerated.
No new skip, xfail, relaxed timing bound, automatic engine switch or sandbox allowance.
Evidence: `task5-t4-supported-build-green2`, `task5-t4-swift-final`,
`task5-t4-pytest-full`, `task5-t4-ruff-final`, `task5-t4-mypy-final`. The fix commit id
will be recorded with Task6. Default Swift Build remains the explicit external-toolchain
limitation described above; its failing probes are retained, not presented as passing.
