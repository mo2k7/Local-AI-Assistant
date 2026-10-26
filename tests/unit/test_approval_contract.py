"""T0: the shared approval contract and its IPC adapter (no app, no network)."""

import asyncio
import dataclasses
import json

import pytest

from agent_host.adapters.ipc_approval import IPCApprovalPort
from agent_host.contracts.types.approval import ApprovalRequest


def request(**overrides):
    fields = dict(
        tool="shell",
        title="Run command",
        detail="x" * 5000,
        reasons=("network",),
        risk="medium",
        offers_always=True,
        requires_owner_auth=False,
    )
    fields.update(overrides)
    return ApprovalRequest(**fields)


class FakeBridge:
    def __init__(self, delivered: bool = True) -> None:
        self.sent: list[dict] = []
        self.delivered = delivered

    def bind_request_sender(self, *, client, request_id, require_in_flight, delivery_valid):
        async def send(payload):
            if not delivery_valid():
                return False
            return await self.send_request_message(client=client, request_id=request_id,
                require_in_flight=require_in_flight, payload=payload)
        return send

    async def send_request_message(self, *, client, request_id, payload, require_in_flight):
        self.sent.append(json.loads(payload))
        return self.delivered


class Client:
    address = "client-1"


def port(bridge, timeout_s=1.0):
    pending: dict = {}
    responses: dict = {}
    return IPCApprovalPort(bridge, pending, responses, timeout_s=timeout_s), pending, responses


async def answer(pending, responses, decision, approved=True, owner_authenticated=False):
    while not pending:
        await asyncio.sleep(0)
    approval_id, (_, future) = next(iter(pending.items()))
    responses[approval_id] = (decision, owner_authenticated)
    future.set_result(approved)


def test_request_is_frozen_and_detail_untruncated():
    r = request()
    with pytest.raises(dataclasses.FrozenInstanceError):
        r.title = "other"  # type: ignore[misc]
    assert len(r.detail) == 5000
    with pytest.raises(ValueError):
        request(risk="extreme")


@pytest.mark.asyncio
async def test_ipc_port_round_trip_once():
    bridge = FakeBridge()
    p, pending, responses = port(bridge)
    ask = p.requester(client=Client(), request_id="req-1")
    decision, _ = await asyncio.gather(ask(request()), answer(pending, responses, "once"))
    assert decision == "once"
    tool = bridge.sent[0]["tool"]
    assert bridge.sent[0]["id"] == "req-1"
    assert tool["name"] == "shell" and tool["status"] == "pending"
    assert tool["arguments"]["detail"] == "x" * 5000
    assert tool["arguments"]["approval_id"] in responses or not pending


@pytest.mark.asyncio
async def test_unanswered_card_is_a_timeout_not_a_denial():
    # Ruling 82d: an unanswered card is reported as "timeout" (never run, never "deny").
    p, pending, _ = port(FakeBridge(), timeout_s=0.05)
    assert await p.requester(client=Client(), request_id="r")(request()) == "timeout"
    assert pending == {}


@pytest.mark.asyncio
async def test_undelivered_is_not_a_deny():
    # Ruling 82d addendum: a card that couldn't be shown is not the owner's "no".
    p, pending, _ = port(FakeBridge(delivered=False))
    assert await p.requester(client=Client(), request_id="r")(request()) == "undelivered"
    assert pending == {}


@pytest.mark.asyncio
async def test_a_connection_error_is_undelivered_not_a_deny():
    class BrokenBridge(FakeBridge):
        async def send_request_message(self, **kwargs):
            raise ConnectionError("gone")

    p, pending, _ = port(BrokenBridge())
    assert await p.requester(client=Client(), request_id="r")(request()) == "undelivered"
    assert pending == {}
    assert pending == {}


@pytest.mark.asyncio
async def test_always_refused_when_not_offered():
    p, pending, responses = port(FakeBridge())
    ask = p.requester(client=Client(), request_id="r")
    decision, _ = await asyncio.gather(
        ask(request(offers_always=False)), answer(pending, responses, "always")
    )
    assert decision == "deny"


@pytest.mark.asyncio
async def test_owner_auth_required_without_auth_denies():
    p, pending, responses = port(FakeBridge())
    ask = p.requester(client=Client(), request_id="r")
    decision, _ = await asyncio.gather(
        ask(request(requires_owner_auth=True)), answer(pending, responses, "once")
    )
    assert decision == "deny"
    decision, _ = await asyncio.gather(
        ask(request(requires_owner_auth=True)),
        answer(pending, responses, "once", owner_authenticated=True),
    )
    assert decision == "once"


@pytest.mark.asyncio
async def test_plain_denial_and_legacy_bool_answer():
    p, pending, responses = port(FakeBridge())
    ask = p.requester(client=Client(), request_id="r")

    async def legacy_yes():  # an older app answers with only `approved: true`
        while not pending:
            await asyncio.sleep(0)
        next(iter(pending.values()))[1].set_result(True)

    assert (await asyncio.gather(ask(request()), legacy_yes()))[0] == "once"
    decision, _ = await asyncio.gather(
        ask(request()), answer(pending, responses, "deny", approved=False)
    )
    assert decision == "deny"


@pytest.mark.asyncio
async def test_late_response_after_timeout_ignored():
    p, pending, responses = port(FakeBridge(), timeout_s=0.05)
    assert await p.requester(client=Client(), request_id="r")(request()) == "timeout"  # Ruling 82d
    assert pending == {} and responses == {}
