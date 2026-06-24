# Computer-Use — Plan 3: Backend Integration Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: superpowers:subagent-driven-development or superpowers:executing-plans. `- [ ]` checkboxes.

**Goal:** Wire the Plan-2 Service to the real Mac and the conversation: a backend `OSActionClient` that round-trips `computer.capture`/`computer.execute` to the Swift app (Plan 1), the response handlers that resolve those round-trips, a runner that streams the Service's `StepEvent`s to the frontend, and `computer.start`/`computer.stop` RPC entry points.

**Architecture:** Mirrors the existing `screen.capture` round-trip (orchestrator.py:1493 sends `SystemMessage.lifecycle_event` → app replies via RPC → `handle_screen_capture` resolves a `Future`). `BackendOSActionClient.capture()/execute()` send `domain:"computer"` lifecycle events and await `Future`s resolved by new response handlers. A `ComputerUseRunner` drives a `ComputerUseSession` (Plan 2) and forwards each `StepEvent` to the app as `domain:"computer"` events (for progress + the Plan-4 presence overlay).

**Tech Stack:** Python 3.13, asyncio, the project IPC bridge, pytest.

## Global Constraints
- Round-trip pattern is **exactly** the `screen.capture` one — copy it, don't invent.
- `computer.capture`/`computer.execute` requests carry a fresh `request_id`; responses correlate by it; resolve `Future`s in a per-session pending registry (mirror `_pending_screen_captures`).
- Verify: `poetry run pytest tests/unit/test_computer_use_backend_*.py -v`. The Future-correlation logic is unit-testable with a fake IPC bridge; the **real app round-trip** is integration-verified in Plan 5 (`⟦ON-DEVICE⟧`).

---

## File Structure
- Create `agent_host/computer_use/backend_os_client.py` — `BackendOSActionClient` (impl of `OSActionClient`) + `PendingRegistry`.
- Create `agent_host/computer_use/runner.py` — `ComputerUseRunner` (drives a session, forwards events, owns stop).
- Modify `agent_host/core/handlers/infrastructure.py` — `handle_computer_capture_response`, `handle_computer_execute_response`, `handle_computer_start`, `handle_computer_stop`.
- Modify `agent_host/main.py` — register the 4 handlers; construct `GeminiCU` + wire the runner.
- Tests under `tests/unit/`.

---

### Task 1: PendingRegistry (request_id → Future correlation)

**Files:** Create `agent_host/computer_use/backend_os_client.py` (registry part); Test `tests/unit/test_computer_use_backend_registry.py`
**Interfaces:** `PendingRegistry` with `new(self) -> tuple[str, asyncio.Future]`, `resolve(self, request_id: str, value: dict) -> bool`, `cancel_all(self)`.

- [ ] **Step 1: Failing test**
```python
# tests/unit/test_computer_use_backend_registry.py
import asyncio
from agent_host.computer_use.backend_os_client import PendingRegistry

def test_new_then_resolve():
    async def go():
        reg = PendingRegistry()
        rid, fut = reg.new()
        assert reg.resolve(rid, {"ok": True}) is True
        return await fut
    assert asyncio.run(go()) == {"ok": True}

def test_resolve_unknown_is_false():
    assert PendingRegistry().resolve("nope", {}) is False
```
- [ ] **Step 2: Run → FAIL**
- [ ] **Step 3: Implement**
```python
# agent_host/computer_use/backend_os_client.py
import asyncio, uuid
from agent_host.computer_use.types import Screenshot, ExecResult

class PendingRegistry:
    def __init__(self) -> None:
        self._pending: dict[str, asyncio.Future] = {}
    def new(self) -> tuple[str, asyncio.Future]:
        rid = uuid.uuid4().hex
        fut: asyncio.Future = asyncio.get_event_loop().create_future()
        self._pending[rid] = fut
        return rid, fut
    def resolve(self, request_id: str, value: dict) -> bool:
        fut = self._pending.pop(request_id, None)
        if fut is None or fut.done(): return False
        fut.set_result(value); return True
    def cancel_all(self) -> None:
        for fut in self._pending.values():
            if not fut.done(): fut.cancel()
        self._pending.clear()
```
- [ ] **Step 4: Run → PASS** · **Step 5: Commit** — `git commit -am "feat(computer-use): pending request registry"`

---

### Task 2: BackendOSActionClient

