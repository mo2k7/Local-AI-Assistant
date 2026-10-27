# Session 1: Multi-agent Core, Live Steering, Rich Chat — Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking. **This session: superpowers:executing-plans, inline, no subagents (owner rule).**

**Goal:** Many concurrent agent runs as first-class objects with list/stream/stop/budget APIs, a steering protocol aimed at one run (next step, interrupt, queue, Sent → Applied, pinned rules, checkpoints + rewind), a shared blackboard, a minimal Run board, and a native streaming Markdown + LaTeX renderer used by chat, notes and documents.

**Architecture:** A run is a prompt the backend starts itself: `RunManager` (core) admits it under the concurrency governor and hands it to `PromptRunExecutor`, which creates the run's own chat session and calls the existing `handle_prompt` with request id = run id and a `RunClient` wrapper around the owner's connection. The wrapper turns the run's outgoing messages into `RunEvent`s and forwards only what the app must act on (shell/computer/screen system events and approval cards). Steering lives in a per-run `RunControl` that the orchestrator consults at step boundaries through one small hook interface; nothing else in the orchestrator changes behaviour for chat prompts.

**Tech Stack:** Python 3.13 (asyncio, google-genai types), SwiftUI/AppKit (macOS 14, Observation), SwiftMath 1.7.3 (MIT) for math typesetting.

**Spec:** `docs/superpowers/plans/2026-10-26-power-features-sessions.md` (Session 1 brief, 1A/1B/1C) + owner picks (session prompt) + `docs/superpowers/plans/2026-10-26-parallel-sessions.md` (lanes, merge lock) + `docs/runs-protocol.md` (the wire, landed in Task 0).

## Global Constraints

- `CLAUDE.md` Security Invariants bind every task. A run never gets broader access than a chat prompt: every tool call keeps `tools/executor.py` validation, approval cards, sandbox and audit.
- Hexagonal rings: `contracts` ← `core` ← `adapters`; `test_architecture_rules.py` must stay green. Core never imports adapters; wiring only in `agent_host/main.py`.
- Owner text (task, steer, pinned rule) never enters the audit log or logs: audit the run id, `how` and `sha256(text)` only.
- Lane: own `agent_host/contracts/types/runs.py`, `contracts/ports/runs.py`, `core/runs/`, `core/use_cases/manage_runs.py`, `run.*` IPC, `docs/runs-protocol.md`, `ui/AIAgentUI/Runs/`, `ui/AIAgentUI/Views/Components/RichMarkdown/`, blackboard tool. Shared hot files (`main.py`, `system_prompt.py`, `ipc/server.py` registry, `ui/Package.swift`, `AppState.swift`, `CLAUDE.md`): small appended blocks only. Never edit `ui/AIAgentUI/Services/Shell/` or `agent_host/adapters/tools/shell/` (Session 5).
- UI: Theme/Motion only (no literal colors or fonts), SF Symbols only, light primary + dark, Reduce Motion respected, every Preview in light + dark + Reduce Motion. No web views, no JS.
- Steer injection text: `[Owner steering] <text>`. Pinned block header: `Standing rules from the owner (added during this task; follow them until the task ends):`.
- Budget question: text `Budget reached: <used> of <cap> <unit>.`, choices exactly `Continue`, `Stop`.
- Limits (from `runs.py`): task ≤ 20,000 chars, steer ≤ 4,000, rule ≤ 500, ≤ 20 pinned rules, ≤ 16 skills, 5,000 kept events per run, 50 kept ended runs, 50 live runs.
- Verification commands (show real output): `poetry run pytest tests --ignore=tests/integration -q -p no:cacheprovider --no-cov` (main checkout), `poetry run ruff check .`, `poetry run mypy agent_host`, `swift build --package-path ui`, `swift test --package-path ui` (failures say "recorded an issue"), `scripts/start_latest_app.sh frontend --assemble-only`. Never launch the app.
- Commits: conventional prefix + `Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>`. Merge to `main` only by `--ff-only` under `$(git rev-parse --git-common-dir)/merge.lock`.

## Decisions recorded in this plan

- **Renderer (1C time-box, done):** native renderer on the app's existing `NoteMarkdownParser` lineage + SwiftMath. SwiftStreamingMarkdown (MIT, macOS 14) was rejected: inline math only as `\(…\)` (the pick names `$x^2$`), code highlighting through highlight.js in JavaScriptCore (conflicts with "no JS"), theming not guaranteed Theme-only. LiYanan2004/MarkdownView: no streaming design, no cross-block selection. SwiftMath: MIT, zero dependencies, macOS 12+, fonts in a resource bundle that `start_latest_app.sh` already copies (`*.bundle` → `Contents/Resources`).
- **Rewind on today's engines:** the task journal is not wired in `main.py` and `FileUndoPort` has no implementation, so rewind undoes the `files` direct changes the run made after the checkpoint through their `undo_token`s (`files{action:"undo"}`, newest first, same engine, run-time re-checks). Changes from approved plans and shell commands are reported as not undoable (an `error` event and a lower `undone` count), never faked.
- **Runs reuse `handle_prompt`:** all prompt validation, timeouts, registration, cancel and cleanup are reused. Each run uses its own client address (`<owner address>#<run id>`) so the per-client prompt cap (2) doesn't throttle runs; a `busy` reply re-queues the run instead of failing it.
- **Approval cards of a run** are forwarded raw to the app (it routes `run-…` request ids to the run board) and mirrored as `approval` events for the Inbox (Session 2). Answers stay on `tool.confirm`.

## Review Focus

