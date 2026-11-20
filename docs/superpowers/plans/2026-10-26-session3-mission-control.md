# Session 3: Adaptive Workspace, Mission Control, Best-of-N — Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Give every run a task-aware layout (with pin, undo and per-workspace memory), one live mission-control overview with a daily spend cap, run reports and run comparison, and Best-of-N runs whose winner alone acts.

**Architecture:** Backend engines live in `agent_host/core/{workspace,mission,orchestration}/` and read runs only through Session 1's `RunManagerPort` (`watch_all`, `list`, `get`, `start`, `stop`). The spend cap hooks the one place every model call already passes through (`contracts/types/usage.py`) plus a pre-call guard in `gemini_client.py`. UI-only IPC (`layout.*`, `mission.*`, `spend.*`, `bestof.*`, `run.compare`, `run.report`) is documented in `docs/mission-protocol.md`, with fixtures the Swift models decode. Swift ships models, a client, focus-mode state and a PDF renderer in `ui/AIAgentUI/Mission/`; Session 4 builds the views.

**Tech Stack:** Python 3.13 (stdlib `difflib`, `json`, `asyncio`), pytest + pytest-asyncio; Swift 6 / SwiftUI, swift-testing, CoreText/PDFKit.

**Spec:** `docs/superpowers/plans/2026-10-26-power-features-sessions.md` §Session 3, `docs/superpowers/plans/2026-10-26-parallel-sessions.md` (lanes and merging), `docs/runs-protocol.md` (Session 1 contracts this builds on), `CLAUDE.md`.

## Owner decisions (2026-10-26, binding)

