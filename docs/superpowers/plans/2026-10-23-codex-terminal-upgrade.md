# Agent Terminal Upgrade + Infrastructure Hardening — Implementation Plan (Codex)

> **For agentic workers:** work through the tasks in order. Steps use checkbox (`- [ ]`) syntax — tick
> them in this file as you go and commit the ticks with each task. Every task is TDD: failing test
> first, then code, then the verification command. Do not skip a verification step or a gate.

**Goal:** Make the agent's bash terminal (the `shell` tool) fast, reliable and genuinely capable of
long, multi-step engineering work, and fix real bugs in the surrounding infrastructure — proven by an
end-to-end evaluation suite of realistic complex tasks.

**Architecture:** The terminal is a Python backend tool (`agent_host/adapters/tools/shell/`) that
classifies each command, asks the owner for approval when needed, and sends `shell.run` over
JSON-RPC/WebSocket to the Swift app. The app runs every command as a fresh `bash -c` under
`sandbox-exec` (`ui/AIAgentUI/Services/Shell/`) and returns redacted output (`shell.done.output`).
The upgrade adds capabilities on top of this design (structured results, output retrieval, batches,
background-service tooling, caches, scoped network) without weakening it.

**Tech Stack:** Python 3.13 + Poetry (backend), Swift 6 / SwiftPM (app), macOS `sandbox-exec`,
pytest (+ the real-engine `e2e_shell` harness in `tests/integration/shell_workload/`), Swift Testing.

**Spec:** this plan + `CLAUDE.md` (security invariants) + `docs/shell-protocol.md` (wire contract,
§3.2.1 model-text pipeline) + `docs/computer-use-live-protocol.md`. Owner decisions that bind this
work are copied into Global Constraints below.

## Global Constraints

- Work only in `/Users/muhammadabdullah/Developer/ai-agent-codex-audit`, branch `codex/infra-audit`.
  Never push, never merge into any other branch, never edit another worktree.
- Never launch the app or test against a running app. Never contact external websites (tests use local
  origins and fixtures only). Never touch the login Keychain, the owner's real dotfiles or `~/Library`
  (tests use temp dirs and a fake HOME; see `tests/conftest.py` and the workload `conftest.py`).
- Do not run browse_web rendering tests outside this worktree.
- Python: `env -u VIRTUAL_ENV -u CONDA_PREFIX poetry run …`. If `.venv` is missing:
  `python3.13 -m venv .venv && env -u VIRTUAL_ENV -u CONDA_PREFIX poetry install`.
- Swift: `swift build --package-path ui --scratch-path .build/codex`,
  `swift test --package-path ui --scratch-path .build/codex`. Baseline: the only expected failures are
  8 `AXElementMapTests` issues (no accessibility window in this environment).
- Baselines to keep: full pytest green; `poetry run mypy agent_host` clean (the original
  `read_screen/handler.py:49` baseline error was fixed in Task 3 under the owner fix-all instruction); ruff clean on every file you change; `main.py` < 1500 lines;
  `tests/unit/test_architecture_rules.py` green (contracts → core → adapters ring rule).
- Security invariants in `CLAUDE.md` are non-negotiable. In particular for the terminal: every command
  runs under `sandbox-exec`; writes only inside allowed roots unless the owner approved a specific path
  with Touch ID; network off unless approved; `.git` internals never writable by a shell command line
  (only exact `git_argv` runs, Rulings 77f/77g); model text only from `shell.done.output` through the
  §3.2.1 pipeline; audit stores command hash/length + exit status, never output or typed text.
- Owner decisions (do not change without an owner answer — see Task 15): approval cards for risky
  commands only (read-only runs card-less); shell persists per chat (cwd + filtered exports);
  allowed folders + read access to home minus sensitive paths; sudo only with Touch ID (`pam_tid`);
  network needs approval; live terminal drawer; interactive programs rejected **except REPLs**;
  timeout default 120 s, up to 30 min (more than 120 s needs approval); one shell engine for computer use
  too, with Touch ID for every computer-use shell command; always-allow is exact-command only and
  revocable; background jobs tracked; owner Stop always wins.
