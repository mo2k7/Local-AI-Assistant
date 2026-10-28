# tests/unit/test_computer_use_task_approval.py
"""Session-level approval for ``computer_use`` on the REAL server wiring.

``computer_use`` is on the mandatory-confirmation path: the orchestrator parks
the tool call on the existing ``_pending_tool_confirmations`` /
``awaiting_approval`` / ``tool.confirm`` mechanism BEFORE its interception
launches a session. Approved → exactly one session launches and the chain
continues. Denied / timed out → no session, and the model is told. The brakes
(computer.stop / ⌘⌥Esc, disconnect) deny a pending task approval immediately.
"""

from __future__ import annotations

import asyncio
import base64
import json
import time
from pathlib import Path
from types import SimpleNamespace

import pytest
from google.genai import types

from agent_host import main as main_module
from agent_host.config import Config
from agent_host.core.handlers.infrastructure import InfrastructureHandlers
from agent_host.ipc.protocol import IncomingRequest
from tests.unit._harness_diagnostics import explain

TASK = "Open Safari and read me the first sentence of the Wikipedia article on mice"


@pytest.fixture
def anyio_backend() -> str:
    return "asyncio"


@pytest.fixture(autouse=True)
def _stub_plan_mode_nlp_classifier(monkeypatch: pytest.MonkeyPatch) -> None:
    monkeypatch.setattr(
        main_module, "_preload_plan_mode_nlp_classifier", lambda _logger: "pytest-stub-model"
    )


class _ComputerUseCallingClient:
    """Fake GeminiClient: the first turn calls computer_use; continuations
    record what the model is told and answer in text."""

    continuation_contents: list[list[types.Content]] = []

    def __init__(self, **kwargs: object) -> None:
        self.model_name = kwargs.get("model_name") or "gemini-test"
        self._client = SimpleNamespace(
            models=SimpleNamespace(
                embed_content=lambda **_k: SimpleNamespace(
                    embeddings=[SimpleNamespace(values=[0.1] * 8)]
                )
            )
        )

    def resolve_text_model(self, requested_model: str | None = None) -> str:
        return requested_model or self.model_name


    @staticmethod
    def _supports_native_deep_think(model_name: str) -> bool:
        return False

    def send_prompt_with_tools(self, **_kwargs: object) -> dict[str, object]:
        return {"function_call": {"name": "computer_use", "args": {"task": TASK}}}

    def send_continuation(self, **kwargs: object) -> dict[str, object]:
        type(self).continuation_contents.append(list(kwargs.get("contents") or []))
        return {"text": "Final answer from the model."}


class _Streamer:
    async def stream_words(self, _text: str) -> None:
        return None


class _Client:
    _n = 0

    def __init__(self) -> None:
        type(self)._n += 1
        self.address = f"cu-test-client-{type(self)._n}"
        self.sent: list[dict[str, object]] = []

    async def send(self, data: bytes) -> None:
        self.sent.append(json.loads(data.decode("utf-8")))


class _FakeServer:
    latest: "_FakeServer | None" = None

    def __init__(self, host: str = "127.0.0.1", port: int = 8765, **_kw: object) -> None:
        self.host, self.port = host, port
        self.endpoint_url = f"ws://{host}:{port}"
        self.handlers: dict[str, object] = {}
        self._stop = asyncio.Event()
        self.disconnect_handler = None
        self.started = False  # run_server calls start() only after its services started
        _FakeServer.latest = self

    def register_handler(self, method: str, handler) -> None:
        self.handlers[method] = handler

    def set_disconnect_handler(self, handler) -> None:
        self.disconnect_handler = handler

    def create_streaming_handler(self, _client, _request_id: str) -> _Streamer:
        return _Streamer()

    async def start(self) -> None:
        self.started = True

    async def serve_forever(self) -> None:
        await self._stop.wait()

    async def stop(self) -> None:
        return None

    async def broadcast(self, data: bytes) -> None:
        return None

    def release(self) -> None:
        self._stop.set()
        if _FakeServer.latest is self:
            _FakeServer.latest = None


