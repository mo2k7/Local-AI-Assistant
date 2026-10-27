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

Landed on `main` 74b5bc15 (2026-10-27 07:31, merge lock held 07:31–07:43), verified in the main checkout:
full Python suite 8314 passed, 8 skipped, 0 failed (10:57) · `swift build` ✓ · `swift test` 2246 tests: the only
failures were load flakes (the machine's load average was 135–155; `ShellFinalWave`, `ShellIPCHandler`,
`BackendFeatureSet`, `LiveActionExecutorRound2` re-run at load 6: 117/117 pass) and the 8 `AXElementMap` tests,
which need the Accessibility permission this process doesn't have and fail identically on pristine `main`
15e0c0a5 in the same process · 120 Hz gate on `main` at low load: p95 3.77 ms, max 6.69 ms (budget 8.33 ms)
· ruff ✓ · mypy ✓ (309 files) · `frontend --assemble-only` ✓ (signed, verified). Under load 135–155 the gate
read p95 ≈ 8 ms; an interleaved A/B (with / without the last bind's line) showed the load, not the code.
Final review: self-review (the owner asked for no subagents) plus the automated security review, whose two
findings were fixed with regression tests.

## Bound peer engines (all on `main` before this landing)

- Session 1: Resume on stopped / failed cards and in the inspector (`RunStore.resume`); rewind through
  `RunStore.rewind` (an ended run that starts again is followed again); answers through `RichMarkdownView`
  behind `RunAnswerText.prepared` (capped, escaped), fail-closed links.
- Session 2: Inbox from `inbox.list` / `inbox.act` (`InboxFeed`; Run Again starts it in the background; a
  dismissal sticks until that run finishes again); Skills from `SkillsLibraryModel` with per-workspace
  overrides, review, import from a zip or a GitHub link, New Skill (an in-memory SKILL.md zip through the same
  import preview), export, remove; Run in Background (New Run) and Move to Background (inspector) via
  `run.background`, a Background chip on cards; Window › Inbox / Skills open the sidebar destinations.
- Session 3: `delegate` / `collect` steps in the chat timeline show each child agent live (state, step, cost)
  with Open in Run Board (`TimelineDelegation`, `DelegatedAgentRow`).
- Session 5: the access pill reads and sets `AccessModesModel` (backend-enforced per run; Touch ID to loosen);
  `access.changed` keeps it current; the run inspector shows its landings (`LandingUndoRow` / `ConflictCard`,
  matched by the prompt request id).

## Rulings (decisions made for the owner; cost if wrong in the ledger)

Binds: `inbox.list` is the Inbox's authority once it answers · Inbox cards never offer Always Allow ·
New Skill via import preview (no create API) · no Run in Background for Best of N > 1 · General always follows
the backend's access mode (the chat runs in General) · unknown projects register their folder and mode on
connect, never Full · Window › Inbox / Skills open the sidebar (2 lines in Session 2's `BackgroundWindows`).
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

Security review fixes during the binds (each with a regression test that failed first): run answers stay
fail-closed after the `RichMarkdownView` swap (`linksKeepTheirWordsAndNothingOpens`), and the line cap
bounds what the parser draws (`aWallOfLinesIsCappedInWhatTheParserMakes`: 10,000 views before). Approval
cards share one model per approval (`workspaceViewsNeverHostAPrivateApprovalModel`). Delegated run ids from
tool arguments are validated (`runIDsFromArgumentsMustBeRunIDs`, mutation-checked).

Answers and diffs are model text: links stripped, `openURL` discarded, invisible / bidi characters escaped,
whole answer capped (100 000 chars, 2 000 paragraphs). Skills: only reviewed skills toggle (backend enforces
too, Session 2). Access pill loosening asks for Touch ID (Session 5's `AccessModesModel`, the backend verifies);
folder grants go through the Settings `PermissionStore` path with owner auth. No new agent tools; no security invariant changed.

## Projects and normal chats (2026-10-27)

**Owner brief, via the integrator:** Claude.ai-style Projects and Recents, project instructions,
private memory per project, and past-chat search that never crosses projects. The plan and its
status are in `docs/superpowers/plans/2026-10-27-projects.md`; the wire is in
`docs/projects-protocol.md`.

**Backend:**
- memory is scoped per project (a signed `sessions.project_id`, a scope filter before ranking, a
  signed-row recheck);
- `session.create project_id` and `session.set_project` (owner-only);
- a project store with versioned instructions, and `project.*` (owner-only);
- a PROJECT INSTRUCTIONS block in every project prompt;
- `search_past_chats` (T0, schema-validated through `tools/executor.py`);
- runs and delegated agents take their project;
- migration from older stores (tested on a realistic pre-Projects store).

**App:**
- sidebar Projects / Recents, project pages (instructions editor with versions, folder and access,
  chats, Run Board);
- chats open in the window;
- move, rename and delete (Undo), and project trash (Undo);
- workspaces migrate to projects;
- a project chat's prompts run in its project;
- the "Used: …" step in the timeline.

**Security reviews:** six findings, each fixed with a regression test that failed first.
1. Live-owner request lookup.
2. Delegated agents' scope.
3. Titles policy-checked.
4. Owner-only project binding.
5. Schema validation of the search tool through the executor.
6. Instructions can't change enforcement.

**Ruling:** memory belongs to the chat that taught it, so a move moves it (Session 7 re-scopes its
L3 / L4 layers via `set_session_move_listener`).

**Ruling:** one folder per project for now, because Session 5's access store binds one folder per
workspace. More folders per project is a follow-up with Session 5.
\n