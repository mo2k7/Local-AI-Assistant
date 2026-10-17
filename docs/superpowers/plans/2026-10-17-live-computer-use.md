# Live Computer Use Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Replace the screenshot→coordinates computer-use loop with a live, element-precise, interruptible agent that the owner watches, steers (push-to-talk, typed, point), and vetoes — on the user's selected Gemini model.

**Architecture:** Each step the Mac app produces a *Screen State* (annotated screenshot + Accessibility element map). A backend `LiveSession` asks the selected model (plain function calling, our own action vocabulary) for one action, runs it through a deterministic `Guard`, a pre-check, the audit log, the Swift executor (Accessibility first, CGEvent fallback with cursor restore), and a post-check. All model calls are cancellable; owner controls and steering preempt them. A full-screen overlay (frame, control bar, agent arrow, task panel, guard card) renders live state.

**Tech Stack:** Python 3.13 asyncio + google-genai (function calling) · Swift 6 / AppKit / ApplicationServices (AXUIElement, CGEvent) / ScreenCaptureKit / Speech (on-device) · existing WebSocket JSON-RPC IPC.

**Spec:** `docs/superpowers/specs/2026-10-17-live-computer-use-design.md` (read §2, §5, §6, §8a before any task).

## Global Constraints

- Hexagonal rings: `agent_host/computer_use/` imports only `contracts/` + stdlib + its own modules; `google.genai` only in `agent_host/gemini_client.py`. `core/` stays framework-free (architecture tests enforce).
- LLM = untrusted principal. **Audit before execute** (`AuditLogger.log_event("computer_action", …)` before every `act`); screenshots never in the audit log (hash only); free text hashed unless `audit_include_prompt`.
- Runs only on the user-selected model (`model` param); refuse up front with a message naming the model if it lacks image input or function calling. No hard-wired fallback model.
- Owner input (real mouse/keyboard) during a task ⇒ immediate `take_over`. ⌘⌥Esc ⇒ `stop`. Stop halts input injection < 200 ms; control → overlay reaction < 100 ms; steering → in-flight model call cancelled < 300 ms.
- Guard (§2 + §8a): fires on every form submission and on delete / send / purchase / shell / settings / discard-unsaved / permission / credential. Default **Deny** after 60 s. Buttons: `Deny · Show me first · Allow once` + `Allow for this task` except for `run_shell`, purchase, credential, delete. Denied action+target stays denied for the session. Voice never approves.
- Voice = push-to-talk only; Apple Speech with `requiresOnDeviceRecognition = true`; `NSSpeechRecognitionUsageDescription` added to `ui/AIAgentUI/App/Info.plist`.
- `navigate` only http/https with a host (existing `normalize_navigate_url` / `NavigateURLPolicy` stay).
- AX secure text fields (`AXSecureTextField` / `kAXSecureTextFieldSubrole`): value never read, never sent.
- Tests never touch the real screen/mouse/Keychain; Swift tests use their own NSWindow; no `#expect(x == true/false)` (vacuous with pinned swift-testing — assert bare Bools / compare non-Bool values).
- Element map caps: ≤ 400 elements, visible-only, depth ≤ 25, AX messaging timeout 0.25 s per element call; `truncated: true` when capped.

## Review Focus

1. **Stale element between perceive and act** (UI changed, list re-rendered) — must re-perceive and re-plan, never act on whatever is now at the old frame. → Task 6 test `test_stale_element_triggers_reperceive_not_click`; Task 10 test `precheckRejectsMovedOrMissingElement`.
2. **Slow / hostile AX trees** (Chrome, Electron, a hung app) — perception must return within budget with `truncated: true`, not hang the loop. → Task 8 test `elementMapRespectsCapsAndTimeout`; Task 6 test `test_perceive_timeout_reports_and_retries_once`.
3. **Password fields / credentials** — secure values never captured; typing into a secure field is a credential guard (Allow once only). → Task 8 test `secureFieldValueIsNeverRead`; Task 4 test `test_typing_into_secure_field_is_credential_guard`.
4. **Agent's own synthetic events mistaken for owner input** (or owner input missed) — monitor must ignore events tagged by the executor and catch real ones. → Task 11 test `syntheticEventsAreIgnoredRealOnesTriggerTakeOver`.
5. **Model replies without a valid action** (text only, unknown tool, bad args, `done` without evidence) — never treated as success; 3 consecutive invalid turns ⇒ fail with a clear message. → Task 6 test `test_invalid_model_turns_never_count_as_done`.

