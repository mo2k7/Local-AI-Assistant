# Codex brief — bash terminal review + infrastructure audit (2026-10-23)

You are working in `/Users/muhammadabdullah/Developer/ai-agent-codex-audit` on branch `codex/infra-audit`
(a snapshot of the integration branch `integ/main` @10a6d32). Claude is still finishing work on
`integ/main`; you never merge, rebase onto, push, or edit any other worktree or branch.

## Hard rules
- Never launch the app or run live tests against it. Never contact external websites.
- Never touch the macOS login Keychain, the owner's real dotfiles, `~/Library`, or production stores.
  Tests use temp dirs and a fake HOME (see `tests/conftest.py`).
- Read `CLAUDE.md` (and `AGENTS.md`) first. The security invariants there are non-negotiable.
- Python: `env -u VIRTUAL_ENV -u CONDA_PREFIX poetry …` (Python 3.13; create the venv with
  `python3.13 -m venv .venv && env -u VIRTUAL_ENV -u CONDA_PREFIX poetry install` if missing).
  Swift: `swift build --package-path ui --scratch-path .build/codex` and
  `swift test --package-path ui --scratch-path .build/codex` (8 `AXElementMapTests` failures are an
  environment baseline: no accessibility window here).
- Do NOT run the browse rendering tests in any other worktree.
- Every finding needs evidence: a reproduction (command, test, or probe script under
  `/tmp/codex-review/`), observed vs expected, file:line, severity, suggested fix.

## Part A — the agent's bash terminal: REVIEW ONLY (no code changes)
The terminal is under active change by Claude, so you only report. Your findings go into Claude's final
fix wave. Where it lives:
- Backend tool: `agent_host/adapters/tools/shell/` (plugin, classifier, command_parts, redact,
  computer_use, allow store, session client, IPC handlers). Wire contract: `docs/shell-protocol.md`
  (§3.2.1 = model-text redaction pipeline).
- App engine: `ui/AIAgentUI/Services/Shell/` (ShellSession, SandboxProfile, ShellProcess,
  RunCollector, ShellRedactor, BackgroundJobs, ShellIPCHandler) and the drawer UI (ShellState/views).
- Computer-use use of the shell: `ui/AIAgentUI/Services/ComputerUse/Live/`,
  `agent_host/computer_use/`, `docs/computer-use-live-protocol.md`.
- Existing tests: `tests/unit/test_shell_*.py`, `tests/e2e_shell/` or `pytest -m e2e_shell`
  (real backend ↔ real Swift engine harness), `ui/Tests/AIAgentUITests/ShellTests/`.

Focus on what makes the terminal better to USE, not on re-auditing the sandbox (it has had many
security rounds; report security issues if you find them, but do not spend most of your time there):
1. Speed: per-command overhead, first-command latency, classifier cost, redaction cost on big
   outputs, background-job polling (currently 1 s), drawer streaming latency. Measure; propose.
2. Reliability: long-running commands, timeouts, Stop, reconnects, app/backend restarts, many
   commands in a burst, huge outputs, binary output, non-UTF-8, progress bars (`\r`), concurrent
   chats, deleted cwd, venvs/conda/nvm/pyenv/Homebrew toolchains, `make`/`npm`/`pip`/`cargo`/`swift
   build` workflows inside allowed folders.
3. Accuracy/usefulness for the model: is the model text (truncation, head/tail, hints, exit status,
   notices) what a coding agent needs to act correctly? Commands that get an approval card but are
   clearly safe (false positives) and the reverse. Error messages and hints the model sees.
4. Gaps vs a real terminal a developer expects (e.g. interactive programs, pagers, `git` editor
   flows, `sudo` without Touch ID set up, local dev servers, `open`, clipboard, env persistence).
Already known and queued (do not re-report): Rulings 76b–76i (git blame card-less, sticky deny within
a prompt, dev servers binding loopback on approved network runs, disconnect result, timeout signal,
computer-use replies vs the 30/10 s rate limit, separate bucket instead of unlimited exemption), a
stale "running" status for background runs that end without a job, and Ruling 77g (in progress:
`.git/config` grants only for single argv git commands with a key allowlist).

Deliverable A: `docs/superpowers/plans/2026-10-23-codex-shell-review.md` — findings ranked by impact
(speed / reliability / accuracy / UX / security), each with evidence and a concrete proposed change.

