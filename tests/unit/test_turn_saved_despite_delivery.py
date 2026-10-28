"""A chat turn is saved even when its final delivery fails.

2026-10-27: a full outbox refused every final result ("Outbox acknowledgement capacity
exceeded"). The orchestrator sent the result first and saved the turn after it, so the refusal
skipped the save: from about 17:50 to 20:38 the owner's messages and their answers never reached
history, and those chats reloaded without them.
"""

from __future__ import annotations

import json

import pytest

from agent_host import main as main_module
from agent_host.core.reliability import TransportError
from agent_host.ipc.protocol import IncomingRequest
from tests.unit.test_computer_use_task_approval import (  # shared harness
    _ComputerUseCallingClient,
    _start,
    _stop,
    _wait_until,
    server_harness,  # noqa: F401  (fixture re-export)
)

QUESTION = "What is the invoice total?"
ANSWER = "The invoice total is 1,284.50."


@pytest.fixture
def anyio_backend() -> str:
    return "asyncio"


class _AnsweringClient(_ComputerUseCallingClient):
    def send_prompt_with_tools(self, **_kwargs: object) -> dict[str, object]:
        return {"text": ANSWER}

    def send_continuation(self, **_kwargs: object) -> dict[str, object]:
        return {"text": ANSWER}


def _is_result(payload: bytes) -> bool:
    try:
        return json.loads(payload).get("type") == "result"
    except ValueError:
        return False


async def _history(server, client, session_id: str) -> list[tuple[str, str]]:
    await server.handlers["session.history_page"](IncomingRequest(
        id="req-history", method="session.history_page",
        params={"session_id": session_id, "direction": "latest", "limit": 20}), client)
    reply = next(m for m in client.sent if m.get("id") == "req-history")
    page = json.loads(reply["result"]["content"])
    return [(m["role"], m["content"]) for m in page["messages"]]


@pytest.mark.anyio
async def test_a_turn_is_saved_even_when_its_final_delivery_fails(server_harness, monkeypatch) -> None:  # noqa: F811
    from agent_host.core.services.ipc_bridge import IPCBridge

    monkeypatch.setattr(main_module, "GeminiClient", _AnsweringClient)
    send = IPCBridge.send_request_message

    async def refusing(self, *, client, request_id, payload, **kwargs):  # type: ignore[no-untyped-def]
        if _is_result(payload):  # what the full outbox did to every final result
            raise TransportError("Outbox acknowledgement capacity exceeded")
        return await send(self, client=client, request_id=request_id, payload=payload, **kwargs)

    monkeypatch.setattr(IPCBridge, "send_request_message", refusing)
    run_task, server, client, _ = await _start(server_harness)
    try:
        await server.handlers["session.create"](IncomingRequest(
            id="req-session", method="session.create", params={"memory_mode": "on"}), client)
        session_id = json.loads(client.sent[-1]["result"]["content"])["session_id"]
        await server.handlers["prompt"](IncomingRequest(
            id="req-prompt", method="prompt", params={"prompt": QUESTION, "session_id": session_id}),
            client)
        await _wait_until(lambda: any(
            m.get("id") == "req-prompt" and (m.get("type") == "error" or m.get("status") == "complete")
            for m in client.sent), timeout=30, what="the prompt to end")
        assert await _history(server, client, session_id) == [("user", QUESTION), ("assistant", ANSWER)]
    finally:
        await _stop(run_task)