- Commit after every task (never amend), message ending with a `Co-Authored-By:` line naming you.

**Owner follow-ups recorded during execution:** work alone; fix all observed failures without
fallbacks; the Task 4 integration merge into this branch is authorized. After the explicit
browser-cache request, the owner authorized checking/copying
`~/Library/Caches/ms-playwright/webkit-2370` read-only into this worktree's isolated browser cache.
That dependency copy is complete. The owner subsequently authorized safe work without
restrictions and specifically confirmed the missing-toolchain download request. Isolated
downloads of the Task7 test toolchains are authorized; recorded checksums and isolated homes
are required for this work. Test scenarios continue to use local origins and fixtures. No
application launch, production Keychain use, owner-file modification, push or merge-back is
needed to complete this plan.
The later owner reminder reinstates the Global Constraints in full for the remaining
work and authorizes one additional inbound merge of local `main` at `7f15ef0`, followed
by the full baseline and a macOS Xcode build. The redesigned terminal must preserve
`handoff/status/CONFLICTS.md` C23/C24. `docs/backend-plan/` belongs to the separate backend
session; do not implement it or its P0 app-private-data read fix. Task 14 must include
file-by-file compatibility notes for this branch's shell, SandboxProfile and ShellSession
changes. New Swift files must also appear in `ui/AIAgent.xcodeproj`.

## Review Focus

1. A model running 20+ commands in one prompt (builds, tests, greps) — every result arrives, in order,
   with no false timeouts or stalls (Task 5, Task 12).
2. Huge or noisy outputs (10 MB build logs, progress bars, ANSI colour) — the model still gets the
   errors it needs, not just head/tail (Task 6, Task 12).
3. A dev server started in the background — the model can tell when it is ready, read its logs and stop
   it; nothing is left running after the chat ends (Task 9, Task 12).
4. Package installs (pip/uv/npm/cargo) inside an allowed project — work with an approved network run
   and do not fail on cache writes (Task 10, Task 11, Task 12).
5. App/backend reconnects mid-run — the model gets an honest outcome, never a hang (Task 3, Task 12).

---

## Phase 0 — Baseline

### Task 0: Environment and baseline evidence

**Files:** Create: `docs/superpowers/plans/2026-10-23-codex-evidence/baseline.md`

- [x] **Step 1:** Install/verify the venv (Global Constraints). Run the full pytest, mypy, ruff on
  `agent_host tests`, `swift build`, full `swift test`, and `pytest -m e2e_shell`.
  Expected: pytest green; mypy 1 error; Swift failures = AX baseline only; e2e_shell green.
- [x] **Step 2:** Record exact counts, durations and the e2e_shell performance numbers
  (`env -u VIRTUAL_ENV -u CONDA_PREFIX poetry run python scripts/shell_workload_report.py`) in
  `baseline.md`. These are the numbers every later task must not regress.
- [x] **Step 3:** Commit.

## Phase 1 — Review and audit (evidence first)

### Task 1: Terminal review (report only — no code changes in this task)

**Files:** Create: `docs/superpowers/plans/2026-10-23-codex-evidence/terminal-review.md`;
probes under `/tmp/codex-review/terminal/`.

Read `agent_host/adapters/tools/shell/*`, `ui/AIAgentUI/Services/Shell/*`, `docs/shell-protocol.md`,
the tests in `tests/unit/test_shell_*.py`, `tests/integration/shell_workload/`,
`ui/Tests/AIAgentUITests/ShellTests/`, and `CLAUDE.md`.

- [x] **Step 1:** Measure (with scripts you keep under `/tmp/codex-review/terminal/`): per-command
  overhead (card-less round trip p50/p95 over 100 runs via the workload harness), first-command latency
  of a new chat, classifier cost on the corpus, redaction cost for 1/10 MB, background-job status lag.
- [x] **Step 2:** Exercise realistic workflows through the harness: `python3 -m venv` + `pip install -e .`
  of a local fixture package (network off → expect a clear refusal/hint), `make`, `npm test` on a local
  fixture (no network), `swift build` of a tiny package, `git` flows (branch/commit/rebase
  non-interactive), progress-bar output, non-UTF-8 output, deleted cwd, concurrent chats, 30 commands in
  one prompt, Stop mid-run, backend restart mid-run.