---

## Wire Protocol (Task 1 writes it to `docs/computer-use-live-protocol.md`; both lanes code against it)

Backend → app: `SystemMessage.lifecycle_event(request_id, domain="computer", action=…, payload=…)`.
App → backend: JSON-RPC methods. All carry `op_id` (uuid hex) where a reply is expected.

| Direction | action / method | payload |
|---|---|---|
| B→A | `perceive` | `{op_id, max_elements: 400}` |
| A→B | `computer.screen_state` | `{op_id, error?, screenshot_png_b64, width_pt, height_pt, scale, app_name, bundle_id, window_title, url, elements: [Element], truncated, tier: "ax"\|"canvas"}` |
| B→A | `act` | `{op_id, action: ActionPayload}` |
| A→B | `computer.act_result` | `{op_id, ok, error, used: "ax"\|"events", precheck: {found, frame, enabled}, after: Element\|null}` |
| B→A | `ui` | `{kind, ...}` kinds: `arrow_to{x,y,label}`, `outline{frame,color}`, `step{index,text,status}`, `heard{text,effect}`, `state{state, mode}`, `guard{guard_id, category, what, why, buttons:[...], timeout_s, frame}`, `guard_resolved{guard_id, decision}`, `done{summary}`, `error{text}` |
| A→B | `computer.control` | `{action: pause\|resume\|stop\|undo\|take_over\|hand_back\|step_go\|step_skip\|set_mode, mode?: "auto"\|"step"}` |
| A→B | `computer.steer` | `{kind: "say"\|"type"\|"point", text?, point?: {x,y}, element_id?}` |
| A→B | `tool.confirm` (existing) | `{request_id: guard_id, approved: bool, scope?: "once"\|"task"}` (`scope` defaults to `"once"`) |

`Element = {id:int, role, subrole, label, value (≤200 chars, "" if secure), frame:[x,y,w,h] (screen pts, top-left origin), enabled, focused, selected, secure, text_selection:[loc,len]|null, actions:[str]}`
`ActionPayload = {type, element_id?, x?, y?, text?, mode?, match?, range?, combo?, direction?, amount?, to_element_id?, to_x?, to_y?, name?, title?, url?, command?, ms?}`

---

### Task 1: Wire contract, fixtures, Screen State model

**Files:**
- Create: `docs/computer-use-live-protocol.md` (the table above, verbatim, plus one JSON example per message)
- Create: `tests/fixtures/computer_use/screen_state_textedit.json`, `screen_state_chrome_truncated.json`, `act_result_ok.json`, `act_result_stale.json`
- Create: `agent_host/computer_use/screen_state.py`
- Test: `tests/unit/test_cu_screen_state.py`

**Interfaces — Produces:**
- `@dataclass(frozen=True) Element(id:int, role:str, subrole:str, label:str, value:str, frame:tuple[float,float,float,float], enabled:bool, focused:bool, selected:bool, secure:bool, text_selection:tuple[int,int]|None, actions:tuple[str,...])`
- `@dataclass(frozen=True) ScreenState(screenshot_png_b64:str, width_pt:int, height_pt:int, scale:float, app_name:str, bundle_id:str, window_title:str, url:str, elements:tuple[Element,...], truncated:bool, tier:str)` with `element(id) -> Element|None`, `fingerprint() -> str` (sha256 of app+title+url+sorted (id,role,label,value,frame) — screenshot excluded), `to_model_text(limit:int=400) -> str` (one line per element: `#id role "label" = "value" [flags]`; secure values rendered as `••••`).
- `parse_screen_state(payload:dict) -> ScreenState` (raises `ValueError` on missing keys / bad types; drops a non-empty `value` when `secure` is true).