1. **A steer that lands as the run gives its final answer** (owner types while the last answer streams): `next_step` and `queue` notes continue the run with the note instead of being swallowed; only a run that really ended reports `dropped`. Test: Task 7 `test_next_step_steer_pending_at_final_answer_continues_the_run`.
2. **Interrupt racing Stop** (⌘. then Stop, or Stop mid-interrupt): Stop always wins and the run ends `stopped`; the interrupt scope never swallows a real cancel. Test: Task 2 `test_step_scope_never_swallows_a_real_cancel`.
3. **Saturation** (several runs + a chat prompt hit `MAX_ACTIVE_PROMPTS`): the run goes back to `queued` and starts when a slot frees, never `failed`. Test: Task 5 `test_busy_reply_requeues_the_run`.
4. **A run's approval card while the owner looks at another chat**: the card reaches the app, shows on the board, and `tool.confirm` answers it; no card is lost to the chat's current-request filter. Tests: Task 5 `test_run_approval_card_is_forwarded_and_mirrored`, Task 12 `RunApprovalRoutingTests`.
5. **Rewind after the owner edited a file the run changed**: the undo refuses (fingerprint mismatch) and the rewind reports it; nothing is forced or hard-deleted. Test: Task 8 `test_rewind_reports_changes_it_cannot_undo`.

---

### Task 0: Run contracts and the wire (DONE, on `main` at `3e2e4ec`)

`agent_host/contracts/types/runs.py`, `agent_host/contracts/ports/runs.py`, `docs/runs-protocol.md`, `tests/fixtures/runs/`, `tests/unit/test_runs_protocol.py`, `tests/unit/test_runs_contracts.py`. Later tasks use these names verbatim.

---

### Task 1: `RunControl` — per-run steering inbox, pinned rules, checkpoints, interrupt scope

**Files:**
- Create: `agent_host/core/runs/__init__.py`, `agent_host/core/runs/control.py`
- Test: `tests/unit/test_runs_control.py`

**Interfaces:**
- Consumes: `RunId`, `RunEventKind`, `SteerHow`, `SteerStatus`, `PinnedRule`, `CheckpointRef`, `MAX_*` (Task 0); `Clock` port.
- Produces (all event-loop only):
  - `class StepInterrupted(Exception)` — raised at a step scope's exit when an interrupt cancelled it; message `"Interrupted by the owner before it finished."`
  - `class RunStepHooks(Protocol)`: `async def before_model_call(self, *, step: int, history: list[types.Content]) -> None`; `def pinned_block(self) -> str`; `def at_turn_end(self, *, step: int) -> list[str]`; `def step_scope(self) -> AbstractAsyncContextManager[None]`; `def attach_history(self, history: list[types.Content]) -> None`; `def initial_history(self) -> list[types.Content] | None`; `def label_step(self, step: int, label: str) -> None`.
  - `class RunControl(RunStepHooks)`: `__init__(self, run_id: RunId, *, emit: Callable[[RunEventKind, dict[str, Any]], None], clock: Clock, gate: Callable[[int], Awaitable[None]] | None = None)`; `steer(text, how) -> str` (`steer-<12 hex>`); `pin(text) -> PinnedRule` (`rule-<8 hex>`); `unpin(rule_id) -> bool`; `pinned_rules -> tuple[PinnedRule, ...]`; `checkpoints -> tuple[CheckpointRef, ...]`; `checkpoint_history_len(ckpt) -> int | None`; `request_rewind(ckpt, *, resumed_history: list[Content] | None) -> None`; `drop_pending() -> int`; `history -> list[Content] | None`; `current_step -> int`.
  - `inject_steer_parts(history, texts) -> None` (module function): appends `Part.from_text("[Owner steering] …")` to the last `user` Content, else appends a new user Content.

- [ ] **Step 1: Write the failing tests**

```python
def test_steer_reports_sent_then_applied_with_the_step(): ...
    # steer(next_step) → events [steer{steer_id,text,how}, steer_status{sent,None}];
    # before_model_call(step=3, history=[user prompt]) → history[-1] ends with
    # Part text "[Owner steering] Skip refurbished models"; emits steer_status{applied, 3}
def test_steers_merge_into_the_last_user_turn_never_a_second_user_turn(): ...
def test_queue_waits_for_turn_end(): ...            # before_model_call leaves it; at_turn_end → ["[Owner steering] …"], status queued then applied
def test_next_step_pending_at_turn_end_is_applied_there(): ...
def test_interrupt_inside_a_step_scope_raises_step_interrupted(): ...
    # async with control.step_scope(): await asyncio.sleep(10) ; steer(interrupt) from another task
    # → StepInterrupted; statuses sent, interrupted; next before_model_call → applied
def test_interrupt_outside_a_step_behaves_like_next_step(): ...
def test_step_scope_never_swallows_a_real_cancel(): ...        # task.cancel() inside scope → CancelledError, even if an interrupt also fired
def test_pinned_block_lists_rules_in_order_until_unpinned(): ...  # exact header from Global Constraints; empty string when none
def test_pin_limits(): ...                                       # 21st rule → ValueError
def test_checkpoint_taken_after_each_completed_step(): ...      # before_model_call(step=2, history of len 3) → CheckpointRef(step=1, label="After step 1"), history_len 3
def test_request_rewind_truncates_history_at_next_boundary(): ...
def test_drop_pending_reports_dropped_for_every_unapplied_steer(): ...
```

- [ ] **Step 2: Run** `poetry run pytest tests/unit/test_runs_control.py -q --no-cov` — expect ImportError.
- [ ] **Step 3: Implement `agent_host/core/runs/control.py`.** `step_scope` mirrors `asyncio.timeout`: record `task.cancelling()` on enter; `interrupt` calls `task.cancel(msg="run.interrupt")`; on exit with `CancelledError` and an interrupt pending, `task.uncancel()` and raise `StepInterrupted` only if `task.uncancel()` brought the count back to the entry value (else re-raise: a real Stop is pending). Checkpoint label is set by the orchestrator via `label_step(step, label)` (tool name, e.g. `After files`); default `After step N`.
- [ ] **Step 4: Run the tests** — PASS.
- [ ] **Step 5: Commit** `feat(runs): RunControl steering inbox, pinned rules, checkpoints and interrupt scope`.

