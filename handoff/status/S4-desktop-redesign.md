# Session 4 — Desktop redesign: Workspaces → Runs (status)

Branch `feat/runs-redesign`. Spec `docs/superpowers/specs/2026-10-26-desktop-redesign-design.md`, plan
`docs/superpowers/plans/2026-10-26-desktop-redesign.md`, prototype `docs/design/desktop-redesign/index.html`.

## Owner picks and decisions (binding)

Canvas **A** board + run inspector · Run card **B** detailed · Steering **A** composer → steer box · Inbox **A**
list + detail. ⌥Space = quick capture + steer · workspace = name + one granted folder, plus General · access mode
per workspace · typing to a finished run continues its conversation · old chats in General › History ·
⌘1–9 = stable number per live run · no default spend limit · Done keeps every run · 120 Hz (display max) ·
no shortcuts that weaken the picked designs.

## Shipped (all offline-tested; the app was not launched)

- Window: sidebar (Inbox, Mission Control, Workspaces → Run Board / History, New Workspace…, Skills, Settings),
  board + resizable run inspector, steer composer under the board, toolbar (⌘K, access pill, agents working,
  spend + daily limit, Inbox bell, New Run). Shown once the backend answers `run.list`; legacy view otherwise.
- Run board: Queued · Working · Needs You · Done; Detailed cards (step, strip, time · tokens · cost · files,
  approval / question / pinned-rule chips, equal Steer and Stop, delivery chip); Stop asks first.
- Steering: click a card, the inspector header, a timeline row or ⌘1–9; Esc lets go; ⏎ next step, ⌥⏎ queue,
  ⌘. interrupt (buttons too), Pin as Rule, hold mic or fn to talk; finished target → follow-up run
  (`continues`); delivery Sent → Applied at step N / Queued / Interrupted / Dropped.
- Inspector: task-aware panels (Session 3 layouts, Pin / Unpin / Undo), timeline with You nodes, Rewind on
  checkpoints, questions with equal answer buttons, streaming answer; More → Compare With…, Export Report
  (Markdown / PDF); Focus mode ⌘⇧F.
- Approvals answer on their own path everywhere (Inbox detail and the run's inspector): approval-port cards
  on `ApprovalCardHost` (owner auth), `request_permission` notes with equal Deny / Allow (`confirmRunApproval`),
  anything else (a computer-use task) on its own panel.
- Runs started elsewhere (routines, background, another window) appear: `run.list` sync every 5 s, each live
  run subscribed once; the `run.*` probe follows the backend connection (⌥Space works without the window).
- Inbox (list + detail), Mission Control (totals, every agent, Best-of-N
  groups with Compare / Keep / Cancel), Skills library (enable per workspace; unreviewed skills can't be
  enabled), History (+ Earlier Chats → Continue), New Run sheet (skills, per-mode skill set, budget, mode,
  Best of N, background, Deep Think), quick capture panel, ⌘K Agents and Skills groups.
- Performance gate (`AI_AGENT_PERF_GATE=1 swift test --package-path ui --filter BoardPerformanceTests`, run
  alone): 8 runs × 20 tok/s, open run streaming, 120 Hz: main-thread CPU best-of-3 p95 ≈ 3.2 ms, worst ≈ 6.5–7 ms
  (budget 8.33 ms); one run's update re-renders only its card (always on; mutation-verified).

## Verification (offline; the app was not launched)

`swift build --package-path ui` ✓ · `scripts/start_latest_app.sh frontend --assemble-only` ✓ (signed, verified) ·
ruff ✓ · mypy ✓ (276 files) · workspace/runs/mission/QA suites 349/349 ✓ · full `swift test`: the only failures
are 13 pre-existing environment tests (AX window without Accessibility permission, `auth.hello` timeouts, a
15 s probe) that fail identically on pristine `main` (baseline run in a separate worktree).
Final review: self-review (the owner asked for no subagents) — it found and fixed approval routing by kind,
the availability probe tied to the window, and approvals hidden from the inspector.

## Waiting on other sessions (bind when on `main`)

- Session 1: `RichMarkdownView(text:isStreaming:)` replaces `RunAnswerText`; `resumeRun` → Resume on stopped /
  failed cards (+ `PreviewRunsClient` conformance).
- Session 2: `InboxModel` / `inbox.*` and `SkillsLibraryModel` / `skill.*` → adapters to `InboxRowSource` /
  `SkillRowSource` (background runs, run again, import from link / zip, New Skill, review); `run.background`
  for the sheet's Run in Background switch (disabled, with a reason, until then).
- Session 5: `AccessModesModel` → bind `AccessModePill` / `WorkspaceStore` (until then the pill says the mode
  isn't enforced); `LandingUndoRow` / `ConflictCard` in the run timeline.

## Rulings (decisions made for the owner; cost if wrong in the ledger)

Names: `SteerChip.Tone`, `WorkspaceInboxView`, `WorkspaceAccessMode`, `WorkspaceBoardView`, `AgentRunCard`,
`BoardColumn = RunBoardColumn` (avoid clashes with Sessions 1–5). Built on Session 1's `RunStore`/`RunEntry`,
`RunsClient` and `SteeringComposerModel` (no own run client or key map); own steer-target tracking because
finished runs must stay targetable for follow-ups. `BoardIndex` added so token updates never re-render the
board. Card shows "Step N" (no planned total on the wire). No-target ⏎ starts a run; ⌘. on an empty draft
sends Session 1's default interrupt note. Inbox derives rows from runs until Session 2 lands. Default window
1440 × 900. Gate on main-thread CPU, best of 3 (other sessions build on this machine). Streaming answer renders
per paragraph; only the paragraph being written skips selection (SwiftUI drops a selection on every text
change anyway). New Run has no ⌘⏎ (shared rule: Return never presses a button).

## Security

Answers and diffs are model text: links stripped, `openURL` discarded, invisible / bidi characters escaped,
whole answer capped (100 000 chars, 2 000 paragraphs). Skills: only reviewed skills toggle (backend enforces
too, Session 2). Access pill loosening asks for Touch ID; folder grants go through the Settings
`PermissionStore` path with owner auth. No new agent tools; no security invariant changed.