**Files:** Modify `agent_host/computer_use/backend_os_client.py`; Test `tests/unit/test_computer_use_backend_client.py`
**Interfaces:** `BackendOSActionClient(send_request, registry)` implements `OSActionClient`. `send_request: Callable[[str, str, dict], Awaitable[None]]` = `(action, request_id, payload) -> None` (sends the lifecycle event). `capture()`/`execute()` correlate via `registry` with a timeout.

- [ ] **Step 1: Failing test** (fake sender resolves the future synchronously)
```python
# tests/unit/test_computer_use_backend_client.py
import asyncio
from agent_host.computer_use.backend_os_client import BackendOSActionClient, PendingRegistry
from agent_host.computer_use.types import Screenshot, ExecResult

def test_capture_round_trip():
    reg = PendingRegistry(); sent = []
    async def sender(action, rid, payload):
        sent.append((action, payload))
        reg.resolve(rid, {"image_data": "img", "width_pt": 100, "height_pt": 50, "error": ""})
    c = BackendOSActionClient(sender, reg)
    shot = asyncio.run(c.capture())
    assert isinstance(shot, Screenshot) and shot.image_b64 == "img" and shot.width_pt == 100
    assert sent[0][0] == "capture"

def test_execute_round_trip():
    reg = PendingRegistry()
    async def sender(action, rid, payload):
        reg.resolve(rid, {"ok": True, "error": ""})
    c = BackendOSActionClient(sender, reg)
    r = asyncio.run(c.execute({"type": "click", "x": 1, "y": 2}))
    assert isinstance(r, ExecResult) and r.ok
```
- [ ] **Step 2: Run → FAIL**
- [ ] **Step 3: Implement** (append to `backend_os_client.py`)
```python
class BackendOSActionClient:
    def __init__(self, send_request, registry: PendingRegistry, timeout: float = 30.0):
        self._send = send_request; self._reg = registry; self._timeout = timeout
    async def capture(self) -> Screenshot:
        rid, fut = self._reg.new()
        await self._send("capture", rid, {"request_id": rid})
        data = await asyncio.wait_for(fut, self._timeout)
        if data.get("error"):
            return Screenshot(image_b64="", width_pt=0, height_pt=0)
        return Screenshot(image_b64=data.get("image_data", ""),
                          width_pt=int(data.get("width_pt", 0)), height_pt=int(data.get("height_pt", 0)),
                          ocr_text=data.get("ocr_text", ""))
    async def execute(self, action: dict) -> ExecResult:
        rid, fut = self._reg.new()
        await self._send("execute", rid, {"request_id": rid, "action": action})
        data = await asyncio.wait_for(fut, self._timeout)
        return ExecResult(ok=bool(data.get("ok")), error=data.get("error", ""))
```
- [ ] **Step 4: Run → PASS** · **Step 5: Commit** — `git commit -am "feat(computer-use): BackendOSActionClient round-trip"`

---

### Task 3: ComputerUseRunner (drive session + forward events)

**Files:** Create `agent_host/computer_use/runner.py`; Test `tests/unit/test_computer_use_runner.py`
**Interfaces:** `ComputerUseRunner(session_factory, emit)`. `session_factory: Callable[[], ComputerUseSession]`; `emit: Callable[[StepEvent], Awaitable[None]]` (forwards to the app). `async def run(self, task: str)`; `def stop(self)`.

- [ ] **Step 1: Failing test**
```python
# tests/unit/test_computer_use_runner.py
import asyncio
from agent_host.computer_use.runner import ComputerUseRunner
from agent_host.computer_use.session import ComputerUseSession
from agent_host.computer_use.ports import MockOSActionClient, ScriptedGeminiCU, CUTurn
from agent_host.computer_use.types import Screenshot, SessionPolicy

def test_runner_forwards_all_events():
    emitted = []
    async def emit(ev): emitted.append(ev)
    def factory():
        os_c = MockOSActionClient([Screenshot("s", 1000, 1000)])
        gem = ScriptedGeminiCU([CUTurn("c", [("click_at", {"x": 1, "y": 1})], False), CUTurn("done", [], True)])
        return ComputerUseSession(gem, os_c, SessionPolicy())
    asyncio.run(ComputerUseRunner(factory, emit).run("t"))
    assert [e.kind for e in emitted][-1] == "done"
    assert any(e.kind == "step" for e in emitted)
```
- [ ] **Step 2: Run → FAIL**
- [ ] **Step 3: Implement**
```python
# agent_host/computer_use/runner.py
from agent_host.computer_use.session import ComputerUseSession

class ComputerUseRunner:
    def __init__(self, session_factory, emit):
        self._factory = session_factory; self._emit = emit; self._session = None
    def stop(self) -> None:
        if self._session is not None: self._session.stop()
    async def run(self, task: str) -> None:
        self._session = self._factory()
        async for event in self._session.run(task):
            await self._emit(event)
```
- [ ] **Step 4: Run → PASS** · **Step 5: Commit** — `git commit -am "feat(computer-use): runner forwards step events"`