---

### Task 2: Orchestrator step-boundary hooks

**Files:**
- Modify: `agent_host/core/orchestrator.py` (constructor param; loop top; both model-call kwargs; final-answer site near `text = _decorate_mode_result(text)`; tool awaits: shell `_shell_plugin.execute`, computer-use launcher, notes plugin, read_screen plugin, generic `execute_scoped` / `self._run_blocking(tool.execute)` / device proxy, `_run_parallel_batch`, approval waits; first-call branch)
- Create: `tests/unit/runs_harness.py` (shared full-stack harness), `tests/unit/test_runs_orchestrator_hooks.py`

**Interfaces:**
- Consumes: `RunStepHooks`, `StepInterrupted` (Task 1).
- Produces: `PromptOrchestrator(..., run_hooks: Callable[[str], RunStepHooks | None] | None = None)`. With no hooks for a request id, behaviour is byte-identical (all existing tests stay green).
- `tests/unit/runs_harness.py`: `async with RunHarness(monkeypatch, tmp_path, script) as h:` boots `main.run_server` with `_FakeServer` and a scripted fake model (`script: Callable[[ModelCall], dict]`, `ModelCall(contents, system_instruction, request_id)`), exposes `h.server`, `h.client` (records sent messages), `h.orchestrator`, `h.model_calls: list[ModelCall]`, `h.call(method, params) -> dict`, `h.wait_for(predicate, timeout=5)`. Reused by Tasks 5–9.

- [ ] **Step 1: Write the failing tests** (orchestrator driven by `prompt` with a hooks registry set on `h.orchestrator._run_hooks`):

```python
async def test_no_hooks_means_identical_history(): ...
async def test_boundary_runs_before_every_model_call_including_the_first(): ...
async def test_pinned_block_is_appended_to_the_system_instruction_of_each_call(): ...
async def test_step_interrupted_shell_becomes_a_tool_result_and_the_loop_continues(): ...
async def test_queued_steer_at_final_answer_continues_instead_of_finishing(): ...
async def test_initial_history_resumes_through_the_continuation_api(): ...
```

- [ ] **Step 2: Run** — FAIL.
- [ ] **Step 3: Implement.** Loop top (before status/model call): `hooks = self._run_hooks(request_id) if self._run_hooks else None`; on first iteration `hooks.attach_history(conversation_history)`; `await hooks.before_model_call(step=chain_depth, history=conversation_history)`; `turn_instruction = system_instruction + ("\n\n" + block if (block := hooks.pinned_block()) else "")`, passed as `system_instruction` to both calls. The first call uses `send_prompt_with_tools` only while `len(conversation_history) == 1` and no `initial_history`; otherwise continuation. The model call itself sits in `hooks.step_scope()` (⌘. during long thinking re-asks with the note). Final-answer site: `if hooks and (extra := hooks.at_turn_end(step=chain_depth))`: append model text turn + `inject_steer_parts`, `continue`. Every tool await listed above goes inside `async with self._step_scope(request_id):` (a `contextlib.nullcontext()` without hooks); `StepInterrupted` becomes that tool's normal failure result (`{"ok": False, "output": "Interrupted by the owner before it finished."}`) and the destructive-tool early `break` is skipped when interrupted. Label checkpoints: after each tool branch completes, `hooks.label_step(chain_depth, f"After {tool_call.name}")`.
- [ ] **Step 4: Run** the new tests + `tests/unit/test_parallel_tools.py tests/unit/test_multicall_early_replies.py tests/unit/test_response_streaming_rpc.py` — PASS.
- [ ] **Step 5: Commit** `feat(runs): orchestrator step-boundary hooks for steering, pinned rules and interrupt`.

---

### Task 3: Cost estimate and budget gate

**Files:**
- Create: `agent_host/core/runs/pricing.py`, `tests/unit/test_runs_pricing.py`

**Interfaces:**
- Produces: `estimate_cost_usd(model: str, tokens_in: int, tokens_out: int, tokens_thinking: int) -> float` (thinking billed as output; unknown model → the default row); `PRICE_TABLE: Mapping[str, tuple[float, float]]` (USD per 1M input/output tokens, longest-prefix match: `gemini-2.5-pro` 1.25/10.00, `gemini-2.5-flash-lite` 0.10/0.40, `gemini-2.5-flash` 0.30/2.50, `gemini-3-pro` 2.00/12.00, `gemini-3-flash` 0.50/3.00, default 0.30/2.50); `run_tokens(usage: Usage) -> int`.

- [ ] **Step 1: Tests** `test_cost_uses_longest_prefix_row`, `test_thinking_tokens_bill_as_output`, `test_unknown_model_uses_default_row`, `test_unreported_counts_are_zero`.
- [ ] **Step 2–4:** fail → implement → pass.
- [ ] **Step 5: Commit** `feat(runs): model price table for run cost estimates`.

---

### Task 4: `RunManager`

**Files:**
- Create: `agent_host/core/runs/run_manager.py`, `agent_host/core/runs/executor.py` (the executor Protocol), `tests/unit/test_run_manager.py`

