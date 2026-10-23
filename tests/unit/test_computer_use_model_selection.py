"""Computer use runs on the model the user selected — never a silent substitute.

Before: every computer-use session was hard-wired to
gemini-2.5-computer-use-preview-10-2025 while the chat used the user's pick
(e.g. gemini-3.8-flash). Owner decision: only the selected model is used; if it
can't do computer use, the task fails with an error naming that model.
"""

from __future__ import annotations

import asyncio
from types import SimpleNamespace

import pytest

from agent_host import main as main_module
from agent_host.computer_use.reasoner import Reasoner, UnsupportedModelError
from agent_host.computer_use.screen_state import parse_screen_state
from agent_host.core.handlers.infrastructure import InfrastructureHandlers
from agent_host.gemini_client import GeminiClient
from agent_host.ipc.protocol import IncomingRequest
from tests.unit.test_computer_use_task_approval import (  # shared harness
    _approval_prompt,
    _start,
    _status_complete,
    _stop,
    _wait_until,
    anyio_backend,  # noqa: F401
    _stub_plan_mode_nlp_classifier,  # noqa: F401
    server_harness,  # noqa: F401
)


@pytest.mark.anyio
@pytest.mark.parametrize("selected", ["gemini-3.8-flash", None])
async def test_session_runs_on_the_selected_model(server_harness, monkeypatch, selected) -> None:  # noqa: F811
    seen: list[str | None] = []

    async def session(self, *, task, client, envelope_request_id,
                      require_in_flight=True, model=None, deep_think=False):
        seen.append(model)
        return {"ok": True, "output": "done", "steps": 1}

    monkeypatch.setattr(InfrastructureHandlers, "run_computer_session", session)
    run_task, server, client, session_id = await _start(server_harness)
    try:
        rid = f"req-cu-model-{selected}"
        params = {"prompt": "use my computer", "session_id": session_id}
        if selected:
            params["model"] = selected
        await server.handlers["prompt"](IncomingRequest(id=rid, method="prompt", params=params), client)
        await _wait_until(lambda: _approval_prompt(client, rid) is not None, what="approval")
        await server.handlers["tool.confirm"](
            IncomingRequest(id="c1", method="tool.confirm",
                            params={"request_id": rid, "approved": True}),
            client,
        )
        await _wait_until(lambda: _status_complete(client, rid), what="complete")
        expected = selected or server_harness.config.model_name
        assert seen == [expected]
        assert "computer-use-preview" not in str(seen)
    finally:
        await _stop(run_task)


@pytest.mark.anyio
@pytest.mark.parametrize("deep_think", [True, False, None])
async def test_session_follows_the_chat_deep_think_toggle(
    server_harness, monkeypatch, deep_think  # noqa: F811
) -> None:
    seen: list[bool] = []

    async def session(self, *, task, client, envelope_request_id,
                      require_in_flight=True, model=None, deep_think=False):
        seen.append(deep_think)
        return {"ok": True, "output": "done", "steps": 1}

    monkeypatch.setattr(InfrastructureHandlers, "run_computer_session", session)
    run_task, server, client, session_id = await _start(server_harness)
    try:
        rid = f"req-cu-deep-think-{deep_think}"
        params = {
            "prompt": "use my computer",
            "session_id": session_id,
            "model": "gemini-3.8-flash",
        }
        if deep_think is not None:
            params["deep_think"] = deep_think
        await server.handlers["prompt"](IncomingRequest(id=rid, method="prompt", params=params), client)
        await _wait_until(lambda: _approval_prompt(client, rid) is not None, what="approval")
        await server.handlers["tool.confirm"](
            IncomingRequest(id="c1", method="tool.confirm",
                            params={"request_id": rid, "approved": True}),
            client,
        )
        await _wait_until(lambda: _status_complete(client, rid), what="complete")
        assert seen == [bool(deep_think)]
    finally:
        await _stop(run_task)


def _state():
    import json
    from pathlib import Path

    fixture = Path(__file__).resolve().parents[1] / "fixtures" / "computer_use"
    payload = json.loads((fixture / "screen_state_textedit.json").read_text(encoding="utf-8"))
    payload["screenshot_png_b64"] = ""
    return parse_screen_state(payload)


def test_reasoner_sends_its_bound_model() -> None:
    calls: list[dict] = []

    class _Client:
        def supports_computer_agent(self, model):
            return True, ""

        async def agent_step_generate(self, contents, **kwargs):
            calls.append(kwargs)
            raise RuntimeError("stop after capturing the call")

    reasoner = Reasoner(_Client(), "gemini-3.8-flash")
    with pytest.raises(RuntimeError):
        asyncio.run(reasoner.next_action("task", _state(), [], []))
    assert calls[0]["model"] == "gemini-3.8-flash"


def test_unsupported_selected_model_is_refused_naming_it() -> None:
    class _Client:
        def supports_computer_agent(self, model):
            return False, f"The selected model '{model}' can't run computer use"

    with pytest.raises(UnsupportedModelError) as info:
        Reasoner(_Client(), "text-embedding-004")
    assert "text-embedding-004" in str(info.value)


def _bare_client(model_name: str, captured: list[str], error=None) -> GeminiClient:
    client = GeminiClient.__new__(GeminiClient)
    client.model_name = model_name
    client.max_retries = 0
    client.retry_delay = 0.0

    async def generate_content(*, model, contents, config):
        captured.append(model)
        if error is not None:
            raise error
        return SimpleNamespace(text="ok")

    client._client = SimpleNamespace(
        aio=SimpleNamespace(models=SimpleNamespace(generate_content=generate_content))
    )
    return client


def test_main_module_still_imports() -> None:
    assert main_module is not None
