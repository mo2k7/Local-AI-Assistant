"""Actual prompt dispatch over local IPC; scripted model, temporary stores, no app."""

import asyncio
import json

import pytest

from agent_host.core import orchestrator as module
from tests.unit.test_ipc_regression_flows import (
    _create_session_via_socket,
    _read_result_for_request,
    _read_until_complete,
    _running_server,
    _send_request,
)


class Model:
    def __init__(self, **_):
        pass

    def send_prompt_with_tools(self, **_):
        return {"function_call": {"name": "files", "args": {"action": "find", "query": "fixture"}}}

    def send_continuation(self, **_):
        return {"text": "Fixture device operation completed."}


@pytest.mark.asyncio
@pytest.mark.parametrize(
    "outcome,stage",
    [
        ("cancel", "send"),
        ("cancel", "reply"),
        ("error", "send"),
        ("timeout", "send"),
        ("timeout", "reply"),
        ("success", "reply"),
    ],
)
async def test_actual_mobile_prompt_releases_proxy_at_every_exit(
    monkeypatch, tmp_path, outcome, stage
):
    instances = []
    init = module.PromptOrchestrator.__init__

    def capture(self, *args, **kwargs):
        init(self, *args, **kwargs)
        instances.append(self)

    monkeypatch.setattr(module.PromptOrchestrator, "__init__", capture)
    monkeypatch.setattr(
        module,
        "_DEVICE_PROXY_TIMEOUT_SECONDS",
        0.03 if outcome == "timeout" else 30.0,
        raising=False,
    )
    entered = asyncio.Event()
    observed = []
    async with _running_server(monkeypatch, tmp_path, Model) as (reader, writer, _workspace):
        orchestrator = instances[0]
        sid = await _create_session_via_socket(reader, writer)
        await _send_request(
            writer,
            {
                "jsonrpc": "2.0",
                "id": "register-fixture",
                "method": "device.register",
                "params": {
                    "device_id": "fixture",
                    "device_name": "Fixture client",
                    "platform": "ios",
                    "app_version": "1",
                    "capabilities": [],
                    "supported_tools": ["files"],
                },
            },
        )
        await _read_result_for_request(reader, "register-fixture")
        send = orchestrator._ipc_bridge.send_request_message

        async def controlled_send(**kwargs):
            message = json.loads(kwargs["payload"])
            event = message.get("system", {})
            if event.get("action") == "tool_execute_request":
                key = event["payload"]["proxy_key"]
                observed.append((key, orchestrator._pending_tool_proxies[key][1]))
                entered.set()
                if outcome == "error":
                    raise ConnectionError("fixture device transport failure")
                if stage == "send":
                    await asyncio.Event().wait()
            return await send(**kwargs)

        monkeypatch.setattr(orchestrator._ipc_bridge, "send_request_message", controlled_send)
        execute = orchestrator._tool_executor.execute

        def no_local_fallback(tool, arguments):
            assert tool != "files", "A device operation must never execute locally as a fallback"
            return execute(tool, arguments)

        monkeypatch.setattr(orchestrator._tool_executor, "execute", no_local_fallback)
        request = "fixture-mobile-prompt"
        await _send_request(
            writer,
            {
                "jsonrpc": "2.0",
                "id": request,
                "method": "prompt",
                "params": {
                    "prompt": "find fixture files",
                    "model": "gemini-3-flash-preview",
                    "session_id": sid,
                },
            },
        )
        await asyncio.wait_for(entered.wait(), 3)
        if outcome == "cancel":
            await _send_request(
                writer,
                {
                    "jsonrpc": "2.0",
                    "id": "cancel-fixture",
                    "method": "cancel",
                    "params": {"request_id": request},
                },
            )
        elif outcome == "success":
            await _send_request(
                writer,
                {
                    "jsonrpc": "2.0",
                    "id": "device-response",
                    "method": "tool.execute_response",
                    "params": {
                        "proxy_key": observed[0][0],
                        "result": {"status": "success", "files": []},
                    },
                },
            )
        messages = await _read_until_complete(reader, request, timeout_seconds=1)
        assert orchestrator._pending_tool_proxies == {}
        future = observed[0][1]
        if outcome == "success":
            assert future.done() and not future.cancelled()
            assert any(m.get("type") == "result" for m in messages)
        else:
            assert future.cancelled()
        if outcome == "cancel":
            assert any(m.get("error", {}).get("code") == -32800 for m in messages)