- [ ] **Step 1: Write failing tests** — `test_parse_fixture_round_trip` (textedit fixture → element(7).label == "Text"), `test_secure_value_is_dropped_even_if_sent`, `test_model_text_masks_secure_and_marks_truncation` (chrome fixture → text ends with `(element list truncated)`), `test_fingerprint_ignores_screenshot_changes`, `test_bad_payload_raises_value_error`.
- [ ] **Step 2: Run** `.venv/bin/python -m pytest tests/unit/test_cu_screen_state.py -q -o addopts=""` → FAIL (module missing).
- [ ] **Step 3: Implement** `screen_state.py` + protocol doc + fixtures.
- [ ] **Step 4: Run** same command → PASS.
- [ ] **Step 5: Commit** `feat(cu-live): wire protocol, fixtures, ScreenState model`.

---

## Python lane (Tasks 2–7)

### Task 2: Action vocabulary + function declarations

**Files:** Create `agent_host/computer_use/actions.py`; Test `tests/unit/test_cu_actions.py`

**Interfaces — Produces:**
- `ACTION_NAMES = ("click","double_click","right_click","type_text","select_text","key","scroll","drag","open_app","focus_window","navigate","run_shell","wait","ask_user","done")`
- `function_declarations() -> list[dict]` — Gemini-style function declarations; every action has required string `intent`; element-targeting actions accept `element_id` (int) **or** `x`,`y` (+ required `why_coordinates` when x/y used); `type_text.mode ∈ {insert, replace_selection, replace_all}`; `done` requires `summary` and `evidence`.
- `@dataclass(frozen=True) PlannedAction(name:str, args:dict, intent:str)`
- `validate_action(name:str, args:dict, state:ScreenState) -> PlannedAction` — raises `InvalidAction(reason)`; rejects unknown names, unknown element ids, coordinates without `why_coordinates`, coordinates outside the screen, `navigate` not http(s) (reuse `translate.normalize_navigate_url` logic — move it into `actions.py`), `wait.ms > 10000`.
- `to_payload(action:PlannedAction) -> dict` (the `ActionPayload` wire shape).

- [ ] Step 1 tests: `test_every_declaration_requires_intent`, `test_element_target_must_exist`, `test_coordinates_need_justification_and_bounds`, `test_navigate_rejects_non_http`, `test_done_requires_evidence`, `test_payload_shape_matches_protocol` (against `act` example in fixture).
- [ ] Step 2 run → FAIL. Step 3 implement. Step 4 run → PASS. Step 5 commit `feat(cu-live): action vocabulary + validation`.

### Task 3: Guard

**Files:** Create `agent_host/computer_use/guard.py`; Test `tests/unit/test_cu_guard.py`