- [x] **Step 3:** Write findings ranked by impact (speed / reliability / model accuracy / UX / security),
  each with: reproduction, observed vs expected, file:line, proposed change, and which later task in
  this plan covers it (or "new task needed"). Known and already queued by Claude — do not re-report:
  Rulings 76b–76i (git blame card-less, sticky deny per prompt, dev-server loopback bind on approved
  network runs, disconnect result, timeout signal, computer-use replies vs the 30/10 s limit, separate
  rate-limit bucket), stale "running" status for background runs that end without a job, Ruling 77g.
- [x] **Step 4:** Commit.

### Task 2: Infrastructure audit (report)

**Files:** Create: `docs/superpowers/plans/2026-10-23-codex-evidence/infra-audit.md`;
probes under `/tmp/codex-review/infra/`.

Scope: `agent_host/ipc/`, `agent_host/audit_logger.py`, `agent_host/memory/`,
`agent_host/adapters/modes/` (Direct/Plan/Teacher; Plan Mode's clarification → discovery → plan →
approval → apply state machine must not be short-circuited), `agent_host/gemini_client.py`,
`agent_host/adapters/tools/manage_notes/`, `agent_host/adapters/tools/read_screen/`, startup
(`agent_host/main.py`, `agent_host/composition.py`, `scripts/*.sh`, `start_latest_app.sh`), Swift
`ui/AIAgentUI/State/` (keep `AppState`/`ChatState`/`ConnectionState`/`UIThemeState` isolated),
`IPCClient`, `SocketManager`, chat views.

- [x] **Step 1:** For each area look for: crashes/hangs on error paths, unbounded memory/queues,
  blocking I/O on the event loop, reconnect/restart bugs, races, resource leaks (tasks, files,
  processes), slow startup, N+1 work, missing timeouts, swallowed exceptions, audit-chain integrity.
- [x] **Step 2:** Reproduce each finding (failing test or probe). No finding without a reproduction.
- [x] **Step 3:** Write the report (severity, reproduction, file:line, fix proposal, "fix in Task 3"
  or "report only" — report only for files listed as off-limits in Task 3). Commit.

## Phase 2 — Infrastructure fixes

### Task 3: Fix the reproducible infrastructure findings

**Files:** only within Task 2's scope, EXCEPT these (report only, do not edit):
`agent_host/core/orchestrator.py`, `agent_host/ipc/server.py` rate limiter section,
`agent_host/adapters/tools/files/`, `agent_host/adapters/tools/browse_web/`, `schemas/`, `CLAUDE.md`,
`docs/*protocol*.md`, anything under `agent_host/computer_use/` or `ui/AIAgentUI/Services/ComputerUse/`.

For each finding marked "fix in Task 3", in severity order:
- [x] **Step 1:** Write the failing test that reproduces it (unit or integration).
- [x] **Step 2:** Run it; confirm it fails for the reported reason.
- [x] **Step 3:** Minimal fix.
- [x] **Step 4:** Run that test, then the full pytest (and `swift test` if Swift changed).
- [x] **Step 5:** Commit one finding per commit; update `infra-audit.md` with the commit id.

**Gate after Task 3:** full baseline (Task 0 Step 1) green, numbers not regressed.

**Task3 gate passed:** all reproduced infrastructure and later baseline repairs are committed
with RED/GREEN evidence in [infra-audit.md](2026-10-23-codex-evidence/infra-audit.md). The authorized
read-only WebKit cache copy restored the missing dependency:47 real browser checks and the full
5,120-test Python suite pass (8 existing skips). Mypy and repository-wide Ruff are clean; Swift
build and45 real shell workloads pass, with only the8 expected headless AX issues in Swift tests.
Shell performance does not regress. Task4 can now start; no push or merge into another branch
is authorized by this gate.

## Phase 3 — Sync with the finished terminal

### Task 4: Merge the latest integration state