class _ReloadManager:
    version = 1

    async def start(self) -> None:
        return None

    async def stop(self) -> None:
        return None

    def on_reload(self, _cb) -> None:
        return None

    def reload_modules(self, trigger: str):
        return SimpleNamespace(success=True, error=None, trigger=trigger)


async def _wait_until(predicate, timeout: float = 5.0, what: str = "condition") -> None:
    deadline = asyncio.get_running_loop().time() + timeout
    while asyncio.get_running_loop().time() < deadline:
        if predicate():
            return
        await asyncio.sleep(0.01)
    raise TimeoutError(explain(what))


def _approval_prompt(client: _Client, request_id: str) -> dict | None:
    for m in client.sent:
        sysd = m.get("system") if isinstance(m, dict) else None
        if (
            isinstance(sysd, dict)
            and sysd.get("domain") == "computer"
            and sysd.get("action") == "approval_request"
            and m.get("id") == request_id
        ):
            return sysd.get("payload")
    return None


def _status_complete(client: _Client, request_id: str) -> bool:
    return any(
        m.get("id") == request_id and m.get("type") == "status" and m.get("status") == "complete"
        for m in client.sent
    )


def _computer_use_function_responses() -> list[dict]:
    out: list[dict] = []
    for contents in _ComputerUseCallingClient.continuation_contents:
        for content in contents:
            for part in content.parts or []:
                fr = getattr(part, "function_response", None)
                if fr is not None and fr.name == "computer_use":
                    out.append(dict(fr.response or {}))
    return out


@pytest.fixture
def server_harness(monkeypatch, tmp_path: Path):
    monkeypatch.setenv(
        "AI_AGENT_MEMORY_MASTER_KEY_B64", base64.b64encode(b"c" * 32).decode("ascii")
    )
    _ComputerUseCallingClient.continuation_contents = []
    monkeypatch.setattr(main_module, "GeminiClient", _ComputerUseCallingClient)
    import agent_host.ipc.hot_reload as hot_reload_module
    import agent_host.ipc.server as server_module

    monkeypatch.setattr(server_module, "IPCServer", _FakeServer)
    monkeypatch.setattr(hot_reload_module, "init_reload_manager", lambda **_k: _ReloadManager())

    launches: list[dict] = []

    async def fake_session(
        self, *, task, client, envelope_request_id, require_in_flight=True, model=None,
        deep_think=False,
    ):
        launches.append({"task": task, "envelope": envelope_request_id})
        return {"ok": True, "output": "Read it on screen: mice are small rodents.", "steps": 3}

    monkeypatch.setattr(InfrastructureHandlers, "run_computer_session", fake_session)
    config = Config(
        gemini_api_key="test-key",
        schemas_dir=Path(__file__).resolve().parents[2] / "schemas",
        audit_log_path=tmp_path / "audit" / "audit.log",
        memory_root=tmp_path / "memory",
        allowed_roots=[tmp_path],
    )
    return SimpleNamespace(config=config, launches=launches)


async def _start(harness, *, mid_startup: bool = False):
    """The real run_server, ready the way a real client finds it: after server.start(), which
    run_server calls only once the mission, usage and Inbox services started. ``mid_startup``
    goes in as soon as handlers exist instead (tests of a backend robust to an early caller)."""
    run_task = asyncio.create_task(
        main_module.run_server(config=harness.config, host="127.0.0.1", port=8765, verbose=False)
    )
    await _wait_until(
        lambda: _FakeServer.latest is not None and bool(_FakeServer.latest.handlers)
        and (mid_startup or _FakeServer.latest.started),
        timeout=30.0, what="the backend to start",
    )
    server = _FakeServer.latest
    assert server is not None
    client = _Client()
    await server.handlers["session.create"](
        IncomingRequest(id="req-create", method="session.create", params={"memory_mode": "off"}),
        client,
    )
    session_id = str(json.loads(client.sent[-1]["result"]["content"])["session_id"])
    client.sent.clear()
    return run_task, server, client, session_id