**Interfaces — Produces:**
- `class GuardCategory(StrEnum)`: `DELETE, SEND_SUBMIT, PURCHASE, SHELL, SETTINGS, DISCARD_UNSAVED, PERMISSION, CREDENTIAL`
- `@dataclass(frozen=True) GuardVerdict(category:GuardCategory, what:str, why:str, target_key:str, allow_for_task_permitted:bool)`
- `class Guard`: `check(action:PlannedAction, state:ScreenState) -> GuardVerdict|None`; `record(verdict, decision: Literal["deny","timeout","once","task"])`; `is_denied(verdict) -> bool`; `is_preallowed(verdict) -> bool`.
- Classification (deterministic): `run_shell` → SHELL; `type_text` into `secure` element or label matching password/passcode/card/cvv/ssn → CREDENTIAL; clicks/keys whose target label/role matches (case-insensitive word match) `submit|send|post|publish|search|go|log ?in|sign ?in|next|continue|save|apply|confirm|reply|tweet` or `key` Return/Enter while focus is in a form text field/web form → SEND_SUBMIT; `delete|remove|trash|erase|discard|don't save` → DELETE / DISCARD_UNSAVED; `buy|pay|purchase|order|checkout|subscribe` → PURCHASE; bundle id `com.apple.systempreferences`/`com.apple.Settings` or `open_app` of them → SETTINGS; `allow|grant` in system permission dialogs → PERMISSION. Unknown but target role `AXButton` in a sheet/dialog with destructive styling → DELETE (err toward guarding).
- `target_key` = `category|bundle_id|role|label.lower()` (web: `category|url host|role|label`). `allow_for_task_permitted` false for SHELL, PURCHASE, CREDENTIAL, DELETE.

- [ ] Step 1 tests (one per category + scope rules): `test_search_box_enter_is_submit`, `test_typing_into_secure_field_is_credential_guard`, `test_run_shell_never_task_allowable`, `test_allow_for_task_covers_same_target_only`, `test_denied_target_stays_denied`, `test_plain_navigation_click_is_not_guarded`.
- [ ] Step 2 FAIL → Step 3 implement → Step 4 PASS → Step 5 commit `feat(cu-live): deterministic guard`.

### Task 4: Model-agnostic reasoner

**Files:** Modify `agent_host/gemini_client.py` (add method); Create `agent_host/computer_use/reasoner.py`; Test `tests/unit/test_cu_reasoner.py`

**Interfaces:**
- Consumes: `function_declarations()`, `validate_action`, `ScreenState.to_model_text`.
- Produces: `GeminiClient.agent_step_generate(contents:list, *, tools:list[dict], system_instruction:str, model:str) -> Any` (async, `self._client.aio.models.generate_content`, function-calling config `mode=ANY`, retry 429/5xx like `computer_use_generate`, error text names the model); `GeminiClient.supports_computer_agent(model:str) -> tuple[bool,str]` (checks the cached model catalog for image input + function calling; returns reason when not).
- Produces: `class Reasoner(client, model:str)`: `async next_action(task:str, state:ScreenState, history:list[HistoryItem], steering:list[str]) -> PlannedAction|InvalidTurn` — contents = system instruction (role, action rules: prefer element ids, one action per turn, `done` only with evidence, obey `User said:` lines first) + history (prior actions + outcomes, compact) + latest screenshot (PNG inline) + `to_model_text()` + steering lines rendered as `User said: "…"` at the end. `HistoryItem(action:PlannedAction, ok:bool, note:str)`.

- [ ] Step 1 tests (fake client capturing calls): `test_contents_include_marks_text_and_image`, `test_steering_lines_come_last`, `test_function_call_parsed_and_validated`, `test_text_only_reply_is_invalid_turn`, `test_model_name_passed_through`, `test_unsupported_model_refused_with_name`.
- [ ] Step 2 FAIL → Step 3 implement → Step 4 PASS → Step 5 commit `feat(cu-live): function-calling reasoner on the selected model`.

### Task 5: Live session core loop

**Files:** Create `agent_host/computer_use/live_session.py`; Modify `agent_host/computer_use/ports.py` (new ports); Test `tests/unit/test_cu_live_session.py`