Claude is finishing the terminal on `integ/main` (worktree `/Users/muhammadabdullah/Developer/ai-agent-integ`)
and will merge it to `main`.

- [x] **Step 1:** `git -C /Users/muhammadabdullah/Developer/ai-agent-integ log --oneline -1` and
  `git log --oneline -1 main`. Merge whichever is newer into your branch:
  `git merge --no-ff <that ref>`. Resolve conflicts keeping both sides' intent (their terminal changes
  win on terminal files; your Task 3 fixes win on yours).
- [x] **Step 2:** Re-run the full baseline; update `baseline.md` with post-merge numbers. Commit.
- [x] **Step 3:** Re-read `docs/shell-protocol.md` and the shell module headers — Tasks 5–13 build on
  this merged state, not on what you read in Task 1. Claude's final fix wave (Rulings 76b–76i, the stale
  background-job status, 77g) may already be in the merged code: re-check every Task 1 finding and every
  bullet in Tasks 5–11 against it, mark already-fixed items "fixed upstream (commit …)" in
  `terminal-review.md`, and skip them.

## Phase 4 — Terminal upgrade

Each task below must also extend the e2e harness (`tests/integration/shell_workload/`) where it says so,
keep every existing test green, and update `docs/shell-protocol.md` (and its fixtures/doc tests) and the
`shell` schema description when the wire or the tool contract changes.

### Task 5: Fix the terminal findings from Task 1 that no later task covers

- [x] For each Task 1 finding marked "new task needed" that is not an owner decision: failing test →
  minimal fix → full suite → commit (one per finding). Security-relevant fixes are listed explicitly in
  `terminal-review.md` with their commit ids.

- [x] T2: prompt checks before/at/after the capture cap; RED/GREEN and full suites.
- [x] T3: release completed collectors before their original deadline; RED/GREEN and full suites.
- [x] T4: safe Swift toolchain compatibility and precise failure guidance. Native paths and
  explicit native-engine/direct-compiler builds are verified. The current beta default Swift
  Build engine drops compiler path variables and remains unsupported under the strict sandbox;
  its failed exit status and targeted guidance are preserved, with no automatic fallback.
  See `terminal-review.md` for the reproduced limitation and full-suite evidence.

### Task 6: Error-preserving truncation for model text

**Files:** Modify `agent_host/adapters/tools/shell/output.py`; Test `tests/unit/test_shell_output_select.py`

**Interfaces:**
- Produces: `select_for_model(text: str, cap: int) -> SelectedOutput` where
  `@dataclass(frozen=True) class SelectedOutput: text: str; omitted_ranges: tuple[tuple[int, int], ...]`
  (line-number ranges omitted, 1-based inclusive).

Rule: always keep the first 40 and last 120 lines; then add every line matching an error signature
(`error`, `Error:`, `FAILED`, `Traceback`, `panic:`, `fatal:`, `warning:` only if budget remains,
`^\S+:\d+(:\d+)?:` file:line prefixes) plus 2 lines of context, in original order, until `cap`; mark gaps
as `… [lines A–B omitted] …`. Applied after the §3.2.1 redaction, before the 30,000-char cap.

- [x] **Step 1:** Failing tests: a 50,000-line build log with 3 compiler errors in the middle → all 3
  errors (with their file:line) present, output ≤ cap, omitted ranges correct; a short output passes
  through unchanged; an output with 10,000 error lines stays ≤ cap and keeps head/tail.
- [x] **Step 2–4:** Run (fail) → implement → run full shell tests (pass).
- [x] **Step 5:** e2e: add a workload printing a large log with buried errors; assert the model text
  contains them. Commit.

Evidence: `2026-10-23-codex-evidence/terminal-upgrades.md`. Full shell Python
2,004 passed; full Swift 1,004 passed; lint/type checks clean. Verification repairs
are committed as `0496b41` and documented in `task6-gate-repairs.md`.

### Task 7: Structured summaries for test runners and compilers

**Files:** Create `agent_host/adapters/tools/shell/result_parsers.py`; Modify `plugin.py` (`_result`);
Test `tests/unit/test_shell_result_parsers.py`, fixtures under `tests/fixtures/shell/tool_outputs/`