async def _stop(run_task) -> None:
    latest = _FakeServer.latest
    if latest is not None:
        latest.release()
    assert await asyncio.wait_for(run_task, timeout=5.0) == main_module.EXIT_SUCCESS


async def _prompt(server, client, session_id, request_id):
    await server.handlers["prompt"](
        IncomingRequest(
            id=request_id,
            method="prompt",
            params={"prompt": "use my computer to read about mice", "session_id": session_id},
        ),
        client,
    )


@pytest.mark.anyio
async def test_task_approved_launches_exactly_one_session(server_harness) -> None:
    run_task, server, client, session_id = await _start(server_harness)
    try:
        rid = "req-cu-approve"
        await _prompt(server, client, session_id, rid)
        await _wait_until(lambda: _approval_prompt(client, rid) is not None, what="approval prompt")
        prompt = _approval_prompt(client, rid)
        assert prompt["approval_id"] == rid and prompt["kind"] == "task"
        assert prompt["summary"].startswith(TASK + "\n\nRequested permissions:")
        assert server_harness.launches == []  # nothing runs before the user answers
        assert any(m.get("status") == "awaiting_approval" for m in client.sent)

        await server.handlers["tool.confirm"](
            IncomingRequest(id="c1", method="tool.confirm",
                            params={"request_id": rid, "approved": True}),
            client,
        )
        await _wait_until(lambda: _status_complete(client, rid), what="request complete")

        assert server_harness.launches == [{"task": TASK, "envelope": rid}]
        responses = _computer_use_function_responses()
        assert responses and responses[-1]["ok"] is True
        # the chain CONTINUED to a model answer (computer_use never hits the
        # destructive-tool terminal path at the end of the tool loop)
        results = [m for m in client.sent if m.get("type") == "result" and m.get("id") == rid]
        assert results and "Final answer from the model." in json.dumps(results[-1])
    finally:
        await _stop(run_task)


@pytest.mark.anyio
async def test_task_denied_launches_nothing_and_model_is_told(server_harness) -> None:
    run_task, server, client, session_id = await _start(server_harness)
    try:
        rid = "req-cu-deny"
        await _prompt(server, client, session_id, rid)
        await _wait_until(lambda: _approval_prompt(client, rid) is not None, what="approval prompt")
        await server.handlers["tool.confirm"](
            IncomingRequest(id="c2", method="tool.confirm",
                            params={"request_id": rid, "approved": False}),
            client,
        )
        await _wait_until(lambda: _status_complete(client, rid), what="request complete")

        assert server_harness.launches == []
        responses = _computer_use_function_responses()
        assert responses, "the model was never told"
        assert responses[0]["ok"] is False
        assert "DENIED" in responses[0]["output"] and "NOT operated" in responses[0]["output"]
        assert responses[0]["actions_executed"] == 0
        resolved = [
            m["system"]["payload"] for m in client.sent
            if (m.get("system") or {}).get("action") == "approval_resolved"
        ]
        assert resolved == [{"approval_id": rid, "decision": "denied"}]
    finally:
        await _stop(run_task)


@pytest.mark.anyio
async def test_task_approval_timeout_launches_nothing_and_model_is_told(server_harness) -> None:
    run_task, server, client, session_id = await _start(server_harness)
    try:
        infra = server.handlers["prompt"].__self__
        infra._orchestrator._confirmation_timeout_seconds = 0.2
        rid = "req-cu-timeout"
        await _prompt(server, client, session_id, rid)
        await _wait_until(lambda: _status_complete(client, rid), what="request complete")

        assert server_harness.launches == []
        responses = _computer_use_function_responses()
        assert responses and responses[0]["ok"] is False
        assert "timed out" in responses[0]["output"]
        assert infra._pending_tool_confirmations == {}
    finally:
        await _stop(run_task)