**Interfaces:**
- Ports (Protocols): `ScreenSource.perceive() -> ScreenState`; `Actuator.act(payload:dict) -> ActResult`; `UiSink.emit(kind:str, **fields)`; `GuardPrompt.ask(verdict:GuardVerdict, frame) -> Literal["deny","timeout","once","task"]`; `Auditor(dict) -> None`. `ActResult(ok:bool, error:str, used:str, precheck:dict, after:Element|None)`.
- Produces: `class LiveSession(reasoner, screen, actuator, ui, guard, guard_prompt, audit, policy:SessionPolicy)`; `async run(task:str) -> SessionOutcome(ok:bool, summary:str, evidence:str, steps:int, error:str, verified:Literal["exact","visual","none"])`.
- Loop per step: `perceive` → `ui.step(planning)` → `reasoner.next_action` → validate → guard (`ui.outline` red + `guard_prompt.ask` → record; deny/timeout ⇒ history note "denied by user" and continue) → pre-check (element still in fresh perceive with frame centre within 8 pt and enabled; else re-perceive once, re-plan) → `ui.arrow_to` + `ui.outline` → audit → `actuator.act` → post-check (type_text: `after.value` contains text unless secure/canvas; click/key: `fingerprint` changed or `after` changed, else one retry then note "no visible effect") → history. `done`: accept only if evidence non-empty and a final `perceive` succeeded; `verified="exact"` if tier ax else `"visual"`.
- Keep `SafetyGovernor` (max_steps 40, max_seconds 300, no-progress via fingerprint) — reuse `governor.py`.

- [ ] Step 1 tests (all fakes): `test_happy_path_type_then_done_with_evidence`, `test_stale_element_triggers_reperceive_not_click`, `test_type_text_postcheck_detects_missing_text`, `test_guard_deny_is_told_to_model_and_never_reasked`, `test_audit_happens_before_act`, `test_invalid_model_turns_never_count_as_done`, `test_perceive_timeout_reports_and_retries_once`, `test_canvas_tier_reports_visual_verification`.
- [ ] Step 2 FAIL → Step 3 implement → Step 4 PASS → Step 5 commit `feat(cu-live): verified perceive-plan-act loop`.

### Task 6: Controls, interrupts, steering, undo

**Files:** Modify `agent_host/computer_use/live_session.py`; Create `agent_host/computer_use/controls.py`; Test `tests/unit/test_cu_live_controls.py`

**Interfaces — Produces:**
- `class SessionControls`: async-safe; `pause()`, `resume()`, `stop()`, `take_over()`, `hand_back()`, `set_mode(mode)`, `step_go()`, `step_skip()`, `steer(kind, text=None, point=None, element_id=None)`, `undo()`; `async wait_runnable()`; `cancel_scope()` context manager that cancels the in-flight reasoner call when any control/steer arrives.
- `LiveSession.controls: SessionControls`. States: `running, paused, user_driving, awaiting_step, awaiting_guard, stopped, done, failed` (emitted via `ui.state`).
- Steering: message appended to steering list, in-flight `next_action` cancelled, `ui.heard{text, effect:"adjusting at next step"}` emitted immediately. Point: becomes `User pointed at #id "label"` (or coordinates).
- Hand back ⇒ forced fresh perceive + history note "user changed things while driving".
- Step mode: after planning, `ui.step(status="proposed")` and wait for `step_go`/`step_skip`.
- Undo: `type_text`/`select_text` via AX with recorded previous value → `act({type:"set_value", element_id, text:prev})`; otherwise `act({type:"key", combo:"cmd+z"})` reported as best-effort; non-undoable (`run_shell`, `navigate` after submit) ⇒ `ui.error("Can't undo that one")`. Never claims an undo that didn't run.

- [ ] Step 1 tests: `test_steer_cancels_inflight_call_within_300ms`, `test_stop_halts_before_next_act`, `test_pause_resume`, `test_take_over_then_hand_back_reperceives`, `test_step_mode_waits_for_go`, `test_undo_restores_previous_text_value`, `test_undo_unsupported_is_reported_not_faked`.
- [ ] Step 2 FAIL → Step 3 implement → Step 4 PASS → Step 5 commit `feat(cu-live): live controls, steering and undo`.

### Task 7: Backend wiring + IPC + retire old loop

