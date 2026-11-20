"""Temporary answers and provider summaries are marked ephemeral on the wire.

Since 2026-10-27 the outbox writes nothing to disk for any frame; the ephemeral mark still tells
the protocol trace (and any later store) that a frame's content must not be retained.
"""

import asyncio
import json

import pytest

from agent_host.core.reliability import OutboundMessageQueue
from agent_host.core.services.ipc_bridge import IPCBridge


def queue():
    return OutboundMessageQueue()


def payload(kind, text="EphemeralPayloadSentinel"):
    return json.dumps({"id": "request", "type": kind, "delta": text}).encode()


@pytest.mark.parametrize("kind", ["stream", "thought"])
def test_live_deltas_are_always_marked_ephemeral(kind):
    outbox = queue()
    for sequence in range(1, 6):
        wire, record = outbox.prepare_payload(request_id="request", client_address="owner",
                                             payload_bytes=payload(kind))
        meta = json.loads(wire)["meta"]
        assert (meta["ephemeral"], meta["sequence"], record.durable) == (True, sequence, False)


def test_an_ephemeral_final_result_is_marked_and_delivered_whole(tmp_path):
    outbox = queue()
    wire, record = outbox.prepare_payload(request_id="request", client_address="owner",
                                         payload_bytes=payload("result"), durable=False)
    frame = json.loads(wire)
    assert frame["delta"] == "EphemeralPayloadSentinel"
    assert frame["meta"]["ephemeral"] is True and record.durable is False
    assert list(tmp_path.iterdir()) == []


class _Client:
    address = "owner"

    def __init__(self):
        self.sent = []

    async def send(self, wire):
        self.sent.append(json.loads(wire))


@pytest.mark.asyncio
async def test_owner_ephemeral_policy_applies_to_delegated_delivery():
    client = _Client()
    owner = asyncio.current_task()
    bridge = IPCBridge(server=None, active_tasks={"request": owner}, cancelled_requests=set(),
                       outbox=queue())
    sender = bridge.bind_request_sender(client=client, request_id="request", require_in_flight=True)
    assert bridge.mark_request_ephemeral("request")
    assert await asyncio.create_task(sender(payload("result")))
    assert client.sent[0]["delta"] == "EphemeralPayloadSentinel"
    assert client.sent[0]["meta"]["ephemeral"] is True


@pytest.mark.asyncio
async def test_other_task_cannot_change_owner_delivery_policy():
    client = _Client()
    bridge = IPCBridge(server=None, active_tasks={"request": asyncio.current_task()},
                       cancelled_requests=set(), outbox=queue())

    async def unrelated():
        return bridge.mark_request_ephemeral("request")

    assert await asyncio.create_task(unrelated()) is False
    assert await bridge.send_request_message(client=client, request_id="request",
                                              payload=payload("result", "retained"),
                                              require_in_flight=True)
    assert [(m["delta"], m["meta"]["ephemeral"]) for m in client.sent] == [("retained", False)]


@pytest.mark.asyncio
async def test_ephemeral_policy_does_not_follow_reused_request_id():
    client = _Client()
    active = {}
    bridge = IPCBridge(server=None, active_tasks=active, cancelled_requests=set(),
                       outbox=queue())

    async def old_request():
        active["request"] = asyncio.current_task()
        assert bridge.mark_request_ephemeral("request")
        sender = bridge.bind_request_sender(client=client, request_id="request",
                                             require_in_flight=True)
        assert await sender(payload("result"))
        return sender

    stale_sender = await asyncio.create_task(old_request())
    active["request"] = asyncio.current_task()
    assert not await stale_sender(payload("result", "stale"))
    assert await bridge.send_request_message(client=client, request_id="request",
                                              payload=payload("result", "new retained response"),
                                              require_in_flight=True)
    assert [(m["delta"], m["meta"]["ephemeral"]) for m in client.sent] == [
        ("EphemeralPayloadSentinel", True), ("new retained response", False)]