**Interfaces:**
- Produces: `parse_tool_output(command: str, text: str, exit_code: int | None) -> dict | None`, returning
  `{"kind": str, "passed": int | None, "failed": int | None, "errors": [{"file": str, "line": int,
  "column": int | None, "message": str}] (max 50), "summary": str}` or `None` when nothing recognised.
- The shell result gains an optional `"structured"` key with that dict (schema description updated).

Recognise from real captured outputs (save each as a fixture): pytest (incl. `-q`, xdist), unittest,
jest/vitest, `go test`, `cargo test` + `cargo build` errors, `swift build`/`swift test`, `tsc`, `eslint`
(stylish + unix), `mypy`, `ruff`, `gcc`/`clang`, `make` failure lines. Detection by command name first,
then by output signature. Parsing runs on the already-redacted model text only.

- [x] **Step 1:** Fixtures + failing tests asserting exact counts/errors for each tool (≥ 2 fixtures per
  tool: pass and fail).
- [x] **Step 2–4:** Run (fail) → implement → pass; parser cost ≤ 5 ms per 1 MB (assert with CPU time).
- [x] **Step 5:** e2e: run a local failing pytest project through the harness; assert `structured`.
  Commit.

Evidence: `2026-10-23-codex-evidence/terminal-upgrades.md`. Forty-five real tool
captures; 121 parser tests; full shell suite 2,129 passed; maximum median parser
cost 1.574 ms/MB; repository lint and backend types clean.

### Task 8: Retrieve more output and batch read-only commands

**Files:** Modify `schemas/shell.json`, `plugin.py`, `docs/shell-protocol.md`; Create
`agent_host/adapters/tools/shell/output_store.py`; Tests `tests/unit/test_shell_output_store.py`,
`tests/unit/test_shell_batch.py`

**Interfaces:**
- `OutputStore(max_runs: int = 20, max_bytes_per_run: int = 4_000_000)` per chat session:
  `put(run_id: str, text: str) -> None`, `get(run_id: str, *, offset_line: int, max_lines: int,
  grep: str | None) -> tuple[str, int]` (text, total_lines). Stores only the redacted `done.output`.
- New actions: `{"action": "output", "run_id", "offset_line"?, "max_lines"? (≤ 2000), "grep"? }`
  (read-only, card-less, never re-runs anything) and
  `{"action": "run_many", "commands": [str, …] (1–8)}`: every command must classify as read-only and
  confident or the whole batch is refused before anything runs (message names the first risky one);
  runs sequentially in the session, returns a list of per-command results.
- Every result includes its `run_id`.

- [x] **Step 1:** Failing tests: `output` returns lines beyond the 30,000-char cap; `grep` filters; an
  unknown/evicted run_id → clear error; store bounded (21st run evicts the oldest); `run_many` with one
  risky command runs nothing; a valid batch returns ordered results and one audit record per command.
- [x] **Step 2–4:** Run (fail) → implement → pass. `grep` is a literal substring or a regex compiled with a
  2,000-char limit and a timeout guard (no catastrophic backtracking: use `re` with a pre-check or
  literal mode by default).
- [x] **Step 5:** e2e: a batch of 6 read-only commands in one tool call, then `output` paging. Commit.

### Task 9: Background services — readiness, logs, exit status

