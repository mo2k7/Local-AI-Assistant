# Computer-Use — Plan 2: Computer-Use Service Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans. Steps use `- [ ]` checkboxes.

**Goal:** The isolated orchestrator that drives the see→act loop — captures the screen (via the OS-Action Agent), asks Gemini 2.5 Computer Use for the next action, denormalizes + dispatches it, feeds the result back, and repeats — under a safety governor, emitting a step stream and an audit trail.

**Architecture:** A new `agent_host/computer_use/` package. The loop depends on two *protocols* — `GeminiCUClient` (the model) and `OSActionClient` (capture/execute) — so the whole loop is unit-testable with mocks. The concrete `OSActionClient` (talks to the Swift app through the backend) is wired in Plan 3; the concrete `GeminiCUClient` uses `google-genai`'s `computer_use` tool here.

**Tech Stack:** Python 3.13, `google-genai` 1.62 (`gemini-2.5-computer-use-preview-10-2025`), pytest.

## Global Constraints

- **Model id:** `gemini-2.5-computer-use-preview-10-2025`; tool = `types.ComputerUse(environment=ENVIRONMENT_BROWSER)` + custom `function_declarations` for `open_app`, `run_shell`, `keyboard_shortcut`.
- **Coordinate system:** Gemini CU returns normalized **0–1000**. Denormalize against the **point** dimensions the OS-Action Agent reports (`width_pt`,`height_pt`): `x = round(nx/1000 * width_pt)`. Output `ComputerAction` dicts whose shape **exactly matches Plan 1's `ComputerAction.decode`** (`{"type","x","y",...}`).
- **Autonomy:** fully autonomous; `run_shell` has **no blocklist** (recorded decision). Governor = caps + loop-detection + kill switch only.
- **Audit:** every dispatched action → `audit_logger.log_event(EventType.COMPUTER_ACTION, {...})` (add the enum member).
- **Verify:** `poetry run pytest tests/unit/test_computer_use_*.py -v`. All logic in this plan is unit-testable here with mocks. The **live model loop** is verified on-device in Plan 5.

---

## File Structure
- Create `agent_host/computer_use/__init__.py`
- Create `agent_host/computer_use/types.py` — `Screenshot`, `ExecResult`, `SessionPolicy`, `StepEvent`.
- Create `agent_host/computer_use/coordinates.py` — `denormalize()`.
- Create `agent_host/computer_use/translate.py` — Gemini-CU call → `ComputerAction` dict.
- Create `agent_host/computer_use/ports.py` — `OSActionClient`, `GeminiCUClient` protocols + mocks.
- Create `agent_host/computer_use/governor.py` — `SafetyGovernor`.
- Create `agent_host/computer_use/gemini_cu.py` — concrete `GeminiCUClient` (genai).
- Create `agent_host/computer_use/session.py` — `ComputerUseSession` (the loop).
- Tests under `tests/unit/`.

---

### Task 1: coordinate denormalization

**Files:** Create `agent_host/computer_use/coordinates.py`; Test `tests/unit/test_computer_use_coordinates.py`
**Interfaces:** Produces `denormalize(nx: int, ny: int, width_pt: int, height_pt: int) -> tuple[int, int]`.

- [ ] **Step 1: Failing test**
```python
# tests/unit/test_computer_use_coordinates.py
from agent_host.computer_use.coordinates import denormalize

def test_denormalize_scales_against_points():
    assert denormalize(500, 250, 1440, 900) == (720, 225)

def test_denormalize_clamps_to_bounds():
    assert denormalize(1000, 1000, 1440, 900) == (1440, 900)
    assert denormalize(-50, -50, 1440, 900) == (0, 0)
```
- [ ] **Step 2: Run → FAIL** — `poetry run pytest tests/unit/test_computer_use_coordinates.py -v` (ModuleNotFound).
- [ ] **Step 3: Implement**
```python
# agent_host/computer_use/coordinates.py
def denormalize(nx: int, ny: int, width_pt: int, height_pt: int) -> tuple[int, int]:
    """Gemini CU normalized 0-1000 -> display points, clamped to [0, dim]."""
    x = round(max(0, min(1000, nx)) / 1000 * width_pt)
    y = round(max(0, min(1000, ny)) / 1000 * height_pt)
    return (max(0, min(width_pt, x)), max(0, min(height_pt, y)))
```
- [ ] **Step 4: Run → PASS**
- [ ] **Step 5: Commit** — `git add agent_host/computer_use/coordinates.py tests/unit/test_computer_use_coordinates.py && git commit -m "feat(computer-use): coordinate denormalization"`

