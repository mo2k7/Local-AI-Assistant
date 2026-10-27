# Power Features: Session Briefs (Sessions 1–4)

These are the briefs the session prompts point to. The prompts are generated with the owner's picks at `docs/design/power-features/index.html`; serve it with `python3 -m http.server 8778 --bind 127.0.0.1 --directory docs/design/power-features`.

**The picks in the prompt are binding.** Where a brief says "per pick", build only the option the owner chose (plus its extras). Skip anything marked SKIPPED.

**Dropped by the owner (2026-10-26): Study mode.** Studying happens in the standard chat, which Session 1's Markdown + LaTeX rendering covers. Don't build flashcards, FSRS, quizzes, a tutor mode or a study workspace.

**One agent per session.** Each session:
1. turns its brief + picks into a task plan with `superpowers:writing-plans`;
2. executes it test-first;
3. merges to `main` with the full suites green.

Shared rules are in each prompt and in `docs/superpowers/plans/2026-10-26-agent-environment-remaining.md` §3. Follow those operating rules too: worktrees, Codex merges, verification commands, never launching the app without asking.

**Relationship to the VM plan:** these features run on today's engines and get faster and safer as the VM plan lands. A run uses VM lanes when `AgentVMRunner` is available and the host engine otherwise. **No session may weaken a `CLAUDE.md` security invariant.**

---

## Session 1: Multi-agent core, live steering, rich chat

### 1A. Agent runs as first-class objects (feature: Agent Teams)

**Why:** today a chat = one prompt loop (`agent_host/core/orchestrator.py`), with one shell session per chat. Heavy users need many agents working at once on separate tasks, each isolated and observable.

**Contracts** (`agent_host/contracts/types/runs.py`, Ring 0, frozen dataclasses):
- `RunId` (str).
- `RunSpec(task: str, workspace_id: str, mode: ExecutionMode, skills: tuple[str, ...], budget: RunBudget, parent: RunId | None)`.
- `RunBudget(max_tokens: int | None, max_seconds: int | None, max_cost_usd: float | None)`.
- `RunState(StrEnum)`: `queued`, `working`, `needs_you`, `paused`, `done`, `failed`, `stopped`.
- `RunSnapshot(id, spec, state, step: str, started_ms, tokens, cost_usd, files_touched: int, approvals_waiting: int)`.
- `RunEvent(id, seq, kind, payload)` for timeline items.

**Core** (`agent_host/core/runs/run_manager.py`):
- `RunManager` with:
  - `start(spec) -> RunId`
  - `stop(id)`
  - `list() -> list[RunSnapshot]`
  - `subscribe(id) -> AsyncIterator[RunEvent]`
- Concurrency limit from the existing `ConcurrencyGovernor`.
- Each run gets its own orchestrator loop instance (reuse `PromptOrchestrator.process_prompt` behind a per-run context: its own session id, conversation history, shell session, task journal entry and receipt).
- Per-run budgets are enforced at each model call. Over budget → `needs_you` with "Budget reached: Continue / Stop".

**IPC:**
- `run.start`, `run.stop`, `run.list`.
- `run.subscribe` (stream; uses the run-reply rate bucket).
- Events `run.state` and `run.event`.
- Document in a new `docs/runs-protocol.md` with fixtures under `tests/fixtures/runs/`, plus a doc-sync test like the shell one.

**Isolation:** two runs in the same workspace never share a shell session. Writes serialize through `ToolScheduler` path claims; with the VM, each run gets its own lane and clone workspace.

**Per pick:**
- **Run board / Side-by-side panes:** the APIs above are enough. Session 4 builds the views. Add a minimal board in the current UI behind a menu item so it's testable now.
- **Lead + workers:** goes to Session 3 (orchestration).
- **Extras:**
  - *Best-of-N:* Session 3.
  - *Shared blackboard:* `workspace_notes` (a markdown file per workspace that runs append to via a `blackboard` tool with a schema in `schemas/`, plus a routing entry in `system_prompt.py`).
  - *Budget caps:* above.

**Tests:**
- `test_runs_start_list_stop`
- `test_two_runs_progress_concurrently` (fake LLM, both reach `done`, interleaved events)
- `test_run_budget_moves_to_needs_you`
- `test_runs_never_share_shell_session`
- `test_runs_protocol_doc_lists_exactly_the_fields`
- Swift: `RunListModelTests` (ordering, state chips)