**Files:** Modify `schemas/shell.json`, `plugin.py`, `ipc_handlers.py`, `docs/shell-protocol.md`; Swift
`ui/AIAgentUI/Services/Shell/BackgroundJobs.swift`, `ShellIPCHandler.swift` (only if the job's exit
status/log path isn't already reported); Tests `tests/unit/test_shell_jobs_upgrade.py`,
`ui/Tests/AIAgentUITests/ShellTests/` new file.

**Interfaces:**
- `run` with `background: true` accepts `ready_pattern` (regex ≤ 200 chars) and `ready_timeout_s`
  (1–120): the call returns when the pattern appears in the job's redacted log, when the job exits
  (→ result says it exited, with exit status and the log tail), or at the timeout (→ "not ready yet").
- New action `{"action": "logs", "job_id", "tail_lines"? (≤ 500), "since_offset"?}` → redacted log text +
  next offset; implemented as a read-only run of `tail`/byte-range read of the job's log file through the
  normal model-text pipeline (no new privilege).
- `jobs` entries include `exit_code`/`signal` once the job has ended, and ended jobs drop out after the
  next `jobs` call (fixes the stale-"running" status).

- [x] **Step 1:** Failing tests: a job printing "Listening on 127.0.0.1" after 1 s → ready in ~1 s; a job
  that exits 3 → reported with exit 3 and log tail; `logs` paging; ended job status; chat end kills jobs.
- [x] **Step 2–4:** Run (fail) → implement → pass (Python + Swift).
- [x] **Step 5:** e2e: background server workload with readiness + logs + stop; assert no processes left.
  Commit.

### Task 10: Persistent tool caches inside the sandbox

**Files:** Swift `SandboxProfile.swift`, `ShellSession.swift` (base env); Python
`agent_host/adapters/tools/shell/program_paths.py` or wherever the base env/PATH is assembled;
Tests in both languages.

**Interfaces:**
- One cache root: `~/Library/Caches/com.aiagent.shell/` (created by the app with 0700). Base env sets
  `PIP_CACHE_DIR`, `UV_CACHE_DIR`, `POETRY_CACHE_DIR`, `npm_config_cache`, `YARN_CACHE_FOLDER`,
  `PNPM_STORE_DIR`, `CARGO_HOME` (→ `<root>/cargo`), `GOMODCACHE`, `GOCACHE`, `HOMEBREW_CACHE`,
  `XDG_CACHE_HOME`, `SWIFTPM_CACHE`? (verify the real variable) to subdirectories of the root.
- The profile allows file writes under exactly that root (after the `~/Library` deny; it is not a
  protected path) and nothing else under `~/Library`.

- [x] **Step 1:** Failing tests: profile allows a write to `<root>/pip/x` and still denies
  `~/Library/Preferences/x`, `~/Library/LaunchAgents/x`; base env contains the cache variables; carried
  exports cannot override them (the carried-env family filter already drops `*_HOME`/`*_CACHE*`? — verify
  and add a test).
- [x] **Step 2–4:** Run (fail) → implement → pass. Real `sandbox-exec` test for the allow/deny pair.
- [x] **Step 5:** e2e: two pip installs of a local wheel (no network, `--no-index --find-links`) — the
  second hits the cache (assert faster or cache dir populated). Commit.

Task 10 evidence: `codex-evidence/tool-caches.md`. The fixed cache and its leaves are
validated by descriptor before every run; planted executables remain carded. The actual
SwiftPM variable is `SWIFTPM_MODULECACHE_OVERRIDE` (plus `CLANG_MODULE_CACHE_PATH`), not
`SWIFTPM_CACHE`. A companion local source distribution proves pip's built-wheel cache
hit across two fresh environments; local `--find-links` wheels alone do not populate it.
2431 shell/architecture/audit/workload tests and 12 focused native tests pass; mypy/Ruff
are clean. The full native run's eight AX baseline issues coincided with a confirmed
locked screen; two stale cache expectations found there were corrected and rerun green.

### Task 11: Network approvals scoped to hosts (egress proxy)

Only start this task if Tasks 5–10 are green. It is the largest task; keep it behind a feature flag
`AI_AGENT_SHELL_HOST_SCOPED_NETWORK` (default **off**) until the owner enables it.

**Files:** Create `agent_host/adapters/tools/shell/egress_proxy.py` (reuse the patterns, DNS resolver
and private-IP blocking of `agent_host/adapters/tools/browse_web/ssrf_proxy.py` — import, don't copy);
Modify `classifier.py` (host inference), `plugin.py`, `docs/shell-protocol.md`; Swift `SandboxProfile`
(network rule variant), `ShellIPCHandler`/`ShellWire` (`env_overrides` allowlist gains exactly the proxy
variables); Tests both languages.

**Interfaces:**
- `EgressProxy.start(allowed_hosts: frozenset[str], *, run_id: str) -> ProxyHandle` (127.0.0.1, random
  port, unguessable credential, CONNECT + plain HTTP, refuses non-allowed hosts and private/link-local
  IPs, never challenges with 407 — refuse with 403, per commit 3361367's lesson); `ProxyHandle.url`,
  `.env() -> dict[str, str]` (`HTTPS_PROXY`, `HTTP_PROXY`, `ALL_PROXY`, `https_proxy`, `http_proxy`,
  `npm_config_proxy`, `npm_config_https_proxy`, `PIP_PROXY`), `.close()`.
- Host inference: a table mapping package-manager commands to registry hosts (pip/uv → pypi.org,
  files.pythonhosted.org; npm/pnpm/yarn → registry.npmjs.org; cargo → crates.io, static.crates.io,
  index.crates.io; go → proxy.golang.org, sum.golang.org; brew → formulae.brew.sh, ghcr.io;
  `git clone https://host/...` → host; `curl/wget URL` → URL host). Unknown → falls back to today's
  whole-network approval card (unchanged behaviour).
- Profile variant: network outbound allowed only to `localhost:<proxy port>`.
- The approval card lists the hosts. Approval semantics otherwise unchanged (owner decision).

- [x] **Step 1:** Failing tests: proxy refuses a non-allowed host and a private IP; allows an allowed
  host (local test origin with injected DNS, as browse tests do); sandbox run with the variant profile
  cannot reach anything but the proxy port (real `sandbox-exec`); `pip download` against a local
  fake index through the proxy works; a tool ignoring proxy env gets EPERM and a clear hint.
- [x] **Step 2–4:** Run (fail) → implement → pass.
- [x] **Step 5:** Flag off by default; document enabling it in `docs/shell-protocol.md`. Commit.

**Task11 complete:** default-off host scope, bound native proxy capability, shared token
redaction, lifecycle revocation and local pip/verified-HTTPS proof are implemented.
Unknown hosts fail closed under the owner no-fallback instruction. Native shell gate
reports 388 tests passed (one existing opt-in skip); the combined Python/workload gate
had 2489 passes and one fixture digest mismatch, then all 35 equivalence/performance
tests passed after a one-field update with the old 3000 fuzz cases proven unchanged.
Evidence: `codex-evidence/scoped-network.md`.

## Phase 5 — Prove it on complex tasks

### Task 12: Complex-task evaluation suite

**Files:** Create `tests/integration/shell_workload/test_complex_missions.py`, fixtures under
`tests/integration/shell_workload/missions/`; Modify `scripts/shell_workload_report.py`; Create
`docs/superpowers/plans/2026-10-23-codex-evidence/complex-missions.md`.

Each mission is a scripted multi-step session through the real backend ↔ real Swift engine harness
(scripted model + scripted owner), asserting correctness at every step and recording timing:

1. **Fix failing tests:** local Python project with 2 failing tests → `run` pytest → `structured` names
   both failures → scripted edits via the `files` tool (propose/apply with scripted approval) → pytest
   green → `git commit` on a new branch (card + approval) → `git log` shows it.
2. **Build log triage:** a C project whose `make` prints 20 MB with 2 errors in the middle → model text
   contains both errors (Task 6) → `output` paging finds context (Task 8).
3. **Service check:** start a local HTTP server in the background with `ready_pattern` → `logs` →
   (network-approved run) fetch `http://127.0.0.1:<port>/health` → stop → no processes left.
4. **Exploration speed:** `run_many` of 8 read-only commands in a 5,000-file repo; total ≤ 1 s overhead.
5. **Toolchain:** `python3 -m venv`, install a local wheel offline twice (cache hit), run its CLI.
6. **Burst:** 40 commands in one prompt with mixed card-less/carded commands; every result arrives; no
   false timeout; owner denies one (sticky) and approves one always-allow (exact re-run card-less).
7. **Resilience:** backend restart and app disconnect mid-run → honest outcome, then the session
   continues in the right cwd.

- [x] **Step 1:** Write missions 1–7 (each a test function); run; they fail where features are missing.
- [x] **Step 2:** Make them green (fix bugs found — failing unit test first — in the owning module).
- [x] **Step 3:** Run the whole suite 3× in a row green; record p50/p95 per mission in
  `complex-missions.md` via the report script. Commit.

Task 12 evidence: `codex-evidence/complex-missions.md` records three consecutive
whole-workload runs, **74 passed / zero failed / zero skipped each**, with zero
leftover processes and no refused app RPCs. The seven missions first reported six
failures and one pass. Focused Python and Swift regressions reproduced long
head/tail lines starving compiler-error context; both selectors now reserve a
bounded diagnostic budget. All 19 Python selector checks, both driver/report
checks, and all seven native selector tests pass; mypy and Ruff are clean.
Driver repairs deliver files-tool proposal responses, respect the existing
stop-after-apply policy, and restart the real backend with the fixture's stable
token/key. No production approval, classifier or read-only rule was loosened.
Mission timings exclude fixture setup and include chat cleanup. Raw failure/green
logs and all three runs' JSON metrics are retained in the task's ignored scratch
folder (`task12-*`); the generated report retains the portable evidence.

## Phase 6 — Owner decisions

### Task 13: Questions for the owner + designs for gated features (documents only)

**Files:** Create `docs/superpowers/specs/2026-10-23-terminal-gated-features.md`

Write, for each item: the problem, 2–3 options, the security analysis against `CLAUDE.md`, your
recommendation, and the exact tasks (files, interfaces, tests) to implement it once approved:
1. REPLs (owner already allows them): approval policy per REPL start vs per send, sandboxing, output
   framing without in-band markers that grant anything, idle timeout, how the model sends code.
2. Task-level approval: approving a multi-command plan once (scope: folders, hosts, programs, time
   limit), how it composes with per-command classification (never a blanket bypass), revocation, audit.
3. Interactive programs beyond REPLs (PTY for `git rebase -i`, editors, test watchers) — the owner chose
   to reject them; give options only.
4. Credentials: `git push` over SSH/HTTPS (today `~/.ssh` is unreadable in the sandbox), `gh`/`npm`
   tokens — options that never expose secrets to the model.
5. Turning on Task 11's host-scoped network by default.
6. Anything else from Tasks 1–12 that needs an owner choice.
End with a single "Questions for the owner" list (one line each, options + recommendation). Commit.

- [x] **Document and review:** `docs/superpowers/specs/2026-10-23-terminal-gated-features.md`
  covers all five named features plus cache policy, beta Swift compatibility and larger-log
  retention. Each has options, security analysis, a recommendation and exact implementation/test
  work; the final list has eight one-line owner questions. This task changes no runtime default.
  Missing-document check failed first; the completed document's eight sections and consolidated
  question list passed the recorded check (`task13-document-green`). Reviewed against the live
  schema, security rules and Task 5/10/11/12 evidence; no implementation of backend-plan work.

## Phase 7 — Finish

### Task 14: Final verification and handoff

- [x] **Step 1:** Full verification: pytest (full), `pytest -m e2e_shell` 3× green, mypy (zero errors after the Task 3 repair), ruff on changed files, `swift build`, full `swift test` (AX baseline only), protocol doc tests.
- [x] **Step 2:** Self-review the whole branch diff against this plan and `CLAUDE.md`; fix anything off.
- [x] **Step 3:** Write `docs/superpowers/plans/2026-10-23-codex-evidence/handoff.md`: what changed
  (per task, with commit ids), before/after numbers vs `baseline.md`, every bug found (security-relevant
  ones marked), what was skipped and why, and the owner questions from Task 13.
- [x] **Step 4:** Commit. Do not merge or push. Stop.

Final gate: 5,966 Python tests passed with 8 existing skips; three consecutive 74-test
shell workload runs passed with zero leftover processes; mypy and whole-tree Ruff clean;
Swift build and all 1,686 reported Swift tests passed (zero AX issues, 10 opt-in skips);
guarded macOS Xcode build succeeded. Task 14 self-review fixes and complete per-file
backend rebase notes are in [the handoff](2026-10-23-codex-evidence/handoff.md).