---

### Task 2: translate Gemini-CU call → ComputerAction dict

**Files:** Create `agent_host/computer_use/translate.py`; Test `tests/unit/test_computer_use_translate.py`
**Interfaces:** Produces `translate_call(name: str, args: dict, width_pt: int, height_pt: int) -> dict | None` — returns a `ComputerAction` dict (Plan-1 shape) or `None` for unknown.

- [ ] **Step 1: Failing test**
```python
# tests/unit/test_computer_use_translate.py
from agent_host.computer_use.translate import translate_call

def test_click_at_is_denormalized():
    assert translate_call("click_at", {"x": 500, "y": 250}, 1440, 900) == \
        {"type": "click", "x": 720, "y": 225, "button": "left", "count": 1}

def test_type_text_at_carries_enter():
    assert translate_call("type_text_at", {"x": 0, "y": 0, "text": "hi", "press_enter": True}, 1000, 1000) == \
        {"type": "type_text", "x": 0, "y": 0, "text": "hi", "press_enter": True}

def test_custom_run_shell_passthrough():
    assert translate_call("run_shell", {"command": "ls"}, 1000, 1000) == {"type": "run_shell", "command": "ls"}

def test_open_web_browser_maps_to_open_app():
    assert translate_call("open_web_browser", {}, 1000, 1000) == {"type": "open_app", "name": "Safari"}

def test_unknown_returns_none():
    assert translate_call("frobnicate", {}, 1000, 1000) is None
```
- [ ] **Step 2: Run → FAIL**
- [ ] **Step 3: Implement**
```python
# agent_host/computer_use/translate.py
from agent_host.computer_use.coordinates import denormalize

def translate_call(name: str, args: dict, width_pt: int, height_pt: int) -> dict | None:
    a = args or {}
    def pt(kx="x", ky="y"):
        return denormalize(int(a.get(kx, 0)), int(a.get(ky, 0)), width_pt, height_pt)
    if name == "click_at":
        x, y = pt()
        return {"type": "click", "x": x, "y": y, "button": a.get("button", "left"), "count": int(a.get("count", 1))}
    if name == "double_click_at":
        x, y = pt()
        return {"type": "click", "x": x, "y": y, "button": "left", "count": 2}
    if name == "type_text_at":
        x, y = pt()
        return {"type": "type_text", "x": x, "y": y, "text": a.get("text", ""), "press_enter": bool(a.get("press_enter", False))}
    if name == "scroll":
        x, y = pt()
        return {"type": "scroll", "x": x, "y": y, "dx": int(a.get("dx", 0)), "dy": int(a.get("dy", 0))}
    if name == "drag_and_drop":
        fx, fy = denormalize(int(a.get("from_x", 0)), int(a.get("from_y", 0)), width_pt, height_pt)
        tx, ty = denormalize(int(a.get("to_x", 0)), int(a.get("to_y", 0)), width_pt, height_pt)
        return {"type": "drag", "from_x": fx, "from_y": fy, "to_x": tx, "to_y": ty}
    if name == "key_combination":
        return {"type": "key", "keys": a.get("keys", [])}
    if name == "open_web_browser":
        return {"type": "open_app", "name": "Safari"}
    if name in ("open_app", "run_shell", "keyboard_shortcut", "wait"):
        d = {"type": name, **a}
        if name == "keyboard_shortcut":
            d = {"type": "key", "keys": a.get("keys", [])}
        return d
    return None
```
- [ ] **Step 4: Run → PASS**
- [ ] **Step 5: Commit** — `git commit -am "feat(computer-use): translate Gemini CU calls to actions"`

> Note: predefined-function arg names (`from_x` vs `start_x`, `key_combination` vs `key`) must be reconciled against the live API in Plan 5; the test fixtures here pin the shape we expect and are the calibration point.

---

### Task 3: ports (protocols) + mocks + types