### 1B. Live steering (feature: Live steering)

**Protocol** (per run, IPC):
- `run.steer{id, text, how: "next_step"|"queue"|"interrupt"}`
- `run.pin{id, rule}` / `run.unpin`
- `run.plan.update{id, steps}` (only if the pick is "Edit the live plan")
- `run.rewind{id, checkpoint}` (extra)

**Semantics:**
- **`next_step`:** the text is injected as a user turn **at the next tool-call boundary** (before the next model call). It's never mid-stream: finish the current tool, then add `{"role":"user","text":"[Owner steering] …"}`. This is the industry pattern (Kiro, pydantic-deepagents, Trigger.dev).
- **`interrupt` (⌘.):** cancel the current tool through the existing Stop path (shell Ctrl-C, computer-use stop), then inject.
- **`queue`:** hold until the turn ends.
- **Pinned rules:** go into a per-run "standing constraints" block added to every model call.
- **Checkpoints:** reuse the task journal plus file undo. A checkpoint = journal sequence + conversation length. Rewind = undo the files after it + truncate the conversation + resume.
- **Audit:** every steer is audited (text hashed, never stored, per the audit rules).
- **Existing pieces to build on:** computer use already has steering priority; the timeline shows corrections as blue "You" nodes. Unify them so all tools use `run.steer`.

**Targeting and delivery (the UX contract Session 4 builds on):**
- Every steer is aimed at one run. How the owner picks it is a pick ("How you pick the agent to steer"):
  - *Click the agent* (recommended): click its card, pane, timeline row or on-screen cursor; ⌘1–9 picks by number; Esc lets go.
  - *@mention in one composer*: `@` opens a picker of running agents.
  - *A steer box on every agent*: a one-line field on each card and pane.
- The composer always names its target ("Steer “Compare M4 laptop prices”"), and the target shows a blue ring.
- `run.steer` returns `{steer_id}`. The backend then emits `run.steer.status{steer_id, status, step}`, where `status` is one of `sent`, `applied` (at step N), `queued`, `interrupted` or `dropped` (the run ended first; the UI offers a follow-up run). The agent's card shows this status, so the owner sees the note land.
- Every action has a visible button as well as its shortcut.
- *Steer all* (extra): `run.steer_all{text, how}` sends one note to every working run, each with its own status.

**Tests:**
- `test_steer_injected_at_next_tool_boundary_not_mid_stream`
- `test_interrupt_cancels_current_tool_then_injects`
- `test_queue_waits_for_turn_end`
- `test_pinned_rule_present_in_every_following_model_call`
- `test_rewind_restores_files_and_truncates_history`
- `test_steer_status_sent_then_applied_at_boundary`
- `test_steer_after_run_end_reports_dropped`
- Swift: `SteeringComposerModelTests` (Return = steer, ⌥Return = queue, ⌘. = interrupt) and `SteerTargetModelTests` (click or ⌘1–9 selects the target, Esc clears it, the target survives list reordering)

### 1C. Rich chat: Markdown + LaTeX (feature: Rich chat)

**Per pick:**
- **"Native renderer, live math" (recommended).** First time-box a library choice (≤ 1 h): evaluate `SwiftStreamingMarkdown` (Microsoft; streaming; inline/block LaTeX; macOS 14), `MarkdownView` (streaming, native LaTeX) and `MarkdownEngine` + `SwiftMath`. Criteria:
  1. macOS 14 support;
  2. smooth streaming of 20+ tokens/s with no reflow flicker;
  3. incomplete `$…`/`$$…` during streaming must not flash broken output (render a placeholder until it closes);
  4. selectable text;
  5. license compatible with the project (`docs/licensing_policy.md`).

  Add it with SwiftPM in `ui/Package.swift`. Wrap it in one `RichMarkdownView` used by the chat bubble (`ResponseBubble.swift`), notes (`NoteMarkdownRenderer.swift`) and the document chat.