**Files:**
- Modify: `agent_host/core/handlers/infrastructure.py` (`run_computer_session` builds `LiveSession`; new handlers `handle_computer_screen_state`, `handle_computer_act_result`, `handle_computer_control`, `handle_computer_steer`; guard prompt via existing `_pending_tool_confirmations` + `tool.confirm` with `scope`)
- Modify: `agent_host/main.py` (register the four methods; remove `computer.capture_response` / `computer.execute_response`), `agent_host/core/orchestrator.py` (refuse up front via `supports_computer_agent`), `agent_host/system_prompt.py` (computer_use routing text: element-precise, live, guarded)
- Delete: `agent_host/computer_use/session.py`, `translate.py`, `coordinates.py`, `gemini_cu.py`, `runner.py` and their tests; keep `voice/` but push-to-talk only (no auto mic start)
- Test: `tests/unit/test_cu_live_ipc.py` (+ update `test_computer_use_task_approval.py`, `..._failure_no_reprompt.py`, `..._progress_status.py`, `..._model_selection.py` to the new launcher)

**Interfaces:** Consumes Tasks 1–6. Produces the IPC surface in the Wire Protocol table.

- [ ] Step 1 tests: `test_perceive_round_trip_over_ipc`, `test_act_round_trip_and_audit_order`, `test_control_stop_from_ipc_halts_session`, `test_guard_prompt_scope_task_over_tool_confirm`, `test_unsupported_model_refused_before_session`, `test_disconnect_stops_session_and_denies_guards`.
- [ ] Step 2 FAIL → Step 3 implement → Step 4 full suite `.venv/bin/python -m pytest -q -o addopts=""` PASS, `mypy agent_host` no new errors → Step 5 commit `feat(cu-live): backend wiring; retire screenshot-coordinate loop`.

---

## Swift lane (Tasks 8–13)

All new Swift under `ui/AIAgentUI/Services/ComputerUse/Live/` and `ui/AIAgentUI/Views/ComputerUse/Live/`; tests under `ui/Tests/AIAgentUITests/ComputerUseTests/`. Run: `swift test --package-path ui --scratch-path "$HOME/Library/Caches/aiagent-swiftbuild" --filter <Name>`; delete `find ui -name "* [0-9].swift"` hits first.

### Task 8: Accessibility element map

**Files:** Create `Live/AXElementMap.swift`, `Live/AXEnablement.swift`; Test `AXElementMapTests.swift`

**Interfaces — Produces:**
- `struct LiveElement: Codable, Sendable` (wire `Element`), `struct ElementMap { elements:[LiveElement]; truncated:Bool; tier:String }`
- `enum AXElementMapBuilder { static func build(pid: pid_t, maxElements: Int = 400, maxDepth: Int = 25, perCallTimeout: Float = 0.25) -> ElementMap }` — frontmost window + menu bar, visible-only (frame intersects window), ids assigned in traversal order and kept in `ElementRegistry` (`register(_ AXUIElement) -> Int`, `resolve(_ id: Int) -> AXUIElement?`, reset per perceive).
- `AXEnablement.prepare(pid:)` — sets `AXEnhancedUserInterface`/`AXManualAccessibility` true for Chrome/Electron bundle ids (idempotent); `tier = "canvas"` when the focused element is an `AXWebArea`/`AXGroup` with no text children (Docs/Office web).

- [ ] Step 1 tests (build a test NSWindow with an NSTextField, NSSecureTextField, NSButton in-process): `elementMapListsButtonFieldAndLabels`, `secureFieldValueIsNeverRead`, `elementMapRespectsCapsAndTimeout` (window with 600 buttons → 400 + truncated), `idsResolveBackToSameElement`.
- [ ] Step 2 FAIL → Step 3 implement → Step 4 PASS → Step 5 commit `feat(cu-live-ui): accessibility element map`.

### Task 9: Screen State provider (screenshot + marks)

**Files:** Create `Live/ScreenStateProvider.swift`, `Live/MarkAnnotator.swift`; Test `ScreenStateProviderTests.swift`

