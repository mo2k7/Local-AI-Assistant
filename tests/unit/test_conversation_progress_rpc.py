import asyncio
import base64
import json
from pathlib import Path

import pytest

from agent_host import main as main_module
from agent_host.config import Config
from agent_host.ipc.protocol import IncomingRequest
from tests.unit.test_memory_session_history_rpc_regression import (
    _DummyClient, _DummyReloadManager, _FakeServer, _continuation_ready_client,
    _wait_for_fake_server, _wait_for_request_complete,
)

@pytest.fixture
def anyio_backend():
    return "asyncio"

@pytest.mark.anyio
@pytest.mark.parametrize("interrupt_after_tool", [False, True])
async def test_initial_task_survives_a_followup(monkeypatch, tmp_path, interrupt_after_tool):
    monkeypatch.setenv("AI_AGENT_MEMORY_MASTER_KEY_B64", base64.b64encode(b"p" * 32).decode())
    monkeypatch.setattr(main_module, "_preload_plan_mode_nlp_classifier", lambda _: "test")
    fixture = tmp_path / "fixture.txt"
    fixture.write_text("local continuity probe")
    original = "Inspect the local fixture as part of task ContinuityProbeAlpha."
    state = {"prompts": [], "tool_ok": False}

    class Model:
        def __init__(self, **kwargs):
            pass
        def send_prompt_with_tools(self, **kwargs):
            state["prompts"].append(kwargs["prompt"])
            if len(state["prompts"]) == 1:
                return {"function_call": {"name": "files", "args": {
                    "action": "info", "path": str(fixture)}}}
            return {"text": "Follow-up probe received."}
        def send_continuation(self, **kwargs):
            for content in kwargs["contents"]:
                for part in content.parts or []:
                    response = part.function_response
                    if response is not None and response.name == "files":
                        state["tool_ok"] = response.response.get("ok") is True
            assert state["tool_ok"], "The real file tool must have completed first"
            if interrupt_after_tool:
                raise RuntimeError("Controlled provider failure after completed tool")
            return {"text": "The requested local fixture inspection completed."}

    monkeypatch.setattr(main_module, "GeminiClient", _continuation_ready_client(Model))
    import agent_host.ipc.server as server_module
    import agent_host.ipc.hot_reload as reload_module
    monkeypatch.setattr(server_module, "IPCServer", _FakeServer)
    monkeypatch.setattr(reload_module, "init_reload_manager", lambda **_: _DummyReloadManager())
    config = Config(gemini_api_key="test-key", schemas_dir=Path("schemas").resolve(),
                    memory_root=tmp_path / "memory", allowed_roots=[tmp_path])
    task = asyncio.create_task(main_module.run_server(config=config, host="127.0.0.1", port=8765, verbose=False))
    try:
        server = await _wait_for_fake_server()
        client = _DummyClient()
        await server.handlers["session.create"](IncomingRequest(
            id="probe-create", method="session.create", params={"memory_mode": "on"}), client)
        sid = json.loads(client.sent[-1]["result"]["content"])["session_id"]
        for request_id, prompt in [("probe-initial", original), ("probe-followup", "Did you finish the initial task?")]:
            await server.handlers["prompt"](IncomingRequest(id=request_id, method="prompt", params={
                "prompt": prompt, "session_id": sid, "memory_mode": "on"}), client)
            await _wait_for_request_complete(client, request_id, timeout_seconds=10)
        assert state["tool_ok"]
        assert len(state["prompts"]) == 2
        retained = original in state["prompts"][1]
        print(json.dumps({"interrupted_after_successful_tool": interrupt_after_tool,
                          "memory_mode": "on", "same_session": True,
                          "original_task_in_followup": retained}))
        assert retained, "Persistent-mode follow-up lost the initial request after a successful tool"
        assert "tool:" in state["prompts"][1]
        assert "files: ok=True" in state["prompts"][1]
        assert "22 B" in state["prompts"][1]
    finally:
        latest = _FakeServer.latest
        if latest is not None:
            latest.release()
        assert await asyncio.wait_for(task, timeout=5) == main_module.EXIT_SUCCESS