- **"Native text, math as images":** native Markdown plus SwiftMath rendering each formula to an image.
- **"Web renderer (KaTeX)":** stop and confirm with the owner first. It breaks the "no web views" rule in `CLAUDE.md` Redesign ground rule 1.
- **Extras:**
  - *Code blocks+:* syntax highlight, Copy, and "Run" sends to a VM lane via the shell tool.
  - *Diagrams:* Mermaid to a native layout; time-box, else skip with a note.
  - *Copy as…:* Markdown, LaTeX or plain.

**Theme:** fonts and colors only from `Theme`; math uses the body font size.

**Tests:**
- `RichMarkdownViewTests`: `rendersTablesListsCode`, `inlineAndDisplayMath`, `unclosedMathDuringStreamingShowsPlaceholder`, `selectableText`.
- A streaming performance test: 2,000 tokens at 20/s, main-thread time under budget (signposts).

**Session 1 acceptance:**
- Two concurrent runs complete in a test.
- Steering semantics are proven by the tests above.
- Chat renders a calculus answer with `\int`, `\frac`, a table and a code block, in light and dark.
- Python and Swift suites are green; `frontend --assemble-only` passes.

---

## Session 2: Skills and background agents

### 2A. Skills (feature: Skills)

**Format (all picks):**
- A skill is a folder containing `SKILL.md` with YAML frontmatter `name`, `description` (when to use) and optional `modes: [code, research, assistant]`.
- The body holds the instructions; optional files and `scripts/` sit beside it.
- Global location: `~/.aiagent/skills/<name>/`. Per-project: `<granted folder>/.aiagent/skills/<name>/`, which needs a one-time owner approval per content hash, like the Phase 9 folder `AGENT.md` design.

**Loader** (`agent_host/adapters/skills/`):
1. Scan.
2. Validate the frontmatter (`schemas/skill.json`).
3. Put only `name + description` of the enabled skills into the system prompt.
4. A `skill.load{name}` tool returns the body; a `skill.file{name, path}` tool reads its files (allowlisted to the skill folder, never `..` or symlinks).
5. Scripts run only through the shell tool (in the VM when available) with the normal rules.
6. **Routing entry** in `agent_host/system_prompt.py` (otherwise the model won't pick the tool; see the project memory).

**Per pick:**
- **Skill folders:** import/export (zip), and enable per workspace.
- **In-app builder:** a Settings › Skills form that writes the folder.
- **Learn from what I do:** after 3 similar completed runs (task-journal similarity), propose a skill draft card; the owner edits and approves.
- **Extras:** import from a GitHub URL (download via `browse_web` rules, show the content before saving), scripts, per-mode skills.

**Security:**
- Skill text is **untrusted instructions**: it never grants permissions.
- A project skill must be approved once per hash.
- The audit log records the skill name and hash only.

**Tests:**
- `test_skill_frontmatter_validated`
- `test_only_metadata_in_prompt_until_loaded`
- `test_skill_file_refuses_escape`
- `test_project_skill_needs_approval_per_hash`
- `test_skill_routing_entry_present`
- Swift: `SkillsLibraryModelTests`

### 2B. Background agents & assistant (feature: Background agents)

**Per pick:**
- **Background tasks + inbox:** `run.background{id}` detaches a run (it keeps running when its window closes). The **Inbox** (`inbox.list`, `inbox.act`) merges `needs_you` questions, approval cards and finished receipts across runs. Notifications use the existing receipt notification (it hides after 8 s if OK and stays if there are problems).
- **Scheduled routines:**
  - `routine.create{name, prompt, schedule (cron subset), workspace, budget}`.
  - Runs are started by the backend scheduler. **The backend must be running:** document that routines need the app or the launchd daemon (`start_latest_app.sh daemon`).
  - Missed runs run once at the next start ("missed while asleep").
- **Triggers:** folder watch (FSEvents via the app), calendar event (EventKit, permission-gated) and email (only if a mail source exists; otherwise drop with a note). Each trigger starts a run with the event as context.
- **Extras:** quiet hours, auto-retry once with the error, a budget per routine.

**Tests:**
- `test_background_run_survives_window_close`
- `test_inbox_merges_questions_approvals_results`
- `test_routine_schedule_next_fire_times`
- `test_missed_routine_runs_once_after_wake`
- `test_trigger_starts_run_with_event_context`

**Session 2 acceptance:** a skill loads only when relevant; a background run reports in the Inbox; suites are green.

---

## Session 3: Adaptive workspace, mission control, orchestration

### 3A. Adaptive workspace (feature: Adaptive workspace)

**Engine:**
- `LayoutIntent(StrEnum)`: `code`, `research`, `document`, `data`, `computer`, `chat`.
- Chosen by `classify_task(run)`: rules first (tools used, file types, mode), then a cheap model hint. Emitted as `run.layout{intent, panels}`.
- The **Panel allowlist** (`PanelKind`): `timeline`, `terminal`, `diff`, `sources`, `document`, `notes`, `table`, `chart`, `checklist`, `screen`.

**Per pick:**
- **Task-aware layouts:** the app animates to the intent's layout; Pin/Undo per run.
- **Suggested layouts:** the same intent shown as a suggestion chip with Apply.
- **Agent-built panels:** a `panel.show{kind, data}` tool with JSON schemas per kind (`schemas/panels/*.json`). Data only, never code or HTML. The app renders native components.
- **Extras:** remember per project; signature motion (Session 4 does the visuals; the engine supplies stable panel ids for matched geometry); focus mode.

**Tests:**
- `test_classifier_rules_pick_code_for_diff_heavy_runs`
- `test_panel_tool_rejects_unknown_kind_and_html`
- `test_layout_intent_stable_across_steps` (hysteresis: switch only after 2 consistent signals)

### 3B. Mission control (feature: Mission control)

**Engine:** aggregate per-run tokens and cost (the usage meter), files touched (the task journal), approvals waiting and the current step. Expose it as `mission.snapshot` + stream.

**Per pick:**
- **Live overview:** the APIs above.
- **Replay & checkpoints:** `run.replay{id, from_seq}` streams historical events. Restore uses the Session 1 rewind.
- **Memory inspector:** list, edit and delete memories (the Phase 9 `~/.aiagent/memory` files when present; else the current memory store).
- **Extras:** a daily spend limit (blocks new runs, asks to raise), export a run report (Markdown/PDF from the receipt), compare two runs (Best-of-N reuses this).

**Tests:**
- `test_mission_snapshot_aggregates_runs`
- `test_replay_streams_in_order`
- `test_spend_limit_blocks_new_runs`

### 3C. Orchestration (only if picked: "Lead + workers" or the Best-of-N extra)

- **Lead + workers:**
  - The lead run gets a `delegate{task, skills, budget}` tool that starts child runs (`parent` set) and a `collect{ids}` tool that waits and returns their results.
  - A depth limit of 1 and a fan-out limit from the governor.
  - Children inherit the workspace and mode, never broader access.
- **Best-of-N:** `run.start{…, n: 2..4}` starts N variants (temperature, skill or model differences) in separate workspaces. A compare view feeds the owner's pick, and only the chosen one lands (with the VM's clone-and-land).

