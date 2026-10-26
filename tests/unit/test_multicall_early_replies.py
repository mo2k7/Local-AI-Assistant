"""Early serial continuations answer the complete signed Gemini model turn."""
import asyncio
import base64
from pathlib import Path

import pytest
from google.genai import types

from agent_host import main as main_module
from agent_host.config import Config
from agent_host.core.parallel_tools import UNANSWERED_ERROR
from agent_host.gemini_client import GeminiClient
from agent_host.ipc.protocol import IncomingRequest
from agent_host.tools.executor import ToolExecutor
from tests.unit.test_memory_session_history_rpc_regression import (
    _DummyClient, _DummyReloadManager, _FakeServer, _continuation_ready_client,
    _create_test_session, _wait_for_fake_server, _wait_for_request_complete,
)


@pytest.mark.asyncio
@pytest.mark.parametrize("path", ["invalid", "permission_allow", "permission_deny"])
async def test_early_serial_reply_answers_every_signed_call(monkeypatch, tmp_path, path):
    monkeypatch.setenv("AI_AGENT_MEMORY_MASTER_KEY_B64", base64.b64encode(b"m" * 32).decode())
    monkeypatch.setattr(main_module, "_preload_plan_mode_nlp_classifier", lambda _: "test")
    permission = {
        "tool": "manage_notes", "action": "create",
        "resource": {"kind": "note", "value": "fixture-note"},
        "purpose": "Create the specific note requested by the owner.",
        "consequence": "No note will be created if permission is denied.", "scope": "single",
    }
    first = ("files", {"action": "find"}) if path == "invalid" else ("request_permission", permission)
    calls = [first, ("browse_web", {"action": "fetch", "url": "https://example.com/"}),
             ("shell", {"command": "echo must-not-run"})]
    original = types.Content(role="model", parts=[types.Part(
        function_call=types.FunctionCall(name=name, args=args),
        thought_signature=f"signed-call-{index}".encode(),
    ) for index, (name, args) in enumerate(calls)])
    original_dump = original.model_dump()
    continuations, executions, cards = [], [], []

    class Model:
        def __init__(self, **kwargs):
            pass

        def send_prompt_with_tools(self, **kwargs):
            response = types.GenerateContentResponse(candidates=[types.Candidate(content=original)])
            return GeminiClient.__new__(GeminiClient)._parse_response(response)

        def send_continuation(self, **kwargs):
            continuations.append(list(kwargs["contents"]))
            return {"text": "Finished handling this request."}

    def unexpected_execution(self, name, arguments):
        executions.append(name)
        raise AssertionError("No call in this fixture may execute a tool")

    monkeypatch.setattr(ToolExecutor, "execute", unexpected_execution)
    monkeypatch.setattr(main_module, "GeminiClient", _continuation_ready_client(Model))
    import agent_host.ipc.server as server_module
    import agent_host.ipc.hot_reload as reload_module
    monkeypatch.setattr(server_module, "IPCServer", _FakeServer)
    monkeypatch.setattr(reload_module, "init_reload_manager", lambda **_: _DummyReloadManager())
    config = Config(gemini_api_key="test", schemas_dir=Path("schemas").resolve(),
                    audit_log_path=tmp_path / "audit.log", memory_root=tmp_path / "memory",
                    allowed_roots=[tmp_path])
    run = asyncio.create_task(main_module.run_server(config=config, host="127.0.0.1", port=8765,
                                                    verbose=False))
    try:
        server = await _wait_for_fake_server()

        class Client(_DummyClient):
            async def send(self, payload):
                await super().send(payload)
                message = self.sent[-1]
                tool = message.get("tool", {})
                if message.get("type") == "tool_call" and tool.get("status") == "pending":
                    cards.append(tool)
                    assert tool["name"] == "request_permission"
                    assert tool["arguments"] == permission
                    await server.handlers["tool.confirm"](IncomingRequest(
                        id="confirm", method="tool.confirm", params={
                            "request_id": "multi", "approved": path == "permission_allow",
                        }), self)

        client = Client()
        sid = await _create_test_session(server, client)
        await server.handlers["prompt"](IncomingRequest(id="multi", method="prompt", params={
            "prompt": "Handle the supplied request.", "session_id": sid}), client)
        await _wait_for_request_complete(client, "multi")
        assert continuations and executions == []
        model_turn, reply = continuations[0][-2:]
        assert model_turn.model_dump() == original_dump
        assert original.model_dump() == original_dump
        responses = [part.function_response for part in reply.parts]
        assert [response.name for response in responses] == [name for name, _ in calls]
        assert all(response.response == {"ok": False, "output": {"error": UNANSWERED_ERROR}}
                   for response in responses[1:])
        if path == "invalid":
            assert not cards
            assert responses[0].response["ok"] is False
            assert "validation failed" in responses[0].response["output"]["error"]
        else:
            assert len(cards) == 1
            assert responses[0].response["granted"] is (path == "permission_allow")
    finally:
        if _FakeServer.latest:
            _FakeServer.latest.release()
        assert await asyncio.wait_for(run, timeout=5) == main_module.EXIT_SUCCESS