**Files:** Create `agent_host/computer_use/types.py`, `agent_host/computer_use/ports.py`; Test `tests/unit/test_computer_use_ports.py`
**Interfaces:**
- `@dataclass Screenshot: image_b64: str; width_pt: int; height_pt: int; ocr_text: str = ""`
- `@dataclass ExecResult: ok: bool; error: str = ""`
- `class OSActionClient(Protocol): async def capture(self) -> Screenshot; async def execute(self, action: dict) -> ExecResult`
- `class GeminiCUClient(Protocol): async def next_actions(self, task: str, screenshot: Screenshot, history: list) -> CUTurn` where `@dataclass CUTurn: text: str; calls: list[tuple[str, dict]]; done: bool`
- Mocks: `MockOSActionClient(screens, ...)` records `executed: list[dict]`; `ScriptedGeminiCU(turns)` returns successive `CUTurn`s.

- [ ] **Step 1: Failing test**
```python
# tests/unit/test_computer_use_ports.py
import asyncio
from agent_host.computer_use.ports import MockOSActionClient, ScriptedGeminiCU, CUTurn
from agent_host.computer_use.types import Screenshot, ExecResult

def test_mock_os_records_and_returns():
    m = MockOSActionClient(screens=[Screenshot("img", 100, 100)])
    s = asyncio.run(m.capture()); assert s.width_pt == 100
    r = asyncio.run(m.execute({"type": "click", "x": 1, "y": 2}))
    assert isinstance(r, ExecResult) and r.ok and m.executed == [{"type": "click", "x": 1, "y": 2}]

def test_scripted_gemini_yields_turns_then_done():
    g = ScriptedGeminiCU([CUTurn("looking", [("click_at", {"x": 1, "y": 1})], False), CUTurn("done", [], True)])
    t1 = asyncio.run(g.next_actions("t", Screenshot("a", 1, 1), [])); assert not t1.done and t1.calls
    t2 = asyncio.run(g.next_actions("t", Screenshot("a", 1, 1), [])); assert t2.done
```
- [ ] **Step 2: Run → FAIL**
- [ ] **Step 3: Implement** (`types.py` + `ports.py`)
```python
# agent_host/computer_use/types.py
from dataclasses import dataclass, field

@dataclass
class Screenshot:
    image_b64: str
    width_pt: int
    height_pt: int
    ocr_text: str = ""

@dataclass
class ExecResult:
    ok: bool
    error: str = ""

@dataclass
class SessionPolicy:
    max_steps: int = 40
    max_seconds: float = 300.0
    loop_repeat_limit: int = 4

@dataclass
class StepEvent:
    kind: str            # "step" | "done" | "error"
    text: str = ""
    action: dict | None = None
    high_stakes: bool = False
    error: str = ""
```
```python
# agent_host/computer_use/ports.py
from dataclasses import dataclass, field
from typing import Protocol
from agent_host.computer_use.types import Screenshot, ExecResult

@dataclass
class CUTurn:
    text: str
    calls: list[tuple[str, dict]]
    done: bool

class OSActionClient(Protocol):
    async def capture(self) -> Screenshot: ...
    async def execute(self, action: dict) -> ExecResult: ...

class GeminiCUClient(Protocol):
    async def next_actions(self, task: str, screenshot: Screenshot, history: list) -> CUTurn: ...

class MockOSActionClient:
    def __init__(self, screens: list[Screenshot]):
        self._screens = list(screens); self._i = 0
        self.executed: list[dict] = []
    async def capture(self) -> Screenshot:
        s = self._screens[min(self._i, len(self._screens) - 1)]; self._i += 1; return s
    async def execute(self, action: dict) -> ExecResult:
        self.executed.append(action); return ExecResult(ok=True)

class ScriptedGeminiCU:
    def __init__(self, turns: list[CUTurn]):
        self._turns = list(turns); self._i = 0
    async def next_actions(self, task, screenshot, history) -> CUTurn:
        t = self._turns[min(self._i, len(self._turns) - 1)]; self._i += 1; return t
```
- [ ] **Step 4: Run → PASS**
- [ ] **Step 5: Commit** — `git commit -am "feat(computer-use): ports, types, mocks"`

---

### Task 4: SafetyGovernor

**Files:** Create `agent_host/computer_use/governor.py`; Test `tests/unit/test_computer_use_governor.py`
**Interfaces:** `SafetyGovernor(policy: SessionPolicy)` with `should_continue(step:int, elapsed:float, screenshot_hash:str) -> tuple[bool, str]` (returns `(False, reason)` when a cap/loop trips), `stop()` (kill switch), and `stopped` flag.

