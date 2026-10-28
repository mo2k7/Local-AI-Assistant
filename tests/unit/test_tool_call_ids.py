"""Each tool call carries its own id on the wire (Session 3, after the delegate-spinner bug).

The app matched a call's updates by name and arguments, so a completion that adds a key (a
delegate's run id) or two identical calls in parallel split one call into two steps. Every
``tool_call`` message for one invocation now carries the same ``call_id``; the app matches on
it first. Approval cards are not calls and carry none.
"""

from __future__ import annotations

import asyncio
import json

from agent_host.contracts.types.ipc_messages import (
    ToolCallNotification, bind_tool_call_id, new_tool_call_id, reset_tool_call_id,
)


def _tool(message: ToolCallNotification) -> dict:
    return json.loads(message.to_bytes())["tool"]     # what the app receives


def test_no_id_unless_a_call_is_bound():
    assert "call_id" not in _tool(ToolCallNotification.executing("r1", "files", {"path": "a"}))


def test_every_update_of_one_call_carries_its_id_and_cards_carry_none():
    token = bind_tool_call_id("call-1")
    try:
        assert _tool(ToolCallNotification.executing("r1", "delegate", {"task": "A"}))[
            "call_id"] == "call-1"
        assert _tool(ToolCallNotification.success("r1", "delegate", {"task": "A"}, "ok"))[
            "call_id"] == "call-1"
        assert _tool(ToolCallNotification.failed("r1", "delegate", {"task": "A"}, "no"))[
            "call_id"] == "call-1"
        card = ToolCallNotification.approval_request("r1", "shell", {"approval_id": "ap-1"})
        assert "call_id" not in _tool(card)
    finally:
        reset_tool_call_id(token)
    assert "call_id" not in _tool(ToolCallNotification.executing("r1", "files", {}))


def test_ids_are_distinct_and_parallel_calls_keep_their_own():
    ids = {new_tool_call_id() for _ in range(200)}
    assert len(ids) == 200 and all(len(i) == 16 for i in ids)

    async def one(name: str) -> list[str]:
        bind_tool_call_id(new_tool_call_id())
        first = _tool(ToolCallNotification.executing("r1", name, {}))["call_id"]
        await asyncio.sleep(0)                       # the other call runs in between
        return [first, _tool(ToolCallNotification.success("r1", name, {}, "ok"))["call_id"]]

    async def both() -> list[list[str]]:
        return list(await asyncio.gather(one("a"), one("b")))

    a, b = asyncio.run(both())
    assert a[0] == a[1] and b[0] == b[1] and a[0] != b[0]