## Part B — rest of the infrastructure: audit + fix
Audit for bugs, speed, efficiency and reliability: `agent_host/ipc/` (except the rate limiter in
`server.py` — report only), `agent_host/audit_logger.py`, `agent_host/memory/`,
`agent_host/adapters/modes/` (Direct/Plan/Teacher — Plan Mode's state machine must not be
short-circuited), `agent_host/gemini_client.py`, `agent_host/adapters/tools/manage_notes/`,
`agent_host/adapters/tools/read_screen/`, startup (`agent_host/main.py`, `composition.py`,
`scripts/*.sh`, `start_latest_app.sh`), and Swift `ui/AIAgentUI/State/` (AppState/ChatState/
ConnectionState/UIThemeState — keep them isolated), `IPCClient`, `SocketManager`, chat views.
- You MAY fix a finding on this branch only if: it is in those files, you first add a failing test,
  the fix is minimal, and the full Python suite + `swift test` stay green (baseline: AX only).
- Do NOT edit: anything under Part A's paths, `agent_host/core/orchestrator.py`,
  `agent_host/adapters/tools/files/`, `agent_host/adapters/tools/browse_web/`, `schemas/`,
  `CLAUDE.md`, `docs/*protocol*.md`. Report findings there instead.
- Commit each fix separately with a clear message; never amend.

Deliverable B: `docs/superpowers/plans/2026-10-23-codex-infra-audit.md` — findings (fixed / reported),
evidence, commits, test results (full `poetry run pytest -q --no-cov -p no:cacheprovider`, ruff on
changed files, `poetry run mypy agent_host` — 1 pre-existing `read_screen` error allowed,
`swift build`, `swift test`).

## Part C — plan a complete upgrade of the terminal for very complex tasks (DOCUMENTS ONLY)
Goal: the agent should be able to carry out long, multi-step engineering work in its terminal the way a
strong developer would (e.g. "clone this repo, get its test suite passing, fix the failing tests, run
the dev server and check the endpoint, profile and speed up the slow path, then commit on a branch")
— reliably, quickly, and without weakening any security invariant in `CLAUDE.md`.
Write a design + implementation plan (no code) covering, with your recommendation for each:
1. Task-level workflow: multi-command plans the owner approves once with clear scope (which folders,
   network hosts, programs), progress tracking, checkpoints/resume after a crash or app restart,
   and how this composes with the per-command classifier and cards (never a blanket bypass).
2. Execution model: parallel commands, long-lived sessions, persistent workspaces/scratch dirs,
   background services (dev servers, databases) with health checks and log tailing, resource limits
   (CPU/memory/disk/time), cancellation, and cleanup guarantees.
3. Interactive programs: what PTY support for REPLs/test watchers/`git rebase -i`/editors would need
   (the owner previously chose "reject interactive programs except REPLs" — propose options, don't
   assume a change), and safe non-interactive alternatives.
4. Better model I/O: structured results (exit status, timing, files changed, test summaries parsed
   from pytest/jest/cargo/swift/go output, compiler errors with file:line), smart truncation, diff
   summaries, search/edit helpers that are faster and more accurate than raw `sed`.
5. Toolchains & network: package managers (pip/uv/poetry/npm/pnpm/cargo/brew/swift) with
   per-host network approvals, caches, reproducible environments, venv/nvm/pyenv handling.
6. Reliability & speed targets with measurable budgets, and an evaluation suite of realistic complex
   tasks (extend the existing `e2e_shell` harness) that proves the upgrade works end to end.
7. Security analysis of every proposal against the existing sandbox, approvals, redaction and audit
   rules — call out anything that would need an explicit owner decision.
End with: (a) "Questions for the owner" — every choice that changes behaviour the owner previously
decided or that trades safety for capability, each with options and your recommendation; (b) a task
breakdown (ordered, each independently testable, with files, interfaces and tests) sized for agents to
implement after the current work merges to `main`.
Deliverable C: `docs/superpowers/specs/2026-10-23-shell-complex-tasks-design.md` and
`docs/superpowers/plans/2026-10-23-shell-complex-tasks-plan.md`. Read Part A's code and docs first so
the plan builds on what exists (it is the starting point, not a rewrite target unless you justify it).

When done, commit all reports on `codex/infra-audit` and stop. Do not merge or push.