- [ ] **Step 1: Failing test**
```python
# tests/unit/test_computer_use_governor.py
from agent_host.computer_use.governor import SafetyGovernor
from agent_host.computer_use.types import SessionPolicy

def test_step_cap():
    g = SafetyGovernor(SessionPolicy(max_steps=2))
    assert g.should_continue(0, 0.0, "a")[0]
    assert g.should_continue(2, 0.0, "b") == (False, "max_steps")

def test_wallclock_cap():
    g = SafetyGovernor(SessionPolicy(max_seconds=1.0))
    assert g.should_continue(0, 2.0, "a") == (False, "max_seconds")

def test_loop_detection():
    g = SafetyGovernor(SessionPolicy(loop_repeat_limit=3))
    for _ in range(2):
        assert g.should_continue(0, 0.0, "same")[0]
    assert g.should_continue(0, 0.0, "same") == (False, "no_progress")

def test_kill_switch():
    g = SafetyGovernor(SessionPolicy())
    g.stop()
    assert g.should_continue(0, 0.0, "a") == (False, "killed")
```
- [ ] **Step 2: Run → FAIL**
- [ ] **Step 3: Implement**
```python
# agent_host/computer_use/governor.py
from agent_host.computer_use.types import SessionPolicy

class SafetyGovernor:
    def __init__(self, policy: SessionPolicy):
        self._p = policy; self.stopped = False
        self._last_hash = None; self._repeat = 0
    def stop(self) -> None:
        self.stopped = True
    def should_continue(self, step: int, elapsed: float, screenshot_hash: str) -> tuple[bool, str]:
        if self.stopped: return (False, "killed")
        if step >= self._p.max_steps: return (False, "max_steps")
        if elapsed >= self._p.max_seconds: return (False, "max_seconds")
        if screenshot_hash == self._last_hash:
            self._repeat += 1
            if self._repeat >= self._p.loop_repeat_limit: return (False, "no_progress")
        else:
            self._repeat = 0; self._last_hash = screenshot_hash
        return (True, "")
```
- [ ] **Step 4: Run → PASS**
- [ ] **Step 5: Commit** — `git commit -am "feat(computer-use): safety governor"`

---

### Task 5: ComputerUseSession (the loop) — the keystone

**Files:** Create `agent_host/computer_use/session.py`; Test `tests/unit/test_computer_use_session.py`
**Interfaces:** `ComputerUseSession(gemini: GeminiCUClient, os_client: OSActionClient, policy: SessionPolicy, audit=None)`; `async def run(self, task: str) -> AsyncIterator[StepEvent]`. Consumes Tasks 1–4. Produces the step stream Plan 3 forwards.