@pytest.mark.anyio
async def test_kill_switch_denies_pending_task_approval_immediately(server_harness) -> None:
    run_task, server, client, session_id = await _start(server_harness)
    try:
        infra = server.handlers["prompt"].__self__
        assert infra._orchestrator._confirmation_timeout_seconds >= 30  # would hang if not denied
        rid = "req-cu-kill"
        await _prompt(server, client, session_id, rid)
        await _wait_until(lambda: _approval_prompt(client, rid) is not None, what="approval prompt")
        t0 = time.monotonic()
        await server.handlers["computer.stop"](
            IncomingRequest(id="stop-1", method="computer.stop", params={}), client
        )
        await _wait_until(lambda: _status_complete(client, rid), timeout=3.0, what="completion")
        assert time.monotonic() - t0 < 2.0
        assert server_harness.launches == []
        assert infra._pending_tool_confirmations == {}
        assert infra._orchestrator._computer_use_task_approvals == {}
        responses = _computer_use_function_responses()
        assert responses and "DENIED" in responses[0]["output"]
    finally:
        await _stop(run_task)


@pytest.mark.anyio
async def test_disconnect_denies_pending_task_approval(server_harness) -> None:
    run_task, server, client, session_id = await _start(server_harness)
    try:
        infra = server.handlers["prompt"].__self__
        rid = "req-cu-disconnect"
        await _prompt(server, client, session_id, rid)
        await _wait_until(lambda: _approval_prompt(client, rid) is not None, what="approval prompt")
        await server.disconnect_handler(client)
        await _wait_until(
            lambda: rid not in infra._active_prompt_tasks
            or infra._active_prompt_tasks[rid].done(),
            timeout=3.0, what="prompt task to end",
        )
        assert server_harness.launches == []
        assert infra._pending_tool_confirmations == {}
        assert infra._orchestrator._computer_use_task_approvals == {}
    finally:
        await _stop(run_task)


class _RetryingClient(_ComputerUseCallingClient):
    """After the first refusal the model tries computer_use AGAIN."""

    retries_left = 1

    def send_continuation(self, **kwargs: object) -> dict[str, object]:
        type(self).continuation_contents.append(list(kwargs.get("contents") or []))
        if type(self).retries_left > 0:
            type(self).retries_left -= 1
            return {"function_call": {"name": "computer_use", "args": {"task": TASK}}}
        return {"text": "Okay, I will not use the computer."}


@pytest.mark.anyio
async def test_denied_task_is_not_re_prompted_in_the_same_request(
    server_harness, monkeypatch
) -> None:
    _RetryingClient.retries_left = 1
    _RetryingClient.continuation_contents = []
    monkeypatch.setattr(main_module, "GeminiClient", _RetryingClient)
    run_task, server, client, session_id = await _start(server_harness)
    try:
        rid = "req-cu-retry"
        await _prompt(server, client, session_id, rid)
        await _wait_until(lambda: _approval_prompt(client, rid) is not None, what="approval prompt")
        await server.handlers["tool.confirm"](
            IncomingRequest(id="c3", method="tool.confirm",
                            params={"request_id": rid, "approved": False}),
            client,
        )
        await _wait_until(lambda: _status_complete(client, rid), what="request complete")
        prompts = [
            m for m in client.sent
            if (m.get("system") or {}).get("action") == "approval_request"
        ]
        assert len(prompts) == 1  # the retry was refused without asking again
        assert server_harness.launches == []
        last_contents = _RetryingClient.continuation_contents[-1]
        refusals = [
            dict(p.function_response.response)
            for c in last_contents for p in (c.parts or [])
            if getattr(p, "function_response", None) is not None
            and p.function_response.name == "computer_use"
        ]
        assert len(refusals) == 2 and all(r["ok"] is False for r in refusals)
    finally:
        await _stop(run_task)


@pytest.mark.anyio
async def test_unsupported_model_is_refused_before_any_approval_prompt(
    server_harness, monkeypatch
) -> None:
    reason = "The selected model 'tts-1' can't run computer use: it needs image input"
    monkeypatch.setattr(
        _ComputerUseCallingClient, "supports_computer_agent",
        lambda self, model: (False, reason), raising=False,
    )
    run_task, server, client, session_id = await _start(server_harness)
    try:
        rid = "req-cu-unsupported"
        await _prompt(server, client, session_id, rid)
        await _wait_until(lambda: _status_complete(client, rid), what="request complete")
        assert _approval_prompt(client, rid) is None  # the owner is never asked
        assert server_harness.launches == []
        responses = _computer_use_function_responses()
        assert responses and responses[0]["ok"] is False
        assert reason in responses[0]["output"] and "NOT operated" in responses[0]["output"]
    finally:
        await _stop(run_task)