---

### Task 4: response handlers + start/stop RPC (mirror handle_screen_capture)

**Files:** Modify `agent_host/core/handlers/infrastructure.py`
**Interfaces:** Consumes `PendingRegistry`, `BackendOSActionClient`, `ComputerUseRunner`, `GeminiCU`. Produces handlers registered in Task 5.

- [ ] **Step 1: Implement** — add to the infrastructure handler class (the registry + runner are held per the orchestrator's session; follow how `_pending_screen_captures` is stored):

```python
    # request senders (lifecycle events to the app)
    async def _computer_send(self, client, action: str, request_id: str, payload: dict) -> None:
        from agent_host.contracts.types.ipc_messages import SystemMessage
        await self._ipc_bridge.send_request_message(
            client=client, request_id=request_id,
            payload=SystemMessage.lifecycle_event(
                request_id, domain="computer", action=action, payload=payload).to_bytes(),
            require_in_flight=True)

    async def handle_computer_capture_response(self, request, client) -> None:
        from agent_host.contracts.types.ipc_messages import ResultMessage
        self._computer_registry.resolve(request.params.get("request_id"), {
            "image_data": request.params.get("image_data", ""),
            "width_pt": request.params.get("width_pt", 0),
            "height_pt": request.params.get("height_pt", 0),
            "error": request.params.get("error", ""),
        })
        await client.send(ResultMessage.create(request.id, "ok").to_bytes())

    async def handle_computer_execute_response(self, request, client) -> None:
        from agent_host.contracts.types.ipc_messages import ResultMessage
        self._computer_registry.resolve(request.params.get("request_id"), {
            "ok": request.params.get("ok", False), "error": request.params.get("error", ""),
        })
        await client.send(ResultMessage.create(request.id, "ok").to_bytes())

    async def handle_computer_start(self, request, client) -> None:
        from agent_host.contracts.types.ipc_messages import ResultMessage, SystemMessage
        from agent_host.computer_use.backend_os_client import BackendOSActionClient, PendingRegistry
        from agent_host.computer_use.session import ComputerUseSession
        from agent_host.computer_use.runner import ComputerUseRunner
        from agent_host.computer_use.types import SessionPolicy
        task = request.params.get("task", "")
        self._computer_registry = PendingRegistry()
        os_client = BackendOSActionClient(
            lambda a, rid, p: self._computer_send(client, a, rid, p), self._computer_registry)
        audit_cb = lambda action: self._audit_logger.log_event("computer_action", {"action": action})
        def factory():
            return ComputerUseSession(self._gemini_cu, os_client, SessionPolicy(), audit=audit_cb)
        async def emit(ev):
            await client.send(SystemMessage.lifecycle_event(
                request.id, domain="computer",
                action=("done" if ev.kind == "done" else "error" if ev.kind == "error" else "step"),
                payload={"text": ev.text, "action": ev.action, "high_stakes": ev.high_stakes, "error": ev.error}).to_bytes())
        self._computer_runner = ComputerUseRunner(factory, emit)
        await client.send(ResultMessage.create(request.id, "started").to_bytes())
        await self._computer_runner.run(task)

    async def handle_computer_stop(self, request, client) -> None:
        from agent_host.contracts.types.ipc_messages import ResultMessage
        if getattr(self, "_computer_runner", None): self._computer_runner.stop()
        self._computer_registry.cancel_all()
        await client.send(ResultMessage.create(request.id, "stopped").to_bytes())
```
(Add `self._computer_registry`, `self._computer_runner`, `self._gemini_cu` init in `__init__`; `_gemini_cu` is injected in Task 5.)

- [ ] **Step 2: Compile/import check** — `poetry run python -c "import agent_host.core.handlers.infrastructure"` → no error.
- [ ] **Step 3: Commit** — `git commit -am "feat(computer-use): backend computer.* handlers + start/stop"`

---

### Task 5: register handlers + construct GeminiCU (composition)

**Files:** Modify `agent_host/main.py`
**Interfaces:** Consumes the handlers (Task 4) + `GeminiCU` (Plan 2 Task 6).

- [ ] **Step 1: Implement** — near the other `register_handler` calls (main.py:1568):
```python
    server.register_handler("computer.capture_response", infra.handle_computer_capture_response)
    server.register_handler("computer.execute_response", infra.handle_computer_execute_response)
    server.register_handler("computer.start", infra.handle_computer_start)
    server.register_handler("computer.stop", infra.handle_computer_stop)
```
And where the Gemini client is constructed, build the CU client and hand it to `infra`:
```python
    from agent_host.computer_use.gemini_cu import GeminiCU
    infra._gemini_cu = GeminiCU(gemini_client._client)  # reuse the existing genai.Client
```
- [ ] **Step 2: Verify registration** — `poetry run python -c "import agent_host.main"` imports cleanly; (or a unit test asserting the handler names appear in a registry stub).
- [ ] **Step 3: ⟦ON-DEVICE/LIVE⟧** — with the app running + a real key, send `computer.start{task:"open Safari and go to example.com"}`; confirm the app receives `computer`/`capture` + `execute` events, the cursor moves, and `computer`/`step`/`done` events stream back. (Full E2E is Plan 5.)
- [ ] **Step 4: Commit** — `git commit -am "feat(computer-use): register computer.* handlers + GeminiCU"`

---

### Task 6: agent-facing `computer_use` tool (optional wrapper)

**Files:** Create `agent_host/adapters/tools/computer_use/plugin.py`; Test `tests/unit/test_computer_use_tool.py`
**Interfaces:** A `ToolPlugin` (`name="computer_use"`, `input_schema={task}`) whose `execute` triggers `computer.start` semantics so the *agent* can choose to drive the computer. (For v1 this can simply validate + return a marker that the orchestrator turns into a `computer.start`; the heavy loop stays in the handler.)

- [ ] **Step 1: Failing test** (schema only)
```python
# tests/unit/test_computer_use_tool.py
from agent_host.adapters.tools.computer_use.plugin import ComputerUsePlugin
def test_schema_requires_task():
    p = ComputerUsePlugin()
    assert p.name == "computer_use"
    assert "task" in p.input_schema["required"]
```
- [ ] **Step 2: Run → FAIL**
- [ ] **Step 3: Implement** the plugin (mirror `open_item/plugin.py` shape: `name`, `description`, `input_schema`, `execute(arguments) -> Result`). `execute` returns `Success({"delegate": "computer.start", "task": arguments["task"]})`.
- [ ] **Step 4: Run → PASS**; register it in main.py composition (`tool_executor.register(ComputerUsePlugin())`).
- [ ] **Step 5: Commit** — `git commit -am "feat(computer-use): computer_use tool wrapper"`

---

## Self-Review
- **Spec coverage (§5.5 integration, §6 interfaces):** `OSActionClient` concrete impl (Tasks 1–2) ✓, response handlers (Task 4) ✓, step streaming to frontend (Task 3+4 `emit`) ✓, `computer.start`/`stop` (Task 4) ✓, agent-facing tool (Task 6) ✓, audit wired (Task 4) ✓. Path = app↔backend↔Service per spec §6 ✓.
- **Type consistency:** `BackendOSActionClient` satisfies the Plan-2 `OSActionClient` protocol (`capture()->Screenshot`, `execute(dict)->ExecResult`); `emit(StepEvent)` matches `ComputerUseSession.run` yield type; `PendingRegistry.resolve` value dicts match what the handlers write and the client reads.
- **Placeholders:** none — IPC-bound steps are explicit `⟦ON-DEVICE/LIVE⟧` integration gates; the registry/client/runner logic is fully unit-tested.
- **Risk:** `self._ipc_bridge` / `self._audit_logger` attribute names on the infra handler must match the real class — confirm against infrastructure.py before Task 4 (the `screen.capture` handler shows the exact bridge attr).