**Interfaces:** Consumes `AXElementMapBuilder`, existing `ScreenCaptureService`. Produces `ScreenStateProvider.capture(maxElements:) async throws -> [String: Any]` (exact `computer.screen_state` payload incl. `scale`, `url` for Safari/Chrome via existing AppleScript helper) and `MarkAnnotator.annotate(image: CGImage, elements:[LiveElement], scale:) -> CGImage` (draws `#id` badges at element top-left, skips secure elements' contents).

- [ ] Step 1 tests: `annotatorDrawsBadgeForEveryElementWithinBounds` (pixel probe at badge location), `payloadMatchesProtocolKeys` (compare to Task 1 fixture keys), `captureFailureReturnsErrorPayloadNotCrash`.
- [ ] Steps 2–5 as above; commit `feat(cu-live-ui): screen state provider`.

### Task 10: Accessibility-first executor

**Files:** Create `Live/LiveActionExecutor.swift`, `Live/CursorRestorer.swift`; Delete `MacActionExecutor.swift`, `ComputerAction.swift` (move `NavigateURLPolicy` into `Live/NavigateURLPolicy.swift` unchanged); Test `LiveActionExecutorTests.swift`

**Interfaces — Produces:** `LiveActionExecutor.perform(_ payload:[String:Any], registry: ElementRegistry) async -> [String: Any]` (exact `computer.act_result` payload). AX path: `AXPress`, `AXShowMenu`, `kAXValueAttribute` set (`replace_all`), `kAXSelectedTextRangeAttribute` + `kAXSelectedTextAttribute` (`select_text`, `replace_selection`, `insert`), `AXRaise`+`kAXMainAttribute` (`focus_window`). Fallback: CGEvents tagged with `eventSourceUserData = 0xA1A6E417` (shared constant `LiveInput.syntheticTag`), cursor position saved before and restored after (`CursorRestorer`). Pre-check before acting: element resolves, enabled, frame within screen. `set_value` (used by undo) supported.

- [ ] Step 1 tests (test window): `pressesButtonViaAXWithoutMovingCursor`, `replaceSelectionEditsExactRange`, `precheckRejectsMovedOrMissingElement`, `fallbackEventsAreTaggedAndCursorRestored` (inject event poster double), `navigateStillRejectsNonHTTP`.
- [ ] Steps 2–5; commit `feat(cu-live-ui): accessibility-first executor`.

### Task 11: Owner-input monitor + kill switch

**Files:** Create `Live/UserInputMonitor.swift`; Modify `State/AppState.swift` (⌘⌥Esc → `computer.control{stop}`); Test `UserInputMonitorTests.swift`

**Interfaces — Produces:** `final class UserInputMonitor { init(onRealInput: @escaping @MainActor () -> Void); start(); stop(); static func isSynthetic(_ e: CGEvent) -> Bool }` — listen-only `CGEventTap` for mouseMoved/leftDown/rightDown/keyDown/scrollWheel; events with `LiveInput.syntheticTag` ignored; movement threshold 6 pt to ignore jitter; fires once per take-over until re-armed.

- [ ] Step 1 tests: `syntheticEventsAreIgnoredRealOnesTriggerTakeOver` (feed constructed CGEvents to the classifier), `jitterBelowThresholdIgnored`, `firesOnceUntilRearmed`.
- [ ] Steps 2–5; commit `feat(cu-live-ui): owner input = take over`.

### Task 12: Live overlay (frame, control bar, agent arrow, panel, guard card)

**Files:** Create `Views/ComputerUse/Live/LiveOverlayController.swift`, `LiveOverlayModel.swift`, `ControlBarView.swift`, `AgentCursorView.swift`, `TaskPanelView.swift`, `GuardCardView.swift`, `SteerInputView.swift`; Delete `PresenceOverlayView.swift`, `Window/PresenceOverlayController.swift`, `ComputerUseApprovalView.swift` (guard card replaces it); Test `LiveOverlayModelTests.swift`

**Interfaces — Produces:** `@MainActor final class LiveOverlayModel: ObservableObject` reducing `ui` events (`apply(kind:String, payload:[String:Any])`) into published state (`state, mode, steps, heard, arrow:(CGPoint,String)?, outline:(CGRect,Color)?, guardCard:GuardCard?, countdown`); callbacks `onControl(String)`, `onSteer(kind, text, point)`, `onGuard(guardId, approved:Bool, scope:String)`. Window: borderless full-screen panel at `.screenSaver`, click-through except control bar/panel/guard card (hit-test regions); purple frame `#8b5cf6` 4 pt, red `#f43f5e` while `awaiting_guard`; arrow glides 150–250 ms ease-out to target, tip on target centre; guard card shows exactly the buttons the payload lists, 60 s countdown, Return/Esc do NOT default to Allow.

- [ ] Step 1 tests (model only): `guardEventShowsOnlyPermittedButtons` (no "Allow for this task" for shell), `guardResolvedClearsCardAndRedFrame`, `stepEventsAppendAndUpdateStatus`, `stateEventSwitchesModeChip`, `countdownReachesZeroSendsNothing` (backend owns default-deny).
- [ ] Steps 2–5; commit `feat(cu-live-ui): live control overlay`.

### Task 13: Push-to-talk speech + glue

**Files:** Create `Live/PushToTalk.swift`; Modify `Services/ComputerUse/ComputerUseAgent.swift` (route `perceive`/`act`/`ui` events; send `computer.screen_state`, `computer.act_result`, `computer.control`, `computer.steer`, `tool.confirm{scope}`), `IPC/IPCClient.swift` (methods `sendScreenState`, `sendActResult`, `sendControl`, `sendSteer`, `confirmToolExecution(requestId:approved:scope:)`), `App/Info.plist` (`NSSpeechRecognitionUsageDescription` = "AI Agent turns what you say while holding the talk key into instructions, on this Mac only."); remove auto mic start in `ComputerUseAgent`; Test `PushToTalkTests.swift`, `ComputerUseAgentRoutingTests.swift`

**Interfaces:** `PushToTalk(onPartial:(String)->Void, onFinal:(String)->Void)` with `begin()/end()`; uses `SFSpeechRecognizer` with `requiresOnDeviceRecognition = true`; if unavailable/denied → `onUnavailable(reason)` and the panel shows "Voice unavailable — type instead". Talk key: hold `fn`/Globe or the mic button in the control bar.

- [ ] Step 1 tests: `partialAndFinalTranscriptsRouted` (fake recognizer), `onDeviceRequiredOrUnavailable`, `routerMapsEventsToProtocolMethods` (fake IPC), `guardConfirmCarriesScope`.
- [ ] Steps 2–5 incl. `swift build` + full `swift test` (known flaky StreamingRenderCoordinatorTests excepted); commit `feat(cu-live-ui): push-to-talk + protocol glue`.

---

### Task 14: Integration, docs, on-device checklist

**Files:** Modify `docs/computer-use.md` (rewrite for the live design), `CLAUDE.md` computer-use gotcha; Create `docs/computer-use-live-checklist.md`

- [ ] Step 1: merge lanes; full `pytest`, `mypy agent_host`, `ruff check .`, `swift build`, `swift test` all green; `git status` clean after tests.
- [ ] Step 2: headless end-to-end test `tests/integration/test_cu_live_e2e.py` — real `LiveSession` + real IPC handlers + scripted fake app (fixture screen states) completing "type into field, submit (guard → allow once), done with evidence".
- [ ] Step 3: write the owner checklist (four task families × controls: pause, undo, take over by moving the mouse, step mode, push-to-talk steer, typed steer, point, guarded submit denied then allowed once, ⌘⌥Esc mid-action).
- [ ] Step 4: relaunch app (`scripts/start_latest_app.sh`); commit `docs(cu-live): runbook + on-device checklist`.