| Topic | Decision |
|---|---|
| Adaptive workspace | Task-aware layouts: the app picks a layout per task type and animates into it. Pin or undo per run. Extras: remember per workspace, signature motion (stable panel ids; Session 4 draws), focus mode (**⌘⇧F** toggles). Agent-built panels (`panel.show`) were **not** picked. |
| Mission control | Live overview: every run's step, tokens and cost, files changed, approvals waiting, Stop and Steer (Session 1's `run.stop`/`run.steer`). Extras: daily spend limit, export run report (Markdown or PDF), compare two runs. Replay & checkpoints and the memory inspector were **not** picked. |
| Orchestration | Best-of-N only (Lead + workers not picked: no `delegate`/`collect`). |
| Best-of-N landing | Variants run write-free (Plan-mode rules). Picking one stops the rest; the winner acts under normal approval cards. VM clone-and-land later replaces only the lander. |
| Variant differences | Different approaches by default: Direct, Thorough, Cautious, Inventive (same model). Per-variant models are allowed. |
| Spend limit default | Off (unset, not $0) until the owner sets one. |
| Raising the limit | Raising or clearing needs owner authentication (Touch ID); lowering or setting one when none exists is instant. |
| At the cap | New runs are refused, and working runs stop at their next model call (`needs_you` "Daily limit reached", via Session 1's engine). |
| Done runs (Session 4) | Stay on the board forever: `mission.snapshot` pages ended runs with a count and cursor, never drops them silently. |
| Workspaces (Session 4) | `workspace_id` is `"general"` or a slug of the granted folder's name; layouts are remembered per `workspace_id`. |

## Global Constraints

- Python 3.13, ruff line length 100, `mypy agent_host` clean. Domain values are `@dataclass(frozen=True)`.
- Rings: `contracts` imports nothing outward; `core` imports only `contracts` (and other `core`); adapters wrap infrastructure errors in `AdapterError`. Composition only in `agent_host/composition.py` + `agent_host/main.py`.
- Run types come only from `agent_host/contracts/types/runs.py` / `contracts/ports/runs.py` (Session 1). Never redefine them.
- Lanes (parallel-sessions §1): mine are `contracts/types/{workspace_layout,mission}.py`, `contracts/ports/{spend,layout,variant_lander}.py`, `core/{workspace,mission,orchestration}/`, `core/use_cases/mission_handlers.py`, `adapters/storage/{spend_store,layout_store}.py`, `adapters/llm/layout_hint.py`, `docs/mission-protocol.md`, `tests/fixtures/mission/`, `ui/AIAgentUI/Mission/`. Shared hot files (`main.py`, `system_prompt.py`, `composition.py`, `ipc_messages.py`, `ipc_errors.py`, `docs/redesign-protocol.md`, `tests/regression/test_ui_only_methods_unreachable.py`, `CLAUDE.md`, `gemini_client.py`, `core/handlers/infrastructure.py`, `core/orchestrator.py`): small appended blocks only.
- Wire conventions (redesign-protocol §0): results are `{"content": <JSON string>}`; times are `*_ms` ints; errors carry `data.reason`; mutating methods validate → audit → commit → reply → broadcast; audit holds ids, enums, counts, digests (`sha256:` + 32 hex) only, never task, answer or step text.
- Events (A-18): broadcast payloads hold ids, enums and numbers only. Text (tasks, steps, answers, paths) travels only in RPC results.
- Panels are a fixed allowlist of native components (`PanelKind`); the engine sends data, never code or HTML.
- Every new method is UI-only (D-21): listed in `UI_ONLY_METHODS` and redesign-protocol §6, no schema, no model function, no `system_prompt.py` text. No new model tools, so no routing entry.
- Swift: Theme tokens only, SF Symbols only, light primary + dark, Reduce Motion respected; `StrictConcurrency=complete`.
- Test runner from the worktree: `PY="/Users/muhammadabdullah/Developer/Personal AI Agent/.venv/bin/python"; "$PY" -m pytest <files> -q -p no:cacheprovider --no-cov`.
- Commits: conventional prefix + `Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>`.

## Review Focus

1. **Spend accounting from worker threads and unknown models.** `report_model_usage` runs on any thread; an unknown or renamed model must still count (conservatively), never as $0. Tests in Task 2 and Task 3.
2. **Day rollover while runs are live.** Spend recorded at 23:59:59 and 00:00:01 lands on different days; a cap reached yesterday doesn't block today. Test in Task 3.
3. **A broken or hostile store file.** Corrupt, oversized or wrong-typed `spend.json`/`layouts.json` must not crash startup or silently lift a cap; spend resets with `reset: true` and the limit survives when readable. Tests in Tasks 3 and 6.
4. **Layout flapping.** One stray `browse_web` call in a code run must not flip the layout; a pinned layout never moves. Test in Task 5.
5. **Best-of-N races.** Choosing twice, choosing a failed variant, or a variant ending mid-choose must land exactly one winner and stop every other variant first. Tests in Task 10.

---

### Task 1: Contracts — layout and mission value types

**Files:**
- Create: `agent_host/contracts/types/workspace_layout.py`, `agent_host/contracts/types/mission.py`
- Test: `tests/unit/test_workspace_layout_contracts.py`, `tests/unit/test_mission_contracts.py`

**Interfaces:**
- Consumes: `RunId`, `RunState` (`contracts/types/runs.py`).
- Produces:
  - `LayoutIntent(StrEnum)`: `code research document data computer chat`.
  - `PanelKind(StrEnum)`: `timeline terminal diff sources document notes table chart checklist screen`.
  - `PanelRole(StrEnum)`: `primary side`.
  - `LayoutReason(StrEnum)`: `classified hint remembered pinned owner undone default`.
  - `PanelSpec(id: str, kind: PanelKind, role: PanelRole)`; `panel_id(run_id: str, kind: PanelKind) -> str` = `f"{run_id}.{kind}"`.
  - `LAYOUT_PANELS: Mapping[LayoutIntent, tuple[tuple[PanelKind, PanelRole], ...]]` (read-only), exactly:
    `chat`: timeline/primary · `code`: timeline/primary, terminal/side, diff/side · `research`: timeline/primary, sources/side, notes/side · `document`: document/primary, timeline/side · `data`: table/primary, chart/side, timeline/side · `computer`: screen/primary, checklist/side, timeline/side.
  - `RunLayout(run_id, intent, panels: tuple[PanelSpec, ...], reason: LayoutReason, pinned: bool, layout_seq: int, can_undo: bool)` with `to_wire()`; `layout_for(run_id, intent, *, reason, pinned, layout_seq, can_undo) -> RunLayout`.
  - `mission.py`: `SpendStatus(day: str, spent_usd: float, limit_usd: float | None, blocked: bool, estimated: bool, reset: bool)`; `SpendCheck(allowed: bool, status: SpendStatus)`; `MissionRow(run_id, task, state: RunState, step, step_index, started_ms, ended_ms, tokens, cost_usd, files_touched, approvals_waiting, workspace_id, background, intent: LayoutIntent | None, group_id: str | None, variant: str | None)`; `MissionTotals(live, working, needs_you, queued, paused, ended, tokens, cost_usd, approvals_waiting, files_touched)`; `MissionSnapshot(version, at_ms, live: tuple[MissionRow,...], ended: tuple[MissionRow,...], ended_total: int, ended_cursor: str | None, totals, spend)`; `Approach(StrEnum)`: `direct thorough cautious inventive`; `BestOfState(StrEnum)`: `running comparing chosen cancelled`; `BestOfVariant(run_id, letter, approach, model)`; `BestOfGroup(group_id, task, workspace_id, mode, state, variants, chosen_run_id, follow_up_run_id, created_ms)`; `LandResult(kind: Literal["awaiting_approval","follow_up","landed"], run_id)`; `ComparedRun(run_id, task, state, model, tokens, cost_usd, duration_ms, files_touched, approvals, steps, answer)`; `DiffLine(op: Literal["same","added","removed"], text)`; `RunComparison(a, b, answer_diff, answer_diff_truncated, files_only_a, files_only_b, files_both, files_known: bool)`. Every type has `to_wire()`; floats rounded to 6 places.

- [x] **Step 1: Write the failing tests**

```python
def test_every_layout_uses_only_allowlisted_panels_and_has_timeline():
    for intent, panels in LAYOUT_PANELS.items():
        kinds = [kind for kind, _ in panels]
        assert PanelKind.TIMELINE in kinds
        assert sum(role is PanelRole.PRIMARY for _, role in panels) == 1
        assert len(set(kinds)) == len(kinds)
    assert set(LAYOUT_PANELS) == set(LayoutIntent)

def test_panel_ids_stable_per_run_and_kind_across_layouts():
    rid = "run-" + "a" * 32
    code = layout_for(rid, LayoutIntent.CODE, reason=LayoutReason.CLASSIFIED, pinned=False,
                      layout_seq=1, can_undo=False)
    doc = layout_for(rid, LayoutIntent.DOCUMENT, reason=LayoutReason.CLASSIFIED, pinned=False,
                     layout_seq=2, can_undo=True)
    ids = {p.kind: p.id for p in code.panels} | {p.kind: p.id for p in doc.panels}
    assert ids[PanelKind.TIMELINE] == f"{rid}.timeline"

def test_run_layout_wire_is_ids_and_enums_only():
    wire = layout_for(...).to_wire()
    assert set(wire) == {"run_id", "intent", "panels", "reason", "pinned", "layout_seq", "can_undo"}
    assert wire["panels"][0] == {"id": f"{rid}.timeline", "kind": "timeline", "role": "primary"}
```

`test_mission_contracts.py`: `test_snapshot_wire_round_numbers_and_shapes` (cost rounded to 6 places, `state` is the enum value, `ended_cursor` null when no more), `test_spend_status_blocked_requires_limit` (`blocked=True` with `limit_usd=None` raises `ValueError`), `test_frozen` (assigning a field raises `FrozenInstanceError`).

- [x] **Step 2: Run, expect `ModuleNotFoundError`.** `"$PY" -m pytest tests/unit/test_workspace_layout_contracts.py tests/unit/test_mission_contracts.py -q -p no:cacheprovider --no-cov`
- [x] **Step 3: Implement both modules** (stdlib only, `MappingProxyType` for the table).
- [x] **Step 4: Run, expect PASS; also `tests/unit/test_architecture_rules.py`.**
- [x] **Step 5: Commit** `feat(mission): layout and mission contracts`

### Task 2: Model price table and usage observers

**Files:**
- Create: `agent_host/core/mission/__init__.py`, `agent_host/core/mission/pricing.py`
- Modify: `agent_host/contracts/types/usage.py` (append observers)
- Test: `tests/unit/test_mission_pricing.py`, `tests/unit/test_usage_observers.py`

**Interfaces:**
- Produces:
  - `PRICES_AS_OF: Final = "2026-10-26"`; `ModelPrice(prefix, input_per_m, output_per_m, long_input_per_m, long_output_per_m, long_threshold: int | None)`.
  - `call_cost(call: ModelCallUsage) -> CallCost(usd: float, estimated: bool)`. Longest-prefix match on the lowercased model id with any `models/` prefix stripped. Thinking tokens bill at the output rate. The long rate applies when `prompt_tokens > long_threshold`. Unknown model → the most expensive row's rates, `estimated=True`. Any `None` counter → treated as 0, `estimated=True`.
  - Table (USD per 1M tokens, in / out, long in / long out above 200,000 prompt tokens): `gemini-3.1-pro` 2.00/12.00/4.00/18.00 · `gemini-3-pro` 2.00/12.00/4.00/18.00 · `gemini-3.5-flash` 1.50/9.00 · `gemini-3-flash` 0.50/3.00 · `gemini-3.1-flash-lite` 0.25/1.50 · `gemini-2.5-pro` 1.25/10.00/2.50/15.00 · `gemini-2.5-flash-lite` 0.10/0.40 · `gemini-2.5-flash` 0.30/2.50.
  - `usage.py`: `add_usage_observer(fn: Callable[[ModelCallUsage], None]) -> None`, `remove_usage_observer(fn) -> None`; `report_model_usage` calls the bound sink, then every observer, each in its own `try` (a raising observer is logged by type name only).

- [x] **Step 1: Failing tests**

```python
def test_flash_lite_not_billed_as_flash():
    c = call_cost(ModelCallUsage("gemini-2.5-flash-lite", 1_000_000, 1_000_000, 0))
    assert c == CallCost(0.50, False)

def test_pro_long_context_and_thinking_at_output_rate():
    c = call_cost(ModelCallUsage("models/gemini-2.5-pro", 300_000, 10_000, 5_000))
    assert c.usd == pytest.approx(300_000 * 2.50e-6 + 15_000 * 15.00e-6)

def test_unknown_model_counts_conservatively():
    c = call_cost(ModelCallUsage("gemini-9-ultra", 1_000_000, 0, 0))
    assert c.estimated and c.usd == pytest.approx(4.00)   # highest long-input rate

def test_unreported_counts_are_estimated_not_free():
    assert call_cost(ModelCallUsage("gemini-2.5-flash", None, 10, None)).estimated
```

`test_usage_observers.py`: `test_observer_sees_calls_without_a_bound_sink`, `test_raising_observer_does_not_break_sink_or_others`, `test_remove_observer_stops_delivery`, `test_observer_called_from_worker_thread` (`asyncio.to_thread(report_model_usage, call)`).

- [x] **Step 2: Run, expect failures.**
- [x] **Step 3: Implement.** The observer list is a module-level tuple swapped under a lock (copy-on-write, so reads are lock-free on any thread).
- [x] **Step 4: Run both files plus `tests/unit/test_desktop_usage.py`; expect PASS.**
- [x] **Step 5: Commit** `feat(mission): model price table and usage observers`

### Task 3: Spend ledger, store and model-call guard

**Files:**
- Create: `agent_host/contracts/ports/spend.py`, `agent_host/core/mission/spend.py`, `agent_host/adapters/storage/spend_store.py`
- Modify: `agent_host/contracts/types/errors.py` (append `SpendLimitReachedError`), `agent_host/contracts/types/usage.py` (append guard hook)
- Test: `tests/unit/test_spend_ledger.py`, `tests/unit/test_spend_store.py`

**Interfaces:**
- Produces:
  - `contracts/ports/spend.py`: `SpendState(day: str, spent_usd: float, estimated: bool, limit_usd: float | None)`; `SpendStorePort.load() -> SpendState | None` (raises `AdapterError` on corrupt data) / `save(state) -> None`; `SpendGatePort.check() -> SpendCheck` (Session 1's engine calls it before each model call).
  - `errors.py`: `SpendLimitReachedError(RuntimeError)` with `spent_usd`, `limit_usd`.
  - `usage.py`: `install_model_call_guard(fn: Callable[[], None] | None)`, `check_model_call() -> None` (calls the guard; the guard raises `SpendLimitReachedError`).
  - `SpendLedger(store: SpendStorePort, clock: Clock, *, local_day: Callable[[int], str] = local_day_of)`: `record(call: ModelCallUsage) -> None` (usage observer; thread-safe; memory only, marks dirty), `status() -> SpendStatus`, `check() -> SpendCheck`, `guard() -> None` (raises when blocked), `set_limit(limit_usd: float | None) -> SpendStatus`, `is_loosening(limit_usd: float | None) -> bool`, `async flush() -> None`, `async start()` (loads; then a 2 s flush loop), `async stop()` (final flush), `on_change(cb: Callable[[SpendStatus], None])`.
  - Limits: `MIN_LIMIT_USD = 0.01`, `MAX_LIMIT_USD = 10_000.0`; `blocked = limit is not None and spent >= limit`.
  - `JsonSpendStore(path: Path)`: file `config.memory_root.parent / "mission" / "spend.json"`, `{"version": 1, "day", "spent_usd", "estimated", "limit_usd"}`, atomic write (temp + `os.replace`), mode 0600, parent 0700, refuses files > 64 KiB or non-regular files.

- [x] **Step 1: Failing tests** (fake clock + in-memory store):

```python
def test_spend_limit_blocks_new_runs():
    ledger = make_ledger(limit=1.00)
    ledger.record(ModelCallUsage("gemini-2.5-pro", 400_000, 50_000, 0))   # $1.50
    check = ledger.check()
    assert not check.allowed and check.status.blocked
    with pytest.raises(SpendLimitReachedError):
        ledger.guard()

def test_no_limit_never_blocks(): ...
def test_spend_rolls_over_at_local_midnight(): ...        # 23:59:59 vs 00:00:01 local
def test_lowering_is_not_loosening_and_raising_unblocks():
    assert not ledger.is_loosening(0.5) and ledger.is_loosening(5.0) and ledger.is_loosening(None)
    ledger.set_limit(5.0); assert ledger.check().allowed
def test_setting_first_limit_is_not_loosening(): ...      # None -> 2.0 is tightening
def test_limit_bounds_rejected(): ...                     # 0, -1, 1e9, nan, True -> ValueError
def test_corrupt_store_resets_spend_but_flags_it(): ...   # load raises AdapterError -> spent 0, reset=True
def test_unknown_model_marks_status_estimated(): ...
def test_on_change_fires_once_per_flush_window(): ...
```

`test_spend_store.py`: `test_round_trip_atomic_and_private_mode` (0600), `test_wrong_types_raise_adapter_error`, `test_oversized_file_refused`, `test_symlink_refused`.

- [x] **Step 2: Run, expect failures.**
- [x] **Step 3: Implement.** On a corrupt store, move the file aside as `spend.json.corrupt` and start at 0 with `reset=True`. A readable limit is always kept.
- [x] **Step 4: Run, expect PASS.**
- [x] **Step 5: Commit** `feat(mission): daily spend ledger with a model-call guard`

### Task 4: Enforce the cap: prompts, model calls, error reason

**Files:**
- Modify: `agent_host/contracts/types/ipc_errors.py` (append `"spend_limit_reached"` to `ErrorReason`), `agent_host/gemini_client.py` (call `check_model_call()` first in `_aio_generate_with_retry`, `_execute_stream` and the sync generate path), `agent_host/core/orchestrator.py` (one `except SpendLimitReachedError` branch before `except GeminiAPIError`), `agent_host/core/handlers/infrastructure.py` (`handle_prompt` refuses when the injected `spend_gate` says no), `docs/redesign-protocol.md` §2 (reason row + `data` fields + example)
- Test: `tests/unit/test_spend_enforcement.py`

**Interfaces:**
- Consumes: `SpendGatePort`, `SpendLimitReachedError`, `check_model_call`.
- Produces: error `{"reason": "spend_limit_reached", "spent_usd": float, "limit_usd": float}` (code -32600), message `"Today's spend limit ($X.XX) is reached. Raise it to continue."`. `InfrastructureHandlers` gains keyword `spend_gate: SpendGatePort | None = None`.

- [x] **Step 1: Failing tests:** `test_prompt_refused_with_reason_when_over_limit` (fake client; no admission counted), `test_gemini_client_checks_guard_before_sdk_call` (guard raises → fake SDK never called, for the aio, stream and sync paths), `test_orchestrator_maps_spend_error_to_reason` (process a prompt whose model raises `SpendLimitReachedError` → `send_request_error` gets `data.reason == "spend_limit_reached"`), `test_guard_unset_is_noop`.
- [x] **Step 2: Run, expect failures.**
- [x] **Step 3: Implement** the three small edits. `send_request_error` gets `data={"reason": ..., "spent_usd": ..., "limit_usd": ...}`.
- [x] **Step 4: Run plus `tests/unit/test_redesign_protocol_doc.py tests/unit/test_gemini_*.py`; expect PASS.**
- [x] **Step 5: Commit** `feat(mission): the daily cap refuses new prompts and stops model calls`

### Task 5: Task classifier and layout hysteresis

**Files:**
- Create: `agent_host/core/workspace/__init__.py`, `agent_host/core/workspace/classifier.py`, `agent_host/core/workspace/tracker.py`
- Test: `tests/unit/test_layout_classifier.py`, `tests/unit/test_layout_tracker.py`

**Interfaces:**
- Consumes: `RunEvent`, `RunEventKind.TOOL` payload `{name, status, summary}`, `LayoutIntent`.
- Produces:
  - `Signal(intent: LayoutIntent, weight: int)`; `signals_from_tool(name: str, summary: str) -> tuple[Signal, ...]`; `signals_from_task(task: str, mode: ExecutionMode) -> tuple[Signal, ...]`; `classify(signals) -> LayoutIntent | None` (best total ≥ 2 and ahead of the runner-up by ≥ 1; else `None`).
  - Tool rules: `computer_use`/`read_screen` → computer 3; `browse_web` → research 2; `read_document` → document 2; `shell` → code 2 when the summary matches `\b(git|diff|patch|pytest|swift|cargo|npm|pnpm|make|xcodebuild|tsc|go|mvn|gradle)\b`, data 2 on `\b(pandas|duckdb|sqlite3|csvkit|jq)\b`, else code 1; `files`/`read_file` → by extension; `notes` → research 1.
  - Extensions: code `.py .swift .js .ts .tsx .jsx .go .rs .java .kt .c .cc .cpp .h .m .rb .php .sh .toml .yaml .yml` → 2; document `.pdf .docx .doc .pages .rtf .epub .key .pptx` → 2, `.md .txt` → 1; data `.csv .tsv .xlsx .xls .numbers .parquet .sqlite .db .json` → 2.
  - Task keyword rules weigh 1 each (case-insensitive word match): code `bug fix refactor compile build test function repo commit code`, research `research compare find look up sources latest news`, document `pdf document report essay contract summarise summarize`, data `csv spreadsheet chart plot table dataset average`, computer `click "open the app" "fill in" "fill out" "on screen" safari finder`.
  - `LayoutTracker(run_id: RunId, initial: RunLayout)`: `observe(intent: LayoutIntent | None) -> RunLayout | None` (switches only after **2 consecutive** non-null signals for the same new intent; `None` is ignored; a different intent restarts the streak; never while pinned), `pin() -> RunLayout`, `unpin() -> RunLayout`, `undo() -> RunLayout | None` (back to the previous layout, pinned, reason `undone`; `None` when there's nothing to undo), `choose(intent) -> RunLayout` (owner pick: pinned, reason `owner`), `current: RunLayout`. Every change bumps `layout_seq`.

- [x] **Step 1: Failing tests**

```python
def test_classifier_rules_pick_code_for_diff_heavy_runs():
    sigs = (signals_from_tool("shell", "Ran git diff --stat")
            + signals_from_tool("shell", "Ran pytest -q")
            + signals_from_tool("files", "Read src/app.py"))
    assert classify(sigs) is LayoutIntent.CODE

def test_layout_intent_stable_across_steps():
    t = LayoutTracker(RID, chat_layout())
    assert t.observe(LayoutIntent.CODE) is None                 # 1st signal: no switch
    assert t.observe(None) is None                              # silence keeps the streak
    assert t.observe(LayoutIntent.CODE).intent is LayoutIntent.CODE
    assert t.observe(LayoutIntent.RESEARCH) is None             # one stray call
    assert t.observe(LayoutIntent.CODE) is None                 # streak broken, still code
```

Also: `test_computer_tools_win_outright`, `test_inconclusive_returns_none` (one weight-1 signal), `test_task_keywords_alone_can_decide` (`"Plot the CSV averages"` → data), `test_pin_freezes_layout`, `test_undo_restores_previous_and_pins`, `test_undo_with_no_history_returns_none`, `test_choose_pins_owner_intent`, `test_layout_seq_increments_on_every_change`.

- [x] **Step 2: Run, expect failures.** — [ ] **Step 3: Implement.** — [ ] **Step 4: PASS.**
- [x] **Step 5: Commit** `feat(workspace): task classifier and layout hysteresis`

### Task 6: Layout service, workspace memory and model hint

**Files:**
- Create: `agent_host/contracts/ports/layout.py`, `agent_host/core/workspace/service.py`, `agent_host/adapters/storage/layout_store.py`, `agent_host/adapters/llm/layout_hint.py`
- Modify: `agent_host/gemini_client.py` (append public `async classify_text(...)`), `agent_host/contracts/types/ipc_messages.py` (add `"run"` to `BROADCAST_DOMAINS` only if Session 1 hasn't)
- Test: `tests/unit/test_layout_service.py`, `tests/unit/test_layout_store.py`, `tests/unit/test_layout_hint.py`

**Interfaces:**
- Produces:
  - Ports: `LayoutMemoryPort.recall(workspace_id: str) -> LayoutIntent | None` / `remember(workspace_id: str, intent: LayoutIntent) -> None`; `LayoutHintPort.hint(task: str) -> Awaitable[LayoutIntent | None]` (never raises).
  - `LayoutService(runs: RunManagerPort, memory: LayoutMemoryPort, hint: LayoutHintPort | None, publish: Callable[[RunLayout], Awaitable[None]])`: `async on_event(event: RunEvent)`, `async run(stop: asyncio.Event)` (consumes `runs.watch_all()`), `get(run_id) -> RunLayout` (raises `RunNotFoundError`), `async pin/unpin/undo(run_id) -> RunLayout`, `async choose(run_id, intent) -> RunLayout`. The first event of an unknown run creates its tracker from: remembered intent (reason `remembered`) → task rules (`classified`) → hint (`hint`, at most one call per run, 2.0 s timeout) → `chat` (`default`). TOOL events feed `observe`. FINISHED (or a terminal STATE) remembers the final intent for the run's `workspace_id`; the tracker is kept 10 min and then dropped. At most 256 trackers (oldest ended dropped first). `pin`/`choose`/`undo` also remember.
  - Publish: lifecycle envelope, envelope `id` = run id, `domain: "run"`, `action: "layout"`, payload `RunLayout.to_wire()`. `layout_seq` is the layout's own counter, separate from the run's `seq`.
  - `JsonLayoutStore(path)`: `memory_root.parent / "mission" / "layouts.json"`, `{"version": 1, "workspaces": {id: {"intent", "at_ms"}}}`, LRU cap 500, same file hygiene as Task 3; a corrupt file is moved aside and memory starts empty.
  - `GeminiLayoutHint(client, model: str = "gemini-2.5-flash-lite")`: one call with a fixed instruction, the task truncated to 2,000 chars, and the reply constrained to the six intent names. Any error or other output → `None`. The call goes through `GeminiClient.classify_text`, so the spend guard and usage observers apply.

- [x] **Step 1: Failing tests** (fake `RunManagerPort` yielding scripted events; fake memory; fake hint):
  `test_remembered_layout_used_for_next_run_in_workspace`, `test_hint_used_only_when_rules_inconclusive` (task "Plot the CSV" → no hint call), `test_hint_failure_falls_back_to_chat`, `test_tool_events_switch_after_two_signals_and_publish_once`, `test_pinned_run_ignores_tools`, `test_layout_event_payload_ids_and_enums_only` (every value is a str in the enum/id vocabulary, a bool or an int), `test_tracker_cap_evicts_oldest_ended`, `test_get_unknown_run_raises`; store tests as in Task 3; `test_hint_rejects_non_enum_reply`.
- [x] **Step 2: fail** — [ ] **Step 3: implement** — [ ] **Step 4: PASS**
- [x] **Step 5: Commit** `feat(workspace): layout service with per-workspace memory and a model hint`

### Task 7: Run facts book

**Files:**
- Create: `agent_host/core/mission/facts.py`
- Test: `tests/unit/test_run_facts.py`

**Interfaces:**
- Produces: `RunFacts(run_id, answer: str, answer_truncated: bool, steps: tuple[str, ...], tools: Mapping[str, int], approvals: int, approvals_denied: int, finished_outcome: str | None)`; `RunFactsBook(*, max_ended: int = 200, max_answer_chars: int = 64_000, max_steps: int = 200)`: `on_event(event: RunEvent)`, `get(run_id) -> RunFacts | None`. TEXT deltas append to the answer. A STATUS after TEXT starts a new answer segment, and the last segment wins (the final answer). TOOL `summary` values append to the steps. APPROVAL/APPROVAL_RESOLVED count. FINISHED sets the outcome. Ended runs evict oldest-first past `max_ended`.

- [x] Steps 1–5 as above. Tests: `test_final_answer_is_last_text_segment`, `test_caps_truncate_and_flag`, `test_eviction_keeps_live_runs`, `test_denied_approvals_counted`. Commit `feat(mission): per-run facts from run events`.

### Task 8: Mission control snapshot and change events

**Files:**
- Create: `agent_host/core/mission/service.py`
- Modify: `agent_host/contracts/types/ipc_messages.py` (add `"mission"` to `BROADCAST_DOMAINS`)
- Test: `tests/unit/test_mission_service.py`

**Interfaces:**
- Consumes: `RunManagerPort.list()`, `SpendLedger.status()`, `LayoutService.get`, `BestOfN.group_of(run_id)` (Task 10; optional).
- Produces: `MissionControl(runs, spend, clock, *, layouts=None, groups=None, broadcast: Callable[[str, str, dict], Awaitable[int]])`: `snapshot(*, ended_limit: int = 50, ended_cursor: str | None = None) -> MissionSnapshot`, `async on_event(event)`, `on_spend(status)`, `async run(stop)`. Live rows are all non-terminal runs, ordered `needs_you`, `working`, `paused`, `queued`, then `started_ms` ascending. Ended rows go newest `ended_ms` first, paged; the cursor is an opaque `f"{ended_ms}:{run_id}"` string. `ended_total` counts every ended run the run manager lists. `ended_limit` is 1..200. Totals are over every listed run. `version` increments on each change. Change events are coalesced to at most one per 500 ms: `broadcast("mission", "changed", {"version", "totals": totals.to_wire(), "spend": {"spent_usd", "limit_usd", "blocked"}})`, numbers only.

- [x] **Step 1: Failing tests:** `test_mission_snapshot_aggregates_runs` (3 fake snapshots: working 1,200 tokens $0.01; needs_you 2 approvals; done 3 files → totals and spend embedded), `test_live_rows_order_needs_you_first`, `test_ended_rows_page_with_count_and_cursor_never_dropped` (120 ended runs → 50 + cursor; following the cursor yields all 120 exactly once), `test_mission_changed_is_coalesced` (10 events inside 500 ms → 1 broadcast), `test_mission_event_has_numbers_only`, `test_rows_carry_intent_and_group`.
- [x] Steps 2–5. Commit `feat(mission): live overview snapshot with paged ended runs`.

### Task 9: Run report and run comparison

**Files:**
- Create: `agent_host/core/mission/report.py`, `agent_host/core/mission/compare.py`
- Test: `tests/unit/test_run_report.py`, `tests/unit/test_run_compare.py`

**Interfaces:**
- Consumes: `RunSnapshot`, `RunFacts`, an optional `receipt_paths: Callable[[str], Awaitable[tuple[str, ...] | None]]` (task id → changed paths when the task journal is wired; `None` otherwise).
- Produces:
  - `render_report(snapshot, facts, *, paths: tuple[str, ...] | None, now_ms: int) -> RunReportDoc(title, filename, markdown)`. Sections in order: `# <title>`, a summary table (State, Started, Duration, Model, Tokens, Cost (≈ when estimated), Files changed, Approvals), `## Steps` (numbered), `## Files changed` (when known), `## Result` (the answer). `md_inline(text)` escapes `\ ` `` ` `` `* _ [ ] # | < >` in table cells, titles and steps. The answer keeps its Markdown, but `<` becomes `&lt;` (no raw HTML). `filename` = `"Run report - " + title` with only `[A-Za-z0-9 ._-]` kept, ≤ 80 chars, + `.md`.
  - `compare_runs(a: tuple[RunSnapshot, RunFacts | None, tuple[str,...] | None], b: ...) -> RunComparison`: line diff of the two answers (`difflib.SequenceMatcher`, `autojunk=False`); each side is capped to 2,000 lines and the diff to 600 lines (`answer_diff_truncated`); file sets when both sides are known (`files_known`); metrics come from the snapshots.

- [x] Tests: `test_report_markdown_has_sections_and_escapes_untrusted_text` (step `"| # <b>"` is escaped; answer `<script>` → `&lt;script>`), `test_report_marks_estimated_cost`, `test_filename_is_sanitized`, `test_compare_runs_diffs_answers_and_metrics`, `test_compare_caps_large_answers`, `test_compare_files_unknown_when_no_journal`. Commit `feat(mission): Markdown run reports and run comparison`.

### Task 10: Best-of-N with a write-free variant phase

**Files:**
- Create: `agent_host/contracts/ports/variant_lander.py`, `agent_host/core/orchestration/__init__.py`, `agent_host/core/orchestration/best_of_n.py`, `agent_host/core/orchestration/follow_up_lander.py`
- Test: `tests/unit/test_best_of_n.py`

**Interfaces:**
- Consumes: `RunManagerPort.start/stop/get`, `SpendGatePort`, `RunFactsBook`, `compare_runs`.
- Produces:
  - `VariantLanderPort.land(group: BestOfGroup, original: RunSpec, winner: RunSnapshot, answer: str) -> Awaitable[LandResult]`.
  - `BestOfN(runs, spend, lander, facts, clock)`: `async start(spec: RunSpec, n: int, *, approaches: Sequence[Approach] | None = None, models: Sequence[str | None] | None = None, client: object | None = None) -> BestOfGroup` (`2 <= n <= 4`; refuses with `SpendLimitReachedError` when `spend.check()` says no; each variant `RunSpec(task=variant_task(spec.task, letter, approach, n), mode=ExecutionMode.PLAN, model=models[i] or spec.model, workspace_id, skills, budget, deep_think)`; default approaches in order Direct, Thorough, Cautious, Inventive; if a later `start` fails, the earlier variants are stopped and the error re-raised); `get(group_id)`, `list() -> list[BestOfGroup]`, `group_of(run_id) -> tuple[str, str] | None` (group id, label `"B · Thorough"`), `async choose(group_id, run_id) -> BestOfGroup`, `async cancel(group_id) -> BestOfGroup`, `compare(group_id) -> RunComparison` (variant A against each other variant, as a tuple), `state` derived (`running` while any variant is non-terminal and not `needs_you`; else `comparing`).
  - `choose`: the winner must be in the group and `done` or `needs_you` (`ValueError("variant_not_ready")` for `queued`/`working`/`paused`, `ValueError("variant_failed")` for `failed`/`stopped`). Stop every other non-terminal variant (await each), then call `lander.land` once, and record `chosen_run_id`/`follow_up_run_id`. A second `choose` of the same winner returns the stored group without landing again; a different winner raises `ValueError("already_chosen")`. One `asyncio.Lock` per group.
  - `variant_task` appends exactly: `"\n\n[Best-of-{n} variant {letter} · {Approach.title()}] {NOTE[approach]} Propose your result; changes are applied only if the owner picks this variant."` with NOTE: direct `"Take the most direct route to a correct result."`, thorough `"Be thorough: check edge cases and verify the result before you answer."`, cautious `"Be cautious: prefer the smallest, safest change and say what you would leave alone."`, inventive `"Try a different approach from the obvious one and say why it could be better."` The task is cut to fit `MAX_TASK_CHARS`.
  - `FollowUpLander(runs)`: winner `needs_you` → `LandResult("awaiting_approval", winner.id)` (the owner approves its pending plan card); winner `done` → `runs.start(RunSpec(task=FOLLOW_UP.format(...), mode=group.mode, model=winner.spec.model, workspace_id, skills, budget, deep_think))` → `LandResult("follow_up", new_id)`. `FOLLOW_UP = "Carry out this task using the approach from variant {label}. Ask before any change, as usual.\n\nTask:\n{task}\n\nChosen approach:\n{answer}"`, with the answer cut so the whole text fits `MAX_TASK_CHARS`.
  - `group_id` = `"bestof-" + uuid4().hex`; at most 50 groups kept (oldest finished evicted).

- [x] **Step 1: Failing tests:**

```python
async def test_best_of_n_lands_only_the_chosen_variant():
    runs, lander = FakeRuns(), FakeLander()
    bon = BestOfN(runs, OpenSpend(), lander, RunFactsBook(), FakeClock())
    group = await bon.start(spec("Fix the flaky test"), 3)
    a, b, c = (v.run_id for v in group.variants)
    runs.finish(a); runs.finish(b); runs.set_state(c, RunState.WORKING)
    chosen = await bon.choose(group.group_id, b)
    assert lander.landed == [b]
    assert runs.stopped == [c]                      # live losers stopped, before landing
    assert runs.stop_order_before_land(lander)      # stop happened first
    assert chosen.state is BestOfState.CHOSEN
```

Also: `test_variants_are_write_free_plan_mode`, `test_default_approaches_and_letters`, `test_n_outside_2_to_4_rejected`, `test_spend_blocked_refuses_best_of_n` (no run started), `test_partial_start_failure_stops_started_variants`, `test_choose_twice_is_idempotent_and_other_winner_refused`, `test_choose_failed_or_working_variant_refused`, `test_follow_up_lander_needs_you_awaits_approval`, `test_follow_up_lander_done_starts_follow_up_in_owner_mode`, `test_variant_task_fits_max_chars`.
- [x] Steps 2–5. Commit `feat(orchestration): best-of-N with write-free variants and one landing`.

### Task 11: IPC handlers

**Files:**
- Create: `agent_host/core/use_cases/mission_handlers.py`
- Test: `tests/unit/test_mission_handlers.py`

**Interfaces:**
- Consumes: Tasks 3–10, `OwnerAuthVerifier` + `OwnerAuthClaim.from_params`, `reason_error`, `RunManagerPort`, audit logger `log_event(event, data)`.
- Produces: `MissionUseCases(*, spend, owner_auth, audit, runs=None, layouts=None, mission=None, facts=None, best_of=None, receipt_paths=None, clock)` with `handlers() -> dict[str, Handler]`. Methods (the params are the whole contract; unknown params are ignored; ids are validated with `is_run_id` / the `bestof-` pattern):
  - `spend.status{}` → `SpendStatus`; `spend.set_limit{limit_usd: number|null}` → `SpendStatus` (loosening needs `owner_auth.verify("spend.set_limit", params, claim).verified`, else `owner_auth_required`/`owner_auth_invalid`; audit `mission.spend_limit` `{from, to, loosening, **audit_fields}` before commit; a failed audit refuses a loosening with `store_unavailable` and lets a tightening through with `"audit": "store_unavailable"`).
  - `mission.snapshot{ended_limit?, ended_cursor?}` → `MissionSnapshot`.
  - `layout.get{run_id}`, `layout.pin{run_id}`, `layout.unpin{run_id}`, `layout.undo{run_id}` (`not_found` when nothing to undo), `layout.set{run_id, intent}` → `RunLayout`.
  - `run.compare{a, b}` → `RunComparison`; `run.report{run_id, format: "markdown"}` → `{title, filename, markdown}`.
  - `bestof.start{task, n, workspace_id?, mode?, model?, deep_think?, approaches?, models?, budget?}` → `BestOfGroup` (`mode` is the winner's mode, `direct` or `teacher`; `plan` is refused because variants already plan); `bestof.get{group_id}`, `bestof.list{}`, `bestof.choose{group_id, run_id}`, `bestof.cancel{group_id}`, `bestof.compare{group_id}` → `{group_id, comparisons: [RunComparison]}`. Audit: `mission.bestof_start {group_id, n, task_digest}` and `mission.bestof_choose {group_id, run_id}`.
  - Error mapping: `ValueError` param problems → `invalid_params`; unknown run/group → `not_found`; `variant_not_ready` → `busy`; `variant_failed`/`already_chosen` → `superseded`; `SpendLimitReachedError` → `spend_limit_reached`; Session 1's `too_many_runs` passes through.

- [x] **Step 1: Failing tests:** one happy-path test per method (decode `content`, compare with `to_wire`), plus `test_raising_limit_without_owner_auth_refused`, `test_lowering_limit_needs_no_owner_auth`, `test_clearing_limit_is_loosening`, `test_loosening_refused_when_audit_fails`, `test_bestof_start_refuses_plan_mode`, `test_bestof_start_over_cap_returns_spend_reason`, `test_report_unknown_run_not_found`, `test_audit_records_have_no_text`.
- [x] Steps 2–5. Commit `feat(mission): UI-only IPC for mission, spend, layout, compare, report, best-of-N`.

### Task 12: Composition, protocol doc, UI-only list, fixtures

**Files:**
- Modify: `agent_host/composition.py` (append `build_mission_control(...) -> MissionServices`), `agent_host/main.py` (one appended block: build the ledger, install the observer and guard, pass `spend_gate=` to `InfrastructureHandlers`, register handlers, start and stop the services; the run-based services are wired only when a `RunManagerPort` instance exists), `tests/regression/test_ui_only_methods_unreachable.py` + `docs/redesign-protocol.md` §6 (append `layout.*`, `mission.*`, `spend.*`, `bestof.*`, `run.compare`, `run.report`), `docs/redesign-protocol.md` §5 (feature rows)
- Create: `docs/mission-protocol.md`, `tests/fixtures/mission/{mission_snapshot,run_layout_notification,mission_changed_notification,spend_status,run_comparison,best_of_group,run_report}.json`, `tests/unit/test_mission_protocol_doc.py`, `tests/unit/test_mission_composition.py`

**Interfaces:**
- Produces: `MissionServices(spend, layouts, mission, facts, best_of, handlers)`; one `watch_all()` pump task fanning each event to facts → layouts → mission (one consumer, so ordering is identical everywhere).
- `docs/mission-protocol.md` has sections: 1 Overview and lanes · 2 Methods (one per method: params table, result object, errors) · 3 Notifications (`run.layout`, `mission.changed`) · 4 Objects · 5 Spend and the cap (incl. what Session 1's engine does at the cap) · 6 Best-of-N (write-free phase, landing, VM later) · 7 Layout table · 8 Privacy (events numbers-only; audit fields) · 9 Rate limits (every method 30 per 10 s).
- Doc test: every fixture parses and equals the `to_wire()` of the object built in the test; every method in `MissionUseCases.handlers()` has a `### \`name\`` heading; every heading names a registered method; the layout table in §7 equals `LAYOUT_PANELS`.

- [x] **Step 1: Failing tests** (`test_mission_protocol_doc_lists_exactly_the_methods`, `test_fixtures_match_builders`, `test_layout_table_matches_contract`, `test_ui_only_list_includes_session3_families`, `test_composition_registers_spend_without_run_manager`, `test_composition_registers_everything_with_run_manager`).
- [x] Steps 2–5. Run the doc, regression and architecture suites too. Commit `feat(mission): wire mission control and document the protocol`.

### Task 13: Swift — models, client, focus mode, PDF reports

**Files:**
- Create: `ui/AIAgentUI/Mission/MissionModels.swift`, `ui/AIAgentUI/Mission/MissionClient.swift`, `ui/AIAgentUI/Mission/FocusModeModel.swift`, `ui/AIAgentUI/Mission/RunReportPDF.swift`
- Test: `ui/Tests/AIAgentUITests/Mission/{MissionModelsTests,MissionClientTests,FocusModeModelTests,RunReportPDFTests}.swift`

**Interfaces:**
- Produces (Session 4 builds views on these names):
  - `LayoutIntent`, `PanelKind`, `PanelRole` (String raw values as on the wire), `PanelSpec`, `RunLayout`, `MissionSnapshot`, `MissionRunRow`, `MissionTotals`, `SpendStatus`, `RunComparison`, `ComparedRun`, `AnswerDiffLine`, `BestOfGroup`, `BestOfVariant`, `Approach`, `RunReportDocument`, all `Decodable & Sendable & Hashable`, snake_case keys mapped explicitly.
  - `MissionNotification.decode(domain: String, action: String, payload: Data) -> MissionNotification?` (`.layout(RunLayout)`, `.changed(version:totals:spend:)`).
  - `protocol MissionTransport: Sendable { func call(_ method: String, _ params: [String: Any]) async throws -> Data }` + an `IPCClient` conformance; `MissionClient(transport:, ownerAuth: @Sendable () async throws -> Void)` with `snapshot(endedLimit:cursor:)`, `spendStatus()`, `setSpendLimit(_ usd: Double?, current: SpendStatus)` (runs `ownerAuth` and sends `owner_authenticated: true` only when loosening), `layout(_:)`, `pin(_:)`, `unpin(_:)`, `undo(_:)`, `setLayout(_:intent:)`, `compare(_:_:)`, `report(_:)`, `bestOfStart(...)`, `bestOf(_:)`, `bestOfChoose(_:run:)`, `bestOfCancel(_:)`, `bestOfCompare(_:)`.
  - `@MainActor @Observable final class FocusModeModel { var isOn: Bool; var focusedRunID: String?; func toggle(current: String?); func clear() }` with `static let shortcut = KeyboardShortcut("f", modifiers: [.command, .shift])`. Focus needs a run; toggling with none does nothing.
  - `enum RunReportPDF { static func render(_ doc: RunReportDocument) throws -> Data }`: A4 (595×842 pt), 48 pt margins, Markdown → `AttributedString(markdown:options: .inlineOnlyPreservingWhitespace)` per line, block structure (headings, lists, table rows) mapped to Theme fonts, CoreText paging.
- Tests decode the shared JSON fixtures from `tests/fixtures/mission/` (path from `#filePath`), so the Swift decoder and the Python doc test pin the same bytes.

- [x] **Step 1: Failing tests:** `decodesEveryMissionFixture`, `layoutNotificationDecodes`, `raisingLimitRunsOwnerAuthFirst`, `loweringLimitSkipsOwnerAuth`, `ownerAuthFailureSendsNothing`, `focusToggleNeedsARun`, `focusShortcutIsCommandShiftF`, `pdfStartsWithHeaderAndHasPages`, `longReportPaginates`.
- [x] **Step 2:** `swift test --package-path ui --filter Mission` → compile failure.
- [x] **Step 3: Implement.** — [ ] **Step 4:** PASS, and `swift build --package-path ui`.
- [x] **Step 5: Commit** `feat(ui): mission models, client, focus mode and PDF run reports`

### Task 14: Docs, status, land on main

**Files:**
- Modify: `CLAUDE.md` (append a "Mission control, layouts, Best-of-N" block under the security invariants: the cap and its guard, write-free variants, data-only panels, numbers-only events), `docs/superpowers/plans/2026-10-26-power-features-sessions.md` (Status row 3), this plan (check boxes).

- [x] **Step 1:** `"$PY" -m ruff check .` and `"$PY" -m mypy agent_host` in the worktree: clean.
- [x] **Step 2:** `git merge main` in the worktree. Resolve conflicts there (if Session 1's engine has landed, wire `RunManager` into the Task 12 block). Re-run the touched suites.
- [x] **Step 3:** Take the merge lock (parallel-sessions §3), `git -C "<main>" merge --ff-only feat/mission-control`.
- [x] **Step 4:** With the lock held, in the main checkout: `poetry run pytest tests --ignore=tests/integration -q -p no:cacheprovider --no-cov` (0 failures), `swift build --package-path ui`, `swift test --package-path ui`, `scripts/start_latest_app.sh frontend --assemble-only`. Fix forward if anything is red.
- [x] **Step 5:** Release the lock; send Sessions 1, 2 and 4 the protocol doc path and field names.

---

## Addendum (2026-10-27): Lead + workers (brief 3C), owner-confirmed

The owner confirmed in this session that Lead + workers must ship. Goal: in normal chat the owner says "Compare hugo, jekyll and astro, use separate agents" (or gives any task that splits into independent parts). The chat agent starts child agents that appear on the Run Board, waits for them, and answers in the chat with their merged results.

**Decisions:**
- **Model tools.** `delegate{task, budget?}` returns at once with `{run_id, task, state}`. `collect{ids, timeout_s?}` waits (default 600 s, max 1,800 s) and returns each child's final answer, or its state (`failed`, `stopped`, `needs_you`, still working) when the wait ends first. Answers are capped at 8,000 characters each and 32,000 in total.
- **Leads and children.**
  - A lead is a chat prompt (children get `RunSpec.lead_session` = the chat's session id; additive field, approved by Session 1) or a run (children get `RunSpec.parent` = that run).
  - Children inherit the lead's mode, model, deep think and workspace (chat leads use the default workspace), and get no other access.
  - Approval cards go to the lead's app connection (`RunManagerPort.start(spec, client=…)`), so they show in the chat and on the Run Board.
- **Guards.**
  - Depth 1: a run with `parent` or `lead_session`, or any run this service started, can't delegate.
  - Fan-out: at most 6 live children per lead (the governor's baseline), and at most 24 per lead in total.
  - `collect` reads only the caller's own children.
  - The spend cap refuses `delegate` when blocked; per-run budgets come from `budget` or a run lead's budget.
- **Not in Plan mode.** Neither tool is in the Plan-mode allowlist, so Plan-mode chats and Best-of-N variants can't delegate.
- **Permission.** `delegate` is T1 with a registered permission class that says no permission is needed: starting an agent changes nothing, and each agent asks before its own changes. `collect` is T0. Each start is audited as `mission.delegate` with ids and a task digest.
- **Chat timeline.**
  - The `delegate` tool card's result reads "Started agent: <task>", and its success notification adds `run_id` to the echoed arguments so the app can show the child's live state and link to the Run Board.
  - The `collect` card reads "Collected N agents".
  - Session 4 renders live state and the link; Session 1's board nests children under `parent` / `lead_session`. Both have been asked.

### Task 15: `RunSpec.lead_session` (additive)
Files: `agent_host/contracts/types/runs.py` (the field, validated like an id: 1–128 of `[A-Za-z0-9._:-]`; in `to_wire`, not accepted from `run.start`), `docs/runs-protocol.md` §4.1 row, `tests/fixtures/runs/*` if pinned. Tests: `test_lead_session_validated_and_on_the_wire`, plus Session 1's run protocol tests stay green.

### Task 16: `DelegationService` (core/orchestration/delegation.py)
`DelegationCaller(request_id, session_id, client, mode, model, deep_think)`. `DelegationService(runs, *, run_id_of, spend, clock, audit, max_live=6, max_total=24)`: `async delegate(args, caller) -> dict`, `async collect(args, caller) -> dict`, `async handle(name, args, caller) -> dict`, `lead_of(run_id)`, `children_of(lead_key)`. Tests: `test_delegate_respects_depth_and_fanout`, `test_children_never_exceed_parent_access`, `test_collect_returns_each_child_result`, `test_collect_only_reads_own_children`, `test_collect_timeout_reports_states`, `test_spend_cap_refuses_delegate`, `test_audit_has_no_task_text`.

### Task 17: Orchestrator branch, schemas, routing entry, permission class, composition
Files:
- `agent_host/core/orchestrator.py`: `set_delegation()` plus one branch, modelled on `request_permission` and shell. It sends the executing card, runs under `_step_scope` and `exempt_from_prompt_timeout`, appends the function response, then sends a success/failed card with the summary.
- `schemas/delegate.json`, `schemas/collect.json`.
- `agent_host/system_prompt.py` routing entry.
- `agent_host/composition.py`: `build_mission_control` takes `orchestrator` and `permission_classifier`.
- `agent_host/main.py`: two keyword arguments.

Tests: `test_delegation_routing_entry_present`, `test_schemas_validate_and_declare_tiers`, `test_delegate_needs_no_permission_card`.

### Task 18: End to end on the real backend (RunHarness)
One chat prompt with a scripted model: 3 × `delegate`, then `collect`, then a final answer that merges the three children's answers. The children run through the real RunManager and prompt pipeline. Test: `test_lead_and_workers_end_to_end`.

### Task 19: Docs, status, land
- `docs/mission-protocol.md` gets a Lead + workers section.
- `CLAUDE.md` invariants line.
- Brief status; land through the lock.

---

## Addendum 2 (2026-10-27): Landing 1 of the integrator's "do all five" (as owner)

### Task 20: Layout rules for the new tools (item 5)
In `core/workspace/classifier.py`:
- Shell install commands (`apk|apt|apt-get|pip|pip3|npm|pnpm|yarn|brew|cargo install|gem install`) vote code 2.
- `mac open …` or `mac … screen/app` votes computer 2; any other `mac …` votes code 2.
- At run start, `RunSpec.skill_mode` votes code or research 1.
- The `skill` tool itself casts no vote.

Tests: `test_install_commands_vote_code`, `test_mac_open_votes_computer_else_code`, `test_skill_mode_votes_at_start`, `test_skill_tool_alone_never_flips_the_layout`.

### Task 21: Default caps for chat-led helpers (item 4)
- **State.** `HelperCaps(per_helper_usd=0.50, per_request_usd=2.00)`, both default ON and both editable (null = off). It is persisted in `mission/helper_caps.json` (`JsonHelperCapsStore`). Loosening (raising or clearing) needs owner auth; lowering is instant. Audited as `mission.helper_caps`.
- **RPCs.** `spend.helper_caps` returns them; `spend.set_helper_caps{per_helper_usd?, per_request_usd?}` changes them.
- **Delegation (chat leads).** A child gets `max_cost_usd = min(requested, per_helper, per_request − caps already granted to that lead request's children)`. When that is ≤ 0 the delegate is refused. The `delegate` result and its card carry `cap_usd`.
- **A helper at its cap.** On the `budget` → `question` events, the service answers Stop through `RunManagerPort.answer`. `collect` reports `cut_short: "budget"` and returns the partial answer, labelled.

Tests: `test_chat_helpers_get_the_default_caps`, `test_per_request_total_is_shared_and_refuses_when_spent`, `test_raising_helper_caps_needs_owner_auth`, `test_helper_at_its_cap_stops_and_reports_cut_short`, `test_caps_off_means_daily_cap_only`.

### Task 22: Helpers in Mission Control and reports (item 3)
- **MissionRow.** Gains `parent` and `lead_session` (wire, fixtures, Swift).
- **Run report.** Takes `helpers` and renders a "## Agents" section (task, state, cost, answer excerpt).
- **Group report.** `bestof.report{group_id}` returns Markdown: each variant's label, state, cost and answer, plus the winner. The Swift client gets `bestOfReport`.
- **Swift.** `MissionControlView` groups helpers under their lead and has an "Export group report" action. `TimelineDelegation` shows the cap and "cut short by its budget". `WorkspaceToolbar` shows the helper caps next to the daily limit.

Tests: `test_mission_rows_carry_parent_and_lead_session`, `test_lead_report_includes_its_agents`, `test_best_of_group_report`, plus Swift decode and grouping tests.

### Task 23: Reports and compare survive restarts (item 1)
- **Index.** `RunArchive` is a port over `mission/runs.json` with at most 2,000 entries and no text. Each entry holds `run_id`, `session_id`, `state`, `started_ms`, `ended_ms`, `tokens`, `cost_usd`, `model`, `workspace_id`, `parent`, `lead_session`. It is saved when a run ends; the session id comes from Session 1's `RunManagerPort.session_of`.
- **Reader.** `RunConversationPort.read(session_id)` returns `(title, answer, steps)`. It reads the encrypted store: the last assistant message (capped at 64k characters, at most 200 messages) and the `tool:N` progress events (at most 200, tool names in order).
- **Fallback.** `run.report` and `run.compare` use the live snapshot and facts first, then the archive plus the reader.

Tests: `test_report_survives_a_backend_restart_with_exact_answer_and_steps`, `test_report_for_a_run_older_than_the_facts_window`, `test_compare_across_restart`, `test_archive_holds_no_text`.

## Addendum 3 (2026-10-27): Landing 2, Best-of-N with real edits (item 2)

The design is agreed with Session 5 (review 2026-10-27; its binding rulings are kept in Session 3's notes). Each variant edits its own APFS clone. Nothing reaches the real folder until the owner chooses; the winner lands only through `lander.py`; the losers' clones are discarded and checked gone.

### Task 24: Held workspaces (Session 5's lane, additive, Session 5 reviews)

**`WorkspaceRegistry` gains:**
- `hold(ws)` and `is_held(ws)`.
- `record_held(ws, clones, changes)`:
  - It checks the 20,000-path cap BEFORE recording.
  - At first sight it records each clone root's `(st_dev, st_ino)`.
- `release(ws, clones, task_id, request_id) -> reports`:
  - It refuses (lands nothing) if a clone root's `(dev, ino)` differs or is missing.
  - It builds the change list from one fd-relative `lstat` walk (O_NOFOLLOW) over the touched paths. `is_dir`, `is_symlink`, `executable` and `size` all come from that stat; a missing path is a delete.
  - It then calls `self.land(...)`.
- `pending(ws)` returns the touched paths for the diff.
- `discard` also drops the held state.

**`ShellPlugin`:**
- `_land` records instead of landing while the workspace is held.
- `vm_workspace` carries `held: true`.
- A held edit that can't run in the VM is refused with the new `HELD_EDIT_TEXT`, never on the host.
- A held run's `install` and host `mac` are refused. So is its `mac` when the bridge would share real folders.

**Tests:**
- `test_held_workspace_records_instead_of_landing`
- `test_release_lands_only_through_land_with_final_clone_state`
- `test_release_refuses_a_replaced_or_missing_clone`
- `test_release_walk_sends_symlinks_as_symlinks`
- `test_cap_is_checked_before_recording`
- `test_held_edit_never_runs_on_the_host`

### Task 25: The held-edits flag (contracts, plus Session 1's RunSpec)

- `RunSpec.held_edits` is host-only, like `lead_session`, so `from_wire` refuses it.
- `contracts/ports/access.py` gets `bind_held_edits` and `held_edits()`. The prompt pipeline binds it for runs whose spec is held.
- While held:
  - `files` change actions (direct changes and apply) are refused; reads still work.
  - `computer_use` is refused.
  - `delegate` is refused, keyed on the contextvar.

**Tests:** `test_held_variant_delegate_never_starts_a_child`, `test_held_files_changes_refused_reads_allowed`, `test_held_edits_is_host_only`.

### Task 26: Best-of-N edit mode (Session 3)

- `bestof.start{edits: true}`:
  - Variants run in the group's mode with `held_edits`, each in its own workspace (its task).
  - A Read Only workspace is refused (`read_only`).
- `bestof.estimate{task, n, model}` returns `{low, typical, high}`.
  - It uses the median cost of the last 20 ended runs on that model, from the run index.
  - Without that history, it uses a per-model default via `pricing.call_cost`.
- `bestof.diff{group_id, run_id}` returns the touched paths and kinds. A text diff is included when the file is ≤256 KB and UTF-8; otherwise it says binary/large.
- `bestof.land{group_id, run_id, owner_authenticated}`, in order:
  1. Stop the rest.
  2. Release the winner with its request_id.
  3. Discard each loser's registry state.
  4. Broadcast `bestof.discarded` (ids only).
  5. The app deletes the losers' clones.
  6. The backend checks under `workspaces_base(home)` that no loser clone is left.
  7. The group is marked chosen, with its undo tokens.
- Audit records: `mission.bestof_land {group_id, run_id, landed, refused, conflicts}`.

### Task 27: The app (Swift)

- `prepareWorkspace` pins held workspaces: never evicted, never re-cloned; a changed root set refuses the run. This is Session 5's file and they review it.
- On `bestof.discarded`, the app discards those clones.
- Best-of-N sheet: an "Make real changes" toggle, the estimate, and a diff review with Land (Touch ID) and Cancel.

## Status (2026-10-27, paused by the owner)

Landed on main this evening:
- adb922f6: helper controls (Stop, Steer and Pause on helper cards, "Looks stuck", collect's Continue
  Without the Rest and Stop All, the lead's Stop asking about helpers). The lead's `agent_status` /
  `stop_agent` tools; `call_id` on every tool_call.
- 8f366c4d: TimelineLiveTimer ticks once a second (its tenth-of-a-second tick laid out every
  running step ~25,000 times a second). The chat's Stop cancels at once; the helper question comes after.
- ca4706d0: a $0 agent budget turns helper agents off (never ignored or clamped).

Ready, waiting for the merge lock (owner's pause):
- feat/agent-mail (3a59e39c), the next landing. It holds:
  - team messaging (fenced, capped, audited; security review done in-session, team state bounded to
    64 teams);
  - the run-index fixes: restored runs indexed at start (75a5143d); runs working at shutdown
    indexed as stopped/interrupted (3a59e39c).
  - Python 1707 passed, Swift 78 passed (filtered).
  - At landing: remove the strict xfail on `test_a_run_working_at_shutdown_is_indexed_as_stopped`
    (Session 2's soak gate) and tighten it to `interrupted: true`.
- feat/mission-control (b5b40029): Best-of-N with real edits, merged with Session 5's B+C. Lands right after
  messaging. Python 1038 passed, Swift 97 passed.