**Interfaces:**
- Consumes: Tasks 0, 1, 3; `ConcurrencyGovernor` (`fits(in_use, weight)`, `limit`); `Clock`.
- Produces:
  - `class RunExecutor(Protocol)`: `async def execute(self, run: RunHandle) -> RunOutcome`.
  - `@dataclass(frozen=True) RunOutcome(state: RunState, reason: str = "", error: str | None = None, sentence: str | None = None, requeue: bool = False)`.
  - `class RunHandle`: `run_id`, `spec`, `client`, `control: RunControl`, `emit(kind, payload)`, `set_step(text)`, `record_usage(model, tokens_in, tokens_out, tokens_thinking)`, `approvals_waiting(delta)`, `files_touched(n)`, `session_id` (set by executor), `task_id`.
  - `class RunManager(RunManagerPort)`: `__init__(self, *, executor: RunExecutor, governor: ConcurrencyGovernor, clock: Clock, audit: Callable[[str, dict[str, Any]], Awaitable[None]] | None = None, max_events: int = 5000, max_ended: int = 50, max_live: int = 50)`; all port methods; `hooks_for(request_id: str) -> RunControl | None` (the orchestrator lookup); `client_disconnected(client) -> None`; `answer_budget(...)` via `answer`.
  - Budget gate (given to each `RunControl` as `gate`): before a model call, if `spec.budget.exceeded(...)` → state `needs_you`, reason `Budget reached`, events `budget{limit,used,cap}` + `question{question_id,text,choices:["Continue","Stop"]}`, await the answer under `exempt_from_prompt_timeout()`; `Continue` raises each reached cap by its original amount and returns; `Stop` stops the run.
  - `run.state` emission throttle: state/approvals/pins/checkpoints/background changes immediately; usage/step changes at most every 500 ms.

- [ ] **Step 1: Tests** (fake executor scripted per run):

```python
async def test_runs_start_list_stop(): ...             # start → queued then working; list in start order; stop → stopped, idempotent
async def test_admission_respects_the_governor_limit(): ...   # limit 2: third run stays queued until one ends
async def test_events_have_gapless_seq_and_replay_from_seq(): ...
async def test_subscribe_ends_after_finished_and_watch_all_sees_every_run(): ...
async def test_run_budget_moves_to_needs_you(): ...   # usage past max_tokens → needs_you, budget + question events; answer Continue → working with max_tokens doubled; Stop → stopped
async def test_steer_after_run_end_reports_dropped(): ...      # pending queue steer at finish → steer_status dropped; steer() on ended run → RunEndedError
async def test_disconnect_stops_runs_unless_background(): ...
async def test_too_many_live_runs_refused(): ...
async def test_ended_runs_are_evicted_oldest_first(): ...
async def test_steer_and_pin_are_audited_by_hash_only(): ...   # audit payload has sha256, never the text
async def test_requeue_outcome_puts_the_run_back_in_queue(): ...
```

- [ ] **Step 2–4:** fail → implement → pass.
- [ ] **Step 5: Commit** `feat(runs): RunManager with governor admission, event log, budgets and steering`.

---

### Task 5: `PromptRunExecutor` and `RunClient`

**Files:**
- Create: `agent_host/core/runs/prompt_executor.py`, `agent_host/core/runs/run_client.py`, `tests/unit/test_runs_executor.py`