- [ ] **Step 1: Failing test** (scripted end-to-end with mocks)
```python
# tests/unit/test_computer_use_session.py
import asyncio
from agent_host.computer_use.session import ComputerUseSession
from agent_host.computer_use.ports import MockOSActionClient, ScriptedGeminiCU, CUTurn
from agent_host.computer_use.types import Screenshot, SessionPolicy

def _collect(session, task):
    async def go():
        return [e async for e in session.run(task)]
    return asyncio.run(go())

def test_runs_actions_then_completes():
    os_c = MockOSActionClient(screens=[Screenshot("s", 1000, 1000)])
    gem = ScriptedGeminiCU([
        CUTurn("clicking", [("click_at", {"x": 500, "y": 500})], False),
        CUTurn("all done", [], True),
    ])
    events = _collect(ComputerUseSession(gem, os_c, SessionPolicy()), "do a thing")
    # one click dispatched, denormalized against 1000x1000
    assert os_c.executed == [{"type": "click", "x": 500, "y": 500, "button": "left", "count": 1}]
    assert events[-1].kind == "done"
    assert any(e.kind == "step" and e.action and e.action["type"] == "click" for e in events)

def test_governor_caps_runaway():
    os_c = MockOSActionClient(screens=[Screenshot("s", 1000, 1000)])
    # never-done model that keeps clicking
    gem = ScriptedGeminiCU([CUTurn("again", [("click_at", {"x": 1, "y": 1})], False)])
    events = _collect(ComputerUseSession(gem, os_c, SessionPolicy(max_steps=3)), "loop")
    assert events[-1].kind == "error" and "max_steps" in events[-1].error
    assert len(os_c.executed) <= 3
```
- [ ] **Step 2: Run → FAIL**
- [ ] **Step 3: Implement**
```python
# agent_host/computer_use/session.py
import hashlib, time
from typing import AsyncIterator, Optional
from agent_host.computer_use.types import Screenshot, SessionPolicy, StepEvent
from agent_host.computer_use.governor import SafetyGovernor
from agent_host.computer_use.translate import translate_call

_HIGH_STAKES = {"run_shell"}
_HIGH_STAKES_HINTS = ("submit", "send", "buy", "purchase", "delete", "password")

def _is_high_stakes(action: dict) -> bool:
    if action.get("type") in _HIGH_STAKES:
        return True
    text = (action.get("text") or "").lower()
    return any(h in text for h in _HIGH_STAKES_HINTS)

class ComputerUseSession:
    def __init__(self, gemini, os_client, policy: SessionPolicy, audit=None):
        self._gem = gemini; self._os = os_client
        self._gov = SafetyGovernor(policy); self._audit = audit
    def stop(self) -> None:
        self._gov.stop()
    async def run(self, task: str) -> AsyncIterator[StepEvent]:
        start = time.monotonic(); step = 0; history: list = []
        while True:
            shot: Screenshot = await self._os.capture()
            shot_hash = hashlib.sha256(shot.image_b64.encode()).hexdigest()
            ok, reason = self._gov.should_continue(step, time.monotonic() - start, shot_hash)
            if not ok:
                yield StepEvent(kind="error", error=reason); return
            turn = await self._gem.next_actions(task, shot, history)
            if turn.text:
                history.append(("model", turn.text))
            if turn.done and not turn.calls:
                yield StepEvent(kind="done", text=turn.text); return
            for name, args in turn.calls:
                action = translate_call(name, args, shot.width_pt, shot.height_pt)
                if action is None:
                    yield StepEvent(kind="step", text=f"skipped unknown action {name}"); continue
                hs = _is_high_stakes(action)
                if self._audit is not None:
                    self._audit(action)
                result = await self._os.execute(action)
                yield StepEvent(kind="step", text=turn.text, action=action, high_stakes=hs,
                                error="" if result.ok else result.error)
                history.append(("action", action))
            step += 1
```
- [ ] **Step 4: Run → PASS**
- [ ] **Step 5: Commit** — `git commit -am "feat(computer-use): session loop with governor + high-stakes flag"`

---

### Task 6: concrete GeminiCUClient (genai) — structure here, live-verified in Plan 5

**Files:** Create `agent_host/computer_use/gemini_cu.py`; Test `tests/unit/test_computer_use_gemini_cu.py` (parse-only)
**Interfaces:** `GeminiCU(client: genai.Client, model: str = "gemini-2.5-computer-use-preview-10-2025")` implements `next_actions`. Includes a pure `parse_response(resp_obj) -> CUTurn` that's unit-testable against a fake response.

