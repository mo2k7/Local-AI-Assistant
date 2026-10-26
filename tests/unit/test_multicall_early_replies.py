"""Early serial continuations answer the complete signed Gemini model turn."""
import asyncio
import base64
from pathlib import Path

import pytest
from google.genai import types

from agent_host import main as main_module
from agent_host.config import Config
from agent_host.core.parallel_tools import UNANSWERED_ERROR
from agent_host.core.orchestrator import PromptOrchestrator
from agent_host.contracts.types.result import Success
from agent_host.gemini_client import GeminiClient
from agent_host.ipc.protocol import IncomingRequest
from agent_host.tools.executor import ToolExecutor
from tests.unit.test_memory_session_history_rpc_regression import (
    _DummyClient, _DummyReloadManager, _FakeServer, _continuation_ready_client,
    _create_test_session, _wait_for_fake_server, _wait_for_request_complete,
)


@pytest.mark.asyncio
@pytest.mark.parametrize("path", [
    "invalid", "permission_allow", "permission_deny", "plan_budget", "cu_deny",
    "cu_allow", "read_screen", "shell", "notes",
])
@pytest.mark.parametrize("replay_original", [True, False], ids=["signed", "reconstructed"])
async def test_early_serial_reply_answers_every_signed_call(
    monkeypatch, tmp_path, path, replay_original,
):
    monkeypatch.setenv("AI_AGENT_MEMORY_MASTER_KEY_B64", base64.b64encode(b"m" * 32).decode())
    monkeypatch.setattr(main_module, "_preload_plan_mode_nlp_classifier", lambda _: "test")
    permission = {
        "tool": "manage_notes", "action": "create",
        "resource": {"kind": "note", "value": "fixture-note"},
        "purpose": "Create the specific note requested by the owner.",
        "consequence": "No note will be created if permission is denied.", "scope": "single",
    }
    first = {
        "invalid": ("files", {"action": "find"}),
        "permission_allow": ("request_permission", permission),
        "permission_deny": ("request_permission", permission),
        "plan_budget": ("files", {"action": "find", "query": "*.txt"}),
        "cu_deny": ("computer_use", {"task": "Read the visible page."}),
        "cu_allow": ("computer_use", {"task": "Read the visible page."}),
        "read_screen": ("read_screen", {}),
        "shell": ("shell", {"action": "run", "command": "echo fixture"}),
        "notes": ("manage_notes", {"action": "create", "content": "fixture"}),
    }[path]
    calls = [first, ("browse_web", {"action": "fetch", "url": "https://example.com/"}),
             ("shell", {"command": "echo must-not-run"})]
    original = types.Content(role="model", parts=[types.Part(
        function_call=types.FunctionCall(name=name, args=args),
        thought_signature=f"signed-call-{index}".encode(),
    ) for index, (name, args) in enumerate(calls)])
    original_dump = original.model_dump()
    continuations, executions, cards, plugin_calls, launches = [], [], [], [], []

    class Plugin:
        async def execute(self, arguments, *, ctx):
            plugin_calls.append((first[0], arguments))
            result = Success({"ok": True, "output": "Fixture result"})
            return (result, b"fixture-image") if path == "read_screen" else result

    original_init = PromptOrchestrator.__init__

    def init(self, **kwargs):
        original_init(self, **kwargs)
        if path in {"read_screen", "shell", "notes"}:
            self._async_plugins = {**self._async_plugins, first[0]: Plugin()}
        if path == "plan_budget":
            monkeypatch.setattr(self._pm, "_parse_plan_mode_discovery_budget", lambda: 0)
            monkeypatch.setattr(self._pm, "_should_run_plan_mode_clarification", lambda **_: False)
            monkeypatch.setattr(self._pm, "_prompt_has_actionable_file_operation_intent", lambda _: True)

    monkeypatch.setattr(PromptOrchestrator, "__init__", init)
    if path.startswith("cu_"):
        monkeypatch.setattr(PromptOrchestrator, "_computer_use_unsupported_reason", lambda *_: None)
        from agent_host.core.handlers.infrastructure import InfrastructureHandlers

        async def launch(self, **kwargs):
            launches.append(kwargs)
            return {"ok": True, "output": "Fixture session completed", "steps": 1}

        monkeypatch.setattr(InfrastructureHandlers, "run_computer_session", launch)

    class Model:
        def __init__(self, **kwargs):
            pass

        def send_prompt_with_tools(self, **kwargs):
            response = types.GenerateContentResponse(candidates=[types.Candidate(content=original)])
            parsed = GeminiClient.__new__(GeminiClient)._parse_response(response)
            if not replay_original:
                parsed.pop("model_content", None)
            return parsed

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
                    assert tool["name"] == first[0]
                    assert tool["arguments"] == first[1]
                    await server.handlers["tool.confirm"](IncomingRequest(
                        id="confirm", method="tool.confirm", params={
                            "request_id": "multi", "approved": path in {"permission_allow", "cu_allow"},
                        }), self)

        client = Client()
        sid = await _create_test_session(server, client)
        await server.handlers["prompt"](IncomingRequest(id="multi", method="prompt", params={
            "prompt": "Organize the text files into folders.", "session_id": sid,
            "execution_mode": "plan" if path == "plan_budget" else "direct"}), client)
        await _wait_for_request_complete(client, "multi")
        assert continuations and executions == []
        model_turn, reply = continuations[0][-2:]
        if replay_original:
            assert model_turn.model_dump() == original_dump
        else:
            assert len(model_turn.parts) == 1
            assert model_turn.parts[0].function_call.name == first[0]
        assert original.model_dump() == original_dump
        responses = [part.function_response for part in reply.parts if part.function_response]
        expected_calls = calls if replay_original else calls[:1]
        assert [response.name for response in responses] == [name for name, _ in expected_calls]
        assert all(response.response == {"ok": False, "output": {"error": UNANSWERED_ERROR}}
                   for response in responses[1:])
        if path == "invalid":
            assert not cards
            assert responses[0].response["ok"] is False
            assert "validation failed" in responses[0].response["output"]["error"]
        elif path.startswith("permission_"):
            assert len(cards) == 1
            assert responses[0].response["granted"] is (path == "permission_allow")
        elif path == "plan_budget":
            assert not cards
            assert "Discovery budget" in responses[0].response["output"]["error"]
        elif path.startswith("cu_"):
            assert len(cards) == 1
            assert responses[0].response["ok"] is (path == "cu_allow")
            assert len(launches) == (1 if path == "cu_allow" else 0)
            if launches:
                assert launches[0]["task"] == first[1]["task"]
        else:
            assert plugin_calls == [first]
            assert responses[0].response["ok"] is True
            if path == "read_screen":
                images = [part.inline_data for part in reply.parts if part.inline_data]
                assert len(images) == 1 and images[0].data == b"fixture-image"
        if path not in {"read_screen", "shell", "notes"}:
            assert not plugin_calls
    finally:
        if _FakeServer.latest:
            _FakeServer.latest.release()
        assert await asyncio.wait_for(run, timeout=5) == main_module.EXIT_SUCCESS
