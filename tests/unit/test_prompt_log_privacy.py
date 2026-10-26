"""Prompt content must not enter ordinary backend diagnostic logs."""

import asyncio
import json
import logging
from pathlib import Path

import pytest

from agent_host import main as main_module
from agent_host.config import Config
from agent_host.ipc.protocol import IncomingRequest
from tests.unit.test_memory_session_history_rpc_regression import (
    _DummyClient,
    _DummyReloadManager,
    _FakeServer,
    _continuation_ready_client,
    _wait_for_fake_server,
    _wait_for_request_complete,
)


@pytest.fixture
def anyio_backend():
    return "asyncio"


@pytest.mark.anyio
@pytest.mark.parametrize("model", [None, "gemini-test-selected"])
@pytest.mark.parametrize("memory_mode", ["off", "on"])
async def test_prompt_logs_contain_metadata_without_conversation_text(
    monkeypatch, tmp_path, caplog, model, memory_mode,
):
    sentinel = "PRIVATE_CEDAR_CONVERSATION_FIXTURE"
    prompt = f"{sentinel}. Do not use tools. Reply briefly."
    received = []

    class Model:
        def __init__(self, **kwargs):
            pass

        def send_prompt_with_tools(self, **kwargs):
            received.append(kwargs["prompt"])
            return {"text": "Acknowledged."}

    monkeypatch.setattr(main_module, "_preload_plan_mode_nlp_classifier", lambda _: "test")
    monkeypatch.setattr(main_module, "GeminiClient", _continuation_ready_client(Model))
    import agent_host.ipc.server as server_module
    import agent_host.ipc.hot_reload as reload_module

    monkeypatch.setattr(server_module, "IPCServer", _FakeServer)
    monkeypatch.setattr(reload_module, "init_reload_manager", lambda **_: _DummyReloadManager())
    caplog.set_level(logging.INFO, logger="agent_host.core.orchestrator")
    config = Config(
        gemini_api_key="test", schemas_dir=Path("schemas").resolve(),
        memory_root=tmp_path / "memory", allowed_roots=[tmp_path],
    )
    task = asyncio.create_task(main_module.run_server(
        config=config, host="127.0.0.1", port=8765, verbose=False,
    ))
    try:
        server = await _wait_for_fake_server()
        client = _DummyClient()
        await server.handlers["session.create"](IncomingRequest(
            id="create", method="session.create", params={"memory_mode": memory_mode},
        ), client)
        session_id = json.loads(client.sent[-1]["result"]["content"])["session_id"]
        params = {"prompt": prompt, "session_id": session_id, "memory_mode": memory_mode}
        if model is not None:
            params["model"] = model
        await server.handlers["prompt"](IncomingRequest(
            id="private-prompt", method="prompt", params=params,
        ), client)
        await _wait_for_request_complete(client, "private-prompt", timeout_seconds=10)
        assert received and sentinel in received[0], "The real prompt must still reach the model"
        assert not any(message.get("error") for message in client.sent)
        assert sentinel not in caplog.text
        assert any(
            record.name == "agent_host.core.orchestrator"
            and f"prompt_chars={len(prompt)}" in record.getMessage()
            for record in caplog.records
        )
    finally:
        if _FakeServer.latest:
            _FakeServer.latest.release()
        assert await asyncio.wait_for(task, timeout=5) == main_module.EXIT_SUCCESS