- [ ] **Step 1: Failing test (parse only — no network)**
```python
# tests/unit/test_computer_use_gemini_cu.py
from agent_host.computer_use.gemini_cu import parse_response
from agent_host.computer_use.ports import CUTurn

class _Part:
    def __init__(self, text=None, fc=None): self.text = text; self.function_call = fc
class _FC:
    def __init__(self, name, args): self.name = name; self.args = args
class _Resp:
    def __init__(self, parts): self.candidates = [type("C", (), {"content": type("X", (), {"parts": parts})})]

def test_parse_extracts_text_and_calls():
    r = _Resp([_Part(text="I will click"), _Part(fc=_FC("click_at", {"x": 1, "y": 2}))])
    turn = parse_response(r)
    assert turn.text == "I will click" and turn.calls == [("click_at", {"x": 1, "y": 2})] and not turn.done

def test_parse_done_when_text_only():
    r = _Resp([_Part(text="Finished.")])
    turn = parse_response(r)
    assert turn.done and turn.text == "Finished."
```
- [ ] **Step 2: Run → FAIL**
- [ ] **Step 3: Implement**
```python
# agent_host/computer_use/gemini_cu.py
import base64
from google.genai import types
from agent_host.computer_use.ports import CUTurn
from agent_host.computer_use.types import Screenshot

MODEL = "gemini-2.5-computer-use-preview-10-2025"

_CUSTOM_FUNCTIONS = [
    {"name": "open_app", "description": "Open a macOS application by name",
     "parameters": {"type": "object", "properties": {"name": {"type": "string"}}, "required": ["name"]}},
    {"name": "run_shell", "description": "Run a shell command in zsh",
     "parameters": {"type": "object", "properties": {"command": {"type": "string"}}, "required": ["command"]}},
    {"name": "keyboard_shortcut", "description": "Press a keyboard shortcut, e.g. ['cmd','t']",
     "parameters": {"type": "object", "properties": {"keys": {"type": "array", "items": {"type": "string"}}}, "required": ["keys"]}},
]

def parse_response(resp) -> CUTurn:
    text_parts: list[str] = []; calls: list[tuple[str, dict]] = []
    cand = (resp.candidates or [None])[0]
    parts = getattr(getattr(cand, "content", None), "parts", []) or []
    for p in parts:
        if getattr(p, "text", None): text_parts.append(p.text)
        fc = getattr(p, "function_call", None)
        if fc is not None: calls.append((fc.name, dict(fc.args or {})))
    text = " ".join(text_parts).strip()
    return CUTurn(text=text, calls=calls, done=(len(calls) == 0))

class GeminiCU:
    def __init__(self, client, model: str = MODEL):
        self._client = client; self._model = model
    async def next_actions(self, task: str, screenshot: Screenshot, history: list) -> CUTurn:
        config = types.GenerateContentConfig(tools=[
            types.Tool(computer_use=types.ComputerUse(environment=types.Environment.ENVIRONMENT_BROWSER)),
            types.Tool(function_declarations=_CUSTOM_FUNCTIONS),
        ])
        contents = self._build_contents(task, screenshot, history)
        resp = self._client.models.generate_content(model=self._model, contents=contents, config=config)
        return parse_response(resp)
    def _build_contents(self, task, screenshot, history):
        # First turn: task text + screenshot; later turns include prior function_results.
        # Full multi-turn content assembly is calibrated against the live API in Plan 5.
        img = types.Part.from_bytes(data=base64.b64decode(screenshot.image_b64), mime_type="image/jpeg")
        return [types.Content(role="user", parts=[types.Part(text=task), img])]
```
- [ ] **Step 4: Run → PASS** (parse test). `_build_contents`/the live round-trip is an `⟦ON-DEVICE/LIVE⟧` calibration step in Plan 5.
- [ ] **Step 5: Commit** — `git commit -am "feat(computer-use): concrete GeminiCU client + response parser"`

---

### Task 7: audit EventType + log integration

**Files:** Modify `agent_host/audit_logger.py` (add `COMPUTER_ACTION` to `EventType`); Test `tests/unit/test_computer_use_audit.py`
**Interfaces:** Session's `audit` callback = `lambda action: audit_logger.log_event(EventType.COMPUTER_ACTION, {"action": action})`.

- [ ] **Step 1: Failing test**
```python
# tests/unit/test_computer_use_audit.py
from agent_host.audit_logger import EventType
def test_computer_action_event_exists():
    assert hasattr(EventType, "COMPUTER_ACTION")
    assert str(EventType.COMPUTER_ACTION)
```
- [ ] **Step 2: Run → FAIL**
- [ ] **Step 3: Implement** — add `COMPUTER_ACTION = "computer_action"` to the `EventType` enum in `audit_logger.py`.
- [ ] **Step 4: Run → PASS**
- [ ] **Step 5: Commit** — `git commit -am "feat(computer-use): audit COMPUTER_ACTION event"`

---

## Self-Review
- **Spec coverage (§5.1 Service):** loop (Task 5) ✓, Gemini CU integration + custom functions (Task 6) ✓, coordinate denormalization (Task 1) ✓, action translation (Task 2) ✓, governor caps+loop+kill (Task 4) ✓, audit (Task 7) ✓, step stream (`StepEvent`, Task 3/5) ✓, high-stakes flag (Task 5) ✓. Stateless session object → N concurrent ✓. The OSActionClient *concrete* impl (backend relay) is Plan 3 ✓.
- **Type consistency:** `Screenshot`, `ExecResult`, `CUTurn`, `StepEvent`, `SessionPolicy` defined once (Task 3) and used identically in Tasks 4–6; action dicts match Plan 1's `ComputerAction.decode` keys; `translate_call`/`denormalize` signatures stable across tasks.
- **Placeholders:** none — `_build_contents` multi-turn assembly + predefined-arg names are explicit `⟦LIVE⟧` calibration points (Plan 5), not missing code.
- **Risk:** the exact predefined-function names/arg keys from the live `computer_use` tool (e.g. `key_combination` vs `key_combo`, `from_x` vs `start_x`) must be confirmed against a real response in Plan 5; Task 2/6 tests pin our assumed shape so the calibration is a localized fix.