@pytest.mark.anyio
@pytest.mark.parametrize("approved", [True, False], ids=["allow", "deny"])
async def test_corrected_scope_reaches_owner_approval_without_clearing_a_real_denial(
    server_harness, monkeypatch, approved
) -> None:
    """A malformed scope is repairable input, not an owner's sticky refusal."""
    corrected = {
        "task": TASK,
        "scope": {"mode": "research", "hosts": ["en.wikipedia.org"]},
        "save_progress": True,
    }
    attempts = iter([
        {**corrected, "scope": {**corrected["scope"], "apps": ["Safari"]}},
        {**corrected, "scope": {**corrected["scope"], "apps": ["com.apple.Safari"]}},
        corrected,
        *([] if approved else [corrected]),
    ])

    def next_response():
        arguments = next(attempts, None)
        if arguments is None:
            return {"text": "Final answer from the model."}
        return {"function_call": {"name": "computer_use", "args": arguments}}

    def continuation(self, **kwargs):
        type(self).continuation_contents.append(list(kwargs.get("contents") or []))
        return next_response()

    monkeypatch.setattr(
        _ComputerUseCallingClient, "send_prompt_with_tools", lambda self, **kwargs: next_response()
    )
    monkeypatch.setattr(_ComputerUseCallingClient, "send_continuation", continuation)

    async def scoped_session(
        self, *, task, client, envelope_request_id, require_in_flight=True, model=None,
        scope=None, save_progress=False, resume_id=None, deep_think=False,
    ):
        server_harness.launches.append({
            "task": task, "scope": scope, "save_progress": save_progress,
            "resume_id": resume_id,
        })
        return {"ok": True, "output": "Read it on screen.", "steps": 1}

    monkeypatch.setattr(InfrastructureHandlers, "run_computer_session", scoped_session)
    run_task, server, client, session_id = await _start(server_harness)
    try:
        rid = "req-cu-correct-scope"
        await _prompt(server, client, session_id, rid)
        await _wait_until(
            lambda: _approval_prompt(client, rid) is not None or _status_complete(client, rid),
            what="corrected scope approval",
        )
        prompt = _approval_prompt(client, rid)
        assert prompt is not None, "invalid scope permanently suppressed the corrected approval"
        assert "en.wikipedia.org" in prompt["summary"]
        assert "Save encrypted task progress" in prompt["summary"]
        assert server_harness.launches == []

        validation_failures = [
            m["tool"] for m in client.sent
            if m.get("type") == "tool_call" and m.get("tool", {}).get("status") == "failed"
        ]
        assert len(validation_failures) == 2
        assert "bundle identifiers" in validation_failures[0]["error"]
        assert "document editing resources" in validation_failures[1]["error"]
        assert all("Not approved" not in failure["error"] for failure in validation_failures)

        await server.handlers["tool.confirm"](
            IncomingRequest(
                id="confirm-corrected-scope", method="tool.confirm",
                params={"request_id": rid, "approved": approved},
            ),
            client,
        )
        await _wait_until(lambda: _status_complete(client, rid), what="request complete")
        prompts = [
            m for m in client.sent
            if (m.get("system") or {}).get("action") == "approval_request"
        ]
        assert len(prompts) == 1
        if approved:
            assert server_harness.launches == [{
                "task": TASK,
                "scope": {
                    "mode": "research", "hosts": ["en.wikipedia.org"],
                    "apps": [], "windows": [],
                },
                "save_progress": True, "resume_id": None,
            }]
        else:
            assert server_harness.launches == []
            responses = _computer_use_function_responses()
            assert "DENIED" in responses[-1]["output"]
    finally:
        await _stop(run_task)