**Interfaces:**
- Consumes: `RunHandle`, `RunOutcome` (Task 4); `InfrastructureHandlers.handle_prompt(request, client)`; `memory_manager.create_session(title=..., memory_mode=MemoryMode.ON)`; `active_prompt_tasks` dict (to await the run's prompt task).
- Produces:
  - `class RunClient`: proxies `address` (`f"{owner.address}#{run_id}"`), `is_connected`, `writer`; `async send(payload: bytes)`. Translation: `status` → `status{text}` + `set_step`; `stream` → `text{delta}`; `thought` → `thought{delta}`; `tool_call` executing/success/failed → `tool{name,status,summary}`; `tool_call` pending → forward raw to the owner + `approval{…}` (+ `approval_resolved` when the matching `approval.resolved` system event passes); `result` → keeps `content` (for `finished.sentence`) and usage; `error` → terminal error (`-32800` → stopped; `reason: busy` → requeue; else failed with the sanitized message); `system` events of domains `shell`, `computer`, `screen`, `device`, `approval` → forwarded raw; other system events (`task`, `step`, `plan`, `doc`) → dropped from the owner's chat stream.
  - `class PromptRunExecutor(RunExecutor)`: `__init__(self, *, handle_prompt, create_session, active_tasks, run_blocking)`; `execute(run)` creates the session (title = first line of the task, ≤ 80 chars), sends `IncomingRequest(id=run_id, method="prompt", params={prompt, session_id, execution_mode, model?, deep_think, thought_summaries: True})`, awaits the tracked task, returns the outcome.

- [ ] **Step 1: Tests** through `RunHarness`:

```python
async def test_two_runs_progress_concurrently(): ...   # fake model: each run makes 2 shell-free tool calls with a 50 ms delay; both reach done; their events interleave in watch_all
async def test_runs_never_share_shell_session(): ...   # two runs in workspace "default" each call shell; the shell.run events carry different session_id values
async def test_run_result_becomes_finished_with_the_sentence(): ...
async def test_busy_reply_requeues_the_run(): ...      # MAX_ACTIVE_PROMPTS patched to 1 with a chat prompt in flight
async def test_run_approval_card_is_forwarded_and_mirrored(): ...  # pending tool_call reaches the owner raw; approval event has exactly the protocol keys; tool.confirm answers it
async def test_owner_stop_ends_the_run_stopped(): ...
```

- [ ] **Step 2–4:** fail → implement → pass.
- [ ] **Step 5: Commit** `feat(runs): runs execute through handle_prompt behind a translating client`.

---

### Task 6: `run.*` IPC, rate buckets and wiring

**Files:**
- Create: `agent_host/core/use_cases/manage_runs.py`, `tests/unit/test_runs_ipc.py`
- Modify: `agent_host/main.py` (append a "Runs" block: governor, `RunManager`, `PromptRunExecutor`, `RunUseCases`, handler registration, orchestrator `run_hooks=run_manager.hooks_for`, disconnect fan-out), `agent_host/ipc/server.py` (`_TRACE_METHODS` += run methods; `RUN_REPLY_METHODS` += `run.subscribe`; `OWNER_CONTROL_METHODS` += `run.stop`, `run.steer`, `run.answer`), `tests/regression/test_ui_only_methods_unreachable.py` only if it enumerates methods.

**Interfaces:**
- Produces: `class RunUseCases`: `handle_start/stop/list/subscribe/unsubscribe/steer/pin/unpin/rewind/budget/answer(request, client)`; `client_disconnected(client)` (drops subscriptions). Notifications are `SystemMessage.lifecycle_event(run_id, domain="run", action=…, payload=…)` exactly as `docs/runs-protocol.md` §3; replies `ResultMessage.create(id, json.dumps(obj))`; errors `reason_error(id, reason, message)` with §6 reasons.

- [ ] **Step 1: Tests:**

```python
async def test_run_start_reply_and_state_notifications_match_the_fixtures(): ...
async def test_subscribe_replays_then_follows_live_in_seq_order(): ...
async def test_invalid_params_use_the_documented_reasons(): ...   # unknown_run, run_ended, invalid_params, unknown_checkpoint, unknown_question, too_many_runs
async def test_rate_buckets(): ...      # _SlidingWindowRateLimiter bucket for run.subscribe == "run"; run.stop/run.steer/run.answer == "owner"; run.start == "general"
async def test_steer_status_notification_uses_action_steer_status(): ...
```

- [ ] **Step 2–4:** fail → implement → pass; then `poetry run pytest tests/unit/test_architecture_rules.py tests/regression -q --no-cov`.
- [ ] **Step 5: Commit** `feat(runs): run.* IPC handlers, notifications and rate buckets`.

---

### Task 7: Steering semantics end to end (+ computer-use unification)

**Files:**
- Create: `tests/unit/test_runs_steering.py`
- Modify: `agent_host/core/runs/run_manager.py` (CU forwarding), `agent_host/main.py` (pass `infra` CU steer callable)

**Interfaces:**
- Consumes: everything above. `RunManager(..., computer_steer: Callable[[str], bool] | None)`: while a run's current tool is `computer_use`, `steer()` also forwards the text to the live session (`controls.steer(kind="say", text=...)`, as `computer.steer` does) and reports `applied` when it was accepted.

- [ ] **Step 1: Tests** (the brief's names, through `run.*` on the harness; the fake model records every `contents` it receives):

```python
async def test_steer_injected_at_next_tool_boundary_not_mid_stream(): ...   # steer while the model streams step 1 → absent from call 1's contents, present (as the last user part) in call 2's
async def test_interrupt_cancels_current_tool_then_injects(): ...          # a slow tool (plugin awaiting an Event) is cancelled; its function response says "Interrupted by the owner…"; the note is in the next call
async def test_queue_waits_for_turn_end(): ...                              # queue steer during a tool step is not in call 2; model answers → call 3 has the note; statuses sent, queued, applied
async def test_pinned_rule_present_in_every_following_model_call(): ...     # pin after call 1 → calls 2..n system_instruction contain the rule; unpin → absent
async def test_steer_status_sent_then_applied_at_boundary(): ...           # run.steer.status notifications: sent (step null) then applied (step 2)
async def test_steer_after_run_end_reports_dropped(): ...
async def test_next_step_steer_pending_at_final_answer_continues_the_run(): ...
async def test_steer_to_a_run_in_computer_use_reaches_the_live_session(): ...
```

- [ ] **Step 2–4:** fail → fix → pass.
- [ ] **Step 5: Commit** `test(runs): steering semantics end to end; route steers into live computer use`.

---

### Task 8: Rewind

**Files:**
- Create: `agent_host/core/runs/rewind.py`, `tests/unit/test_runs_rewind.py`
- Modify: `run_manager.py` (`rewind`), `prompt_executor.py` (resume an ended run with `initial_history`)

**Interfaces:**
- Produces: `undo_tokens_after(history: Sequence[types.Content], history_len: int) -> list[str]` (newest first; from `files` function responses whose output has `undo_token`, including nested `results[*].undo_token`); `RewindPlan(tokens, not_undoable: int)` where `not_undoable` counts `files` apply/shell steps after the checkpoint; `RunManager.rewind` runs `tool_executor.execute("files", {"action": "undo", "undo_token": t})` off-loop via the executor's `undo(token) -> bool`, truncates (live run: `control.request_rewind`; ended run: re-execute with `initial_history = history[:len]`), emits `checkpoint`-scoped `error` for refusals, returns `(snapshot, undone)`.

- [ ] **Step 1: Tests:**

```python
async def test_rewind_restores_files_and_truncates_history(): ...  # real files tool in tmp_path: step 1 create_folder, step 2 rename; rewind to ckpt after step 1 → rename undone, folder kept; next model call's contents has the checkpoint's length
async def test_rewind_reports_changes_it_cannot_undo(): ...        # owner edits the renamed file → undo refuses → undone 0, error event
async def test_rewind_of_an_ended_run_resumes_it(): ...
async def test_rewind_unknown_checkpoint_is_refused(): ...
```

- [ ] **Step 2–4:** fail → implement → pass.
- [ ] **Step 5: Commit** `feat(runs): rewind to a checkpoint with file undo and history truncation`.

---

### Task 9: Shared blackboard

**Files:**
- Create: `agent_host/contracts/ports/blackboard.py` (`BlackboardStore` Protocol: `read(workspace_id) -> str`, `append(workspace_id, entry: str) -> None`), `agent_host/adapters/storage/blackboard_store.py` (one `notes.md` per workspace under the memory root's `workspaces/<id>/`, 256 KB cap, oldest entries trimmed, atomic write), `agent_host/adapters/tools/blackboard/{__init__,plugin}.py`, `schemas/blackboard.json`, `tests/unit/test_blackboard.py`
- Modify: tool registration (`agent_host/composition.py` or where `manage_notes` registers), `agent_host/system_prompt.py` (routing entry), `agent_host/main.py`

**Interfaces:**
- Tool `blackboard{action: "read" | "post", text?: string (1–4,000)}`; the workspace comes from the run of `_request_id` (`run_manager.get(...).spec.workspace_id`), chat prompts use `default`. `post` appends `## <run task, first 60 chars> · <HH:MM>\n<text>`; output `{ok, workspace_id, chars}` / `{ok, text}`. T0 (no card): it writes only its own store, which is under the always-blocked memory root, so `files` can't reach it.

- [ ] **Step 1: Tests** `test_blackboard_schema_validates`, `test_post_then_read_round_trip_per_workspace`, `test_workspace_comes_from_the_calling_run`, `test_store_trims_oldest_entries_past_the_cap`, `test_blackboard_routing_entry_present` (system prompt mentions `blackboard` with when-to-use), `test_blackboard_store_is_inside_the_blocked_memory_root`.
- [ ] **Step 2–4:** fail → implement → pass.
- [ ] **Step 5: Commit** `feat(runs): shared blackboard tool per workspace`.

---

### Task 10: Swift run models, `RunStore`, `RunsClient`

**Files:**
- Create: `ui/AIAgentUI/Runs/RunModels.swift`, `ui/AIAgentUI/Runs/RunStore.swift`, `ui/AIAgentUI/Runs/RunsClient.swift`, `ui/Tests/AIAgentUITests/Runs/RunModelsTests.swift`, `ui/Tests/AIAgentUITests/Runs/RunStoreTests.swift`
- Modify: `ui/AIAgentUI/IPC/IPCClient.swift` (append `func sendRunRPC(method: String, params: [String: AnyCodable]) async throws -> String` wrapping the private `sendRPC`), `ui/AIAgentUI/State/AppState.swift` (in `handleSystemEvent`, before shell routing: `if event.domain == "run" { RunStore.shared.receive(event); return }`)

**Interfaces:**
- `RunModels.swift`: `typealias RunID = String`; Codable `RunState`, `RunBudget`, `RunSpec`, `PinnedRule`, `CheckpointRef`, `RunSnapshot`, `RunEventKind`, `RunEvent` (payload `[String: JSONValue]`), `SteerHow`, `SteerStatus`, `SteerStatusUpdate(id, seq, steerID, status, step)`, snake_case keys.
- `RunStore` (`@MainActor @Observable final class`, `static let shared`): `orderedIDs: [RunID]`, `entry(_:) -> RunEntry?`, `receive(_ event: IPCSystemEvent)`, `apply(state:)`, `apply(event:)`, `apply(steer:)`, `upsert(_ snapshot:)`. `RunEntry` (`@Observable final class`): `snapshot`, `events` (≤ 2,000; `text`/`thought` deltas coalesce into the previous event of the same kind), `latestSteer`, `steers: [String: SteerStatusUpdate]`, `lastSeq` (drops `seq <= lastSeq`).
- `RunsClient` protocol: `start(_ spec: RunSpec) async throws -> RunSnapshot`, `stop(_:)`, `list()`, `subscribe(_:fromSeq:)`, `unsubscribe(_:)`, `steer(_:text:how:) async throws -> String`, `pin(_:rule:) -> String`, `unpin(_:ruleID:)`, `rewind(_:checkpoint:) -> (RunSnapshot, Int)`, `setBudget(_:_:)`, `answer(_:questionID:choice:)`; `extension IPCClient: RunsClient`.

- [ ] **Step 1: Tests:** `decodesEveryFixture` (reads `../tests/fixtures/runs/*.json` via `#filePath`), `dropsStaleSeq`, `coalescesTextDeltas`, `orderedIDsChangeOnlyOnInsertOrRemove`, `steerStatusTracksLatest`.
- [ ] **Step 2–4:** `swift test --package-path ui --filter Run` fail → implement → pass.
- [ ] **Step 5: Commit** `feat(ui): run models, observable RunStore and RunsClient`.

---

### Task 11: `RunListModel`, `SteerTargetModel`, `SteeringComposerModel`

**Files:**
- Create: `ui/AIAgentUI/Runs/RunListModel.swift`, `ui/AIAgentUI/Runs/SteerTargetModel.swift`, `ui/AIAgentUI/Runs/SteeringComposerModel.swift`, tests `RunListModelTests.swift`, `SteerTargetModelTests.swift`, `SteeringComposerModelTests.swift` under `ui/Tests/AIAgentUITests/Runs/`

**Interfaces:**
- `enum RunBoardColumn: CaseIterable { queued, working, needsYou, done }` (`paused` → working column with a Paused chip; failed/stopped → done with chips). `RunListModel.columns(_ snapshots: [RunSnapshot]) -> [RunBoardColumn: [RunSnapshot]]` (working/needs-you: oldest first; done: newest `ended_ms` first); `chip(for:) -> RunChip(title, icon: IconKey, tone)` with titles `Queued`, `Working`, `Needs You`, `Paused`, `Done`, `Failed`, `Stopped`; `number(of id:) -> Int?` (1-based over live runs in board order, ≤ 9).
- `SteerTargetModel` (`@Observable`): `target: RunID?`, `select(_:)`, `select(number:in:)`, `clear()`, `reconcile(liveIDs:)` (drops a target that ended or vanished; keeps it across reorder).
- `SteeringComposerModel`: `enum KeyAction { steer(SteerHow), interrupt, none }`; `action(for key: ComposerKey) -> KeyAction` (Return → `.steer(.nextStep)`, ⌥Return → `.steer(.queue)`, ⌘. → `.interrupt`, ⇧Return → `.none` newline); `placeholder(target:) -> String` = `Steer “<task, 40 chars>”` / `Pick an agent to steer`; `send(...)` validates 1–4,000 chars.

- [ ] **Step 1: Tests** per brief: Return = steer, ⌥Return = queue, ⌘. = interrupt; click or ⌘1–9 selects, Esc clears, target survives reordering; ordering + chips.
- [ ] **Step 2–5:** fail → implement → pass → commit `feat(ui): run board ordering, steer target and steering composer models`.

---

### Task 12: Minimal Run board window, run approvals, menu item

**Files:**
- Create: `ui/AIAgentUI/Runs/RunBoardView.swift` (+ card, column, composer subviews in the same folder), `ui/AIAgentUI/Runs/RunBoardPreviews.swift`, `ui/Tests/AIAgentUITests/Runs/RunApprovalRoutingTests.swift`
- Modify: `ui/AIAgentUI/App/AIAgentUIApp.swift` (append `Window("Run Board", id: "run-board")` + a `CommandGroup(after: .windowList)` button "Run Board" ⌘⇧B), `ui/AIAgentUI/IPC/IPCClient.swift` (`handleToolCall`: a `run-` request id with `.pending` goes to `RunStore.shared.receiveApproval(toolCall, requestID)` before the current-request guard)

**Interfaces:** the board: a "New run" field (Return starts `RunSpec(task:)`), four columns, cards (task, live step, elapsed, tokens, cost, chip, Stop, Steer; click selects the steer target and rings it in `Theme` accent), a budget-question row (`Continue` / `Stop`), inline `ApprovalCardModel` cards for the run (built with `ApprovalCardModel.Request(toolCall:)` and the existing responder), pinned rules with remove, checkpoints menu with Rewind, and the steering composer pinned at the bottom (`SteeringComposerModel`, mic hold-to-talk reusing `ComposerVoice`). ⌘1–9, Esc, ⌘. bound as window shortcuts, each also a visible button. Subscribes to every live run on appear.

- [ ] **Step 1: Tests:** `RunApprovalRoutingTests` (`runPendingToolCallBecomesABoardCard`, `chatPendingToolCallStillUsesTheCurrentRequestGuard`), `RunBoardSnapshotTests` light/dark render without crash.
- [ ] **Step 2–5:** fail → implement → pass → commit `feat(ui): minimal Run board window with steering, approvals and rewind`.

---

### Task 13: Streaming-aware rich Markdown parser (math, code, mermaid)

**Files:**
- Create: `ui/AIAgentUI/Views/Components/RichMarkdown/RichMarkdownParser.swift`, `ui/Tests/AIAgentUITests/RichMarkdown/RichMarkdownParserTests.swift`

**Interfaces:**
- `enum RichBlock: Equatable { heading(level, [RichInline]), paragraph([RichInline]), bullet([[RichInline]]), numbered([[RichInline]]), quote([RichInline]), code(language: String, text: String, closed: Bool), mermaid(String), math(String, closed: Bool), table(headers: [[RichInline]], rows: [[[RichInline]]]), rule }`; `enum RichInline: Equatable { text(String), strong([RichInline]), emphasis([RichInline]), code(String), link(String, URL), math(String), pendingMath }`.
- `RichMarkdownParser.parse(_ text: String, streaming: Bool) -> [RichBlock]`. Math: `$…$` (opening `$` followed by non-space, closing `$` preceded by non-space and not followed by a digit; `\$` escapes; never inside code), `\(…\)`, display `$$…$$` / `\[…\]` (may span lines). While `streaming`, an unclosed `$`/`$$`/`\(`/`\[` at the tail becomes `pendingMath` / `.math(_, closed: false)`; not streaming, it stays literal text. ```` ```mermaid ```` → `.mermaid`.

- [ ] **Step 1: Tests:** `inlineDollarMath`, `currencyIsNotMath` (`$5 and $10` stays text), `displayMathSpansLines`, `parenAndBracketDelimiters`, `unclosedInlineMathWhileStreamingIsPending`, `unclosedDisplayMathWhileStreamingIsOpenBlock`, `unclosedMathWhenDoneIsLiteral`, `mathNeverInsideCode`, `tablesListsCodeHeadingsQuotes`, `mermaidFenceBecomesDiagram`, `parsesTwoThousandTokensUnderBudget` (< 50 ms for 8 KB on the test machine, measured with `ContinuousClock`).
- [ ] **Step 2–5:** fail → implement → pass → commit `feat(ui): streaming-aware rich Markdown parser with inline and display math`.

---

### Task 14: `RichMarkdownView` + SwiftMath

**Files:**
- Modify: `ui/Package.swift` (append `.package(url: "https://github.com/mgriebling/SwiftMath.git", exact: "1.7.3")` and the product on `AIAgentApp`)
- Create: `RichMarkdown/RichMarkdownView.swift`, `RichMarkdown/MathFormulaView.swift` (SwiftMath `MTMathImage`/`MTMathUILabel` → `NSImage`, cached by `(latex, fontSize, colorScheme, display)`; render failure → the TeX source in code style), `RichMarkdown/RichMarkdownPreviews.swift`, `ui/Tests/AIAgentUITests/RichMarkdown/RichMarkdownViewTests.swift`, `.../RichMarkdownStreamingPerfTests.swift`

**Interfaces:**
- `struct RichMarkdownView: View { init(text: String, isStreaming: Bool, style: RichMarkdownStyle = .chat) }` (Session 4's seam). Paragraphs are one `Text` built by concatenation (`Text(verbatim:)` + `Text(Image(nsImage:))` for inline math, baseline-offset to the formula's descent) so `.textSelection(.enabled)` selects across text; display math is its own row, horizontally scrollable; `pendingMath` renders a `Theme.fg3` placeholder "…" capsule with the same height (no reflow when it closes). Fonts/colors only from `Theme`; math uses the body font size. `RichMarkdownStyle { chat, note, document }` maps to existing `Theme.Fonts`.
- Re-parse is incremental per stable block: blocks before the last are cached by their source range; only the tail block re-parses while streaming.

- [ ] **Step 1: Tests** per brief: `rendersTablesListsCode`, `inlineAndDisplayMath` (calculus answer with `\int_0^1 x^2\,dx = \frac{1}{3}`, a table and a code block renders in light and dark via `ImageRenderer` non-empty), `unclosedMathDuringStreamingShowsPlaceholder`, `selectableText` (the view tree applies `.textSelection(.enabled)`), perf: 2,000 tokens at 20/s simulated (100 ms steps, accumulated text) → main-thread time per update under 8 ms p95 (`OSSignposter` interval + `ContinuousClock`).
- [ ] **Step 2–5:** fail → implement → pass → commit `feat(ui): native RichMarkdownView with live LaTeX via SwiftMath`.

---

### Task 15: Code blocks+

**Files:**
- Create: `RichMarkdown/SyntaxHighlighter.swift`, `RichMarkdown/CodeBlockView.swift`, tests `SyntaxHighlighterTests.swift`

**Interfaces:** `SyntaxHighlighter.highlight(_ code: String, language: String) -> AttributedString` (keywords, strings, numbers, comments for swift, python, js/ts, json, bash/sh/zsh, rust, go, c-family; unknown → plain; tokens colored with `Theme` code tokens, adding `Theme` tokens only via T00-owned names if missing → stub + request); `CodeBlockView(language:code:closed:)` with Copy (pasteboard) and, for shell languages, **Run** → `RunStore.shared.startRun(task: "Run this command in the shell and report what it printed:\n```\(lang)\n\(code)\n```")` so it goes through the shell tool's normal rules (and the VM lane when the backend marks it `vm`).

- [ ] Steps: tests `keywordsStringsCommentsColored`, `unknownLanguageIsPlain`, `runOffersOnlyForShellLanguages`, `runStartsARunWithTheCommandVerbatim` → implement → pass → commit `feat(ui): highlighted code blocks with Copy and Run`.

---

### Task 16: Mermaid flowcharts (time-box 90 min; else skip with a note)

**Files:** `RichMarkdown/MermaidFlowchart.swift` (parser + layered layout), `RichMarkdown/MermaidView.swift`, tests `MermaidFlowchartTests.swift`

**Interfaces:** `MermaidFlowchart.parse(_:) -> MermaidGraph?` for `graph|flowchart TD|TB|LR|RL|BT`, nodes `A`, `A[x]`, `A(x)`, `A{x}`, `A((x))`, edges `-->`, `---`, `-.->`, `==>`, labels `-->|x|` and `-- x -->`, `;`/newline separated; anything else → nil (rendered as a code block). `MermaidLayout.layout(_:) -> MermaidPlacement` (longest-path layers, barycenter ordering, 2 sweeps); `MermaidView` draws with `Canvas` + `Text` nodes, Theme colors.

- [ ] Steps: tests `parsesNodesEdgesAndLabels`, `unsupportedDiagramReturnsNil`, `layoutPutsEdgesDownwardForTD`, `cyclesDoNotHang` → implement → pass → commit `feat(ui): native Mermaid flowcharts in rich Markdown`.

---

### Task 17: Copy as…

**Files:** `RichMarkdown/RichMarkdownExport.swift`, tests `RichMarkdownExportTests.swift`

**Interfaces:** `RichMarkdownExport.markdown(_ source: String) -> String` (verbatim); `.plainText(_ blocks: [RichBlock]) -> String` (markup stripped, math as its TeX source, tables tab-separated); `.latex(_ blocks:) -> String` (`\section`/`\subsection`, `\textbf`, `\emph`, `\texttt`, `itemize`/`enumerate`, `quote`, `verbatim`, `tabular`, inline `$…$`, display `\[…\]`, LaTeX specials escaped in text). A "Copy as" `Menu` (Markdown, LaTeX, Plain Text) on the response bubble.

- [ ] Steps: tests `latexEscapesSpecials`, `latexKeepsMath`, `plainTextStripsMarkup`, `tablesExport` → implement → pass → commit `feat(ui): Copy as Markdown, LaTeX or plain text`.

---

### Task 18: Adopt `RichMarkdownView` in chat, notes and documents

**Files:** Modify `ui/AIAgentUI/Views/Components/ResponseBubble.swift` (render assistant text through `RichMarkdownView(text:isStreaming:)`; keep its existing streaming animation and context menu, add Copy as), `ui/AIAgentUI/Views/Components/NoteMarkdownRenderer.swift` (paragraph/table/code paths use `RichMarkdownView(style: .note)` for text with math or code fences; notes' own block types untouched), `ui/AIAgentUI/Views/DocumentViewer/DocumentChatOverlay.swift` (answers use `style: .document`; page-link citations stay as today). Tests: existing ResponseBubble/Notes/DocumentViewer tests stay green; add `ResponseBubbleRendersMathTests.responseWithMathUsesRichMarkdown`.

- [ ] Steps: failing test → adopt → full `swift test` → commit `feat(ui): chat, notes and documents render rich Markdown with live math`.

---

### Task 19: Docs, status, verification, merge

- [ ] `CLAUDE.md`: append a short "Runs" bullet under Security Invariants (runs reuse every prompt rule; owner text hashed in audit; rate buckets for `run.*`) and the RichMarkdown note under Frontend. `docs/runs-protocol.md`: reconcile with the shipped code (doc-sync tests green). Session brief status table: Session 1 → done, with deviations (rewind scope, renderer choice, Mermaid result).
- [ ] Full verification in the worktree, then the merge-lock sequence in `2026-10-26-parallel-sessions.md` §3 with the full suites on `main` (Python, ruff, mypy, swift build, swift test, `frontend --assemble-only`).
- [ ] Message Sessions 2–4 that the engine and Swift models are on `main`.