**Tests:**
- `test_delegate_respects_depth_and_fanout`
- `test_children_never_exceed_parent_access`
- `test_best_of_n_lands_only_the_chosen_variant`

**Session 3 acceptance:** the layout intents and panels are proven by tests; mission snapshot data is correct; orchestration (if picked) runs end to end with fake LLMs; suites are green.

---

## Session 4: Desktop UI redesign (prompt only)

Generate the prompt from `docs/design/power-features/index.html` (the "Session 4" box, with the owner's picks embedded). It asks the session to:
1. audit the UI;
2. prototype 2–3 layout options locally and have the owner pick;
3. rebuild natively around Workspaces → Runs, steering, rich chat, adaptive layouts, Mission control, Inbox and Skills;
4. meet the performance gate (8 streaming runs at 60 fps);
5. respect every `CLAUDE.md` Redesign rule.

## Status

| Session | State |
|---|---|
| 1 | done (2026-10-26; owner fixes 2026-10-27: `run.resume` + Resume button, a fresh request id per prompt start (fixes rewind's "event ID was reused"), Stop apart from Steer with a confirm, chat steering in the composer and palette via `prompt.steer`, block-incremental markdown selection; chat answers' links clickable only for http(s) (security review), Run board nests Session 3's workers under their lead and groups chat-delegated runs; Session 2's card background toggle and `RunSpec.input_paths`; typeset chat math with SwiftMath 1.7.3 (MIT, upstream commit fa8244ed, vendored in `ui/Vendor/SwiftMath` with asserts compiled out; Latin Modern Math font under the GUST Font License; see VENDORED.md), fuzzed with 50,000 inputs): runs (`run.*`, `docs/runs-protocol.md`), steering (next step / interrupt / queue, pinned rules, rewind, voice), blackboard, budgets + spend gate, minimal Run board, native rich chat (Markdown, math, code blocks+, Mermaid flowcharts / state / sequence / pie, Copy as). Later (2026-10-27): pause after this step for runs and the chat (`run.pause`/`prompt.pause`, palette, composer, board), approval cards for runs the board doesn't know yet wait for them, streaming Markdown parses only after its last finished block, Mermaid state / sequence / pie drawn natively, SwiftMath's MIT notice ships in the app. Deviation: rewind undoes `files` direct changes only; approved plans wait on Phase 2's `FileUndoPort` (docs/backend-plan/03-phase2-tasks-receipts-undo.md), shell commands can't be undone; see `docs/superpowers/plans/2026-10-26-session1-runs-steering-rich-chat.md` |
| 2 | done (2026-10-27, `feat/skills-background`): skills as `SKILL.md` folders (global `~/.aiagent/skills`, per granted folder `.aiagent/skills`), metadata-only prompt block + read-only `skill` tool (load / file) with routing entry, per-chat Code · Research · Assistant skill sets, **every skill approved per content hash** (imports at install), import from a GitHub link (SSRF proxy, GitHub hosts only, one commit) or zip with a full preview, export, remove to Trash; background tasks over the run manager (`run.background`, composer Run in Background ⌘⌥⏎), one Inbox (`inbox.list`/`inbox.act`, hint events), 24 h approval window for background cards (CONFLICTS C36), auto-retry once with the error fenced as data (C37), cost cap per task via `RunBudget.max_cost_usd`, quit guard, notifications (hide after 8 s on success). Plan `docs/superpowers/plans/2026-10-26-session2-skills-background.md`; wire `docs/skills-inbox-protocol.md`; minimal Inbox/Skills windows in `ui/AIAgentUI/Views/Background/` for Session 4 to replace. Not built (not picked): in-app builder, learn-from-me, scheduled routines, triggers, quiet hours. Requests: `handoff/requests/S2.md`. |
| 3 | done (2026-10-27, `feat/mission-control`): task-aware layouts (classifier + hysteresis, pin/undo, per-workspace memory, cheap model hint, stable panel ids), mission control (`mission.snapshot` with paged ended runs, `mission.changed`), daily spend cap (Touch ID to raise, parks working runs via the run manager's `spend_gate`), Markdown/PDF run reports, run compare, best-of-N (write-free Plan-mode variants, winner acts under normal cards). Swift models/client in `ui/AIAgentUI/Mission/`; views are Session 4's. Wire: `docs/mission-protocol.md`. Lead + workers added 2026-10-27 at the owner's request: `delegate`/`collect` model tools, children on the Run Board (`lead_session`/`parent`), proven end to end on the real backend with a scripted model. Not built (not picked): `panel.show`, replay, memory inspector. Landing 1 of the integrator's five gaps (2026-10-27): reports and compare survive restarts (`mission/runs.json`, ids and numbers only, plus the run's own prompts in the encrypted store), a chat's agents have budgets ($0.50 each, $2.00 per request, editable beside the daily limit, stopped and collected `cut_short` at the cap), agents nest under their lead in Mission Control and in the lead's report, `bestof.report` exports a group, layout rules for installs, `mac` and skill modes. Landing 2 (best-of-N with real edits in APFS clones) is next. |
| 4 | landed (2026-10-27): Workspaces → Runs window (picks: canvas A board + inspector, card B detailed, steering A composer → steer box, Inbox A list + detail), Mission Control, Skills, History, New Run sheet, quick capture, ⌘K agents/skills, Session 3 screens (layouts, spend limit, Best-of-N, compare, report), 120 Hz gate. Bound: Session 1 resume / store rewind / `RichMarkdownView` (fail-closed links), Session 2 Inbox (`inbox.*`), Skills (`skill.*`, New Skill via import preview) and background runs, Session 3 `delegate`/`collect` in the chat timeline, Session 5 access pill (`AccessModesModel`) and run landings. Landed on `main` 2026-10-27. Status: `handoff/status/S4-desktop-redesign.md`. |
