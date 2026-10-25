"""Temporary answers and provider summaries never enter the durable outbox."""

import asyncio
import json

import pytest

from agent_host.core.reliability import OutboundMessageQueue
from agent_host.core.services.ipc_bridge import IPCBridge


def payload(kind, text="EphemeralPayloadSentinel"):
    return json.dumps({"id": "request", "type": kind, "delta": text}).encode()


@pytest.mark.parametrize("kind", ["stream", "thought"])
def test_live_deltas_never_touch_journal_or_evict_critical_records(tmp_path, kind):
    journal = tmp_path / "outbox.jsonl"
    queue = OutboundMessageQueue(journal, max_pending=2)
    _, important = queue.prepare_payload(request_id="request", client_address="owner",
                                         payload_bytes=payload("tool_call", "reviewed action"))
    previous = journal.read_bytes()
    for _ in range(5):
        wire, record = queue.prepare_payload(request_id="request", client_address="owner",
                                             payload_bytes=payload(kind))
        assert json.loads(wire)["meta"]["ack_required"] is False
        queue.mark_sent(record.message_id)
        queue.mark_failed(record.message_id, "EphemeralFailureSentinel")
        queue.ack(record.message_id)
    assert journal.read_bytes() == previous
    assert queue.ack(important.message_id)


def test_ephemeral_final_result_keeps_runtime_ack_without_disk_retention(tmp_path):
    journal = tmp_path / "outbox.jsonl"
    queue = OutboundMessageQueue(journal)
    wire, record = queue.prepare_payload(request_id="request", client_address="owner",
                                         payload_bytes=payload("result"), durable=False)
    assert json.loads(wire)["meta"]["ack_required"] is True
    queue.mark_sent(record.message_id)
    queue.mark_failed(record.message_id, "EphemeralFailureSentinel")
    assert len(queue.pending_critical(older_than_seconds=0)) == 1
    assert queue.ack(record.message_id)
    assert queue.pending_critical(older_than_seconds=0) == []
    assert not journal.exists()
    assert OutboundMessageQueue(journal).pending_critical(older_than_seconds=0) == []


class _Client:
    address = "owner"

    def __init__(self):
        self.sent = []

    async def send(self, wire):
        self.sent.append(json.loads(wire))


@pytest.mark.asyncio
async def test_owner_ephemeral_policy_applies_to_delegated_delivery(tmp_path):
    journal = tmp_path / "outbox.jsonl"
    client = _Client()
    owner = asyncio.current_task()
    bridge = IPCBridge(server=None, active_tasks={"request": owner}, cancelled_requests=set(),
                       outbox=OutboundMessageQueue(journal))
    sender = bridge.bind_request_sender(client=client, request_id="request", require_in_flight=True)
    assert bridge.mark_request_ephemeral("request")
    assert await asyncio.create_task(sender(payload("result")))
    assert client.sent[0]["delta"] == "EphemeralPayloadSentinel"
    assert bridge.ack_message(client.sent[0]["meta"]["message_id"])
    assert not journal.exists()


@pytest.mark.asyncio
async def test_other_task_cannot_change_owner_delivery_policy(tmp_path):
    journal = tmp_path / "outbox.jsonl"
    client = _Client()
    bridge = IPCBridge(server=None, active_tasks={"request": asyncio.current_task()},
                       cancelled_requests=set(), outbox=OutboundMessageQueue(journal))

    async def unrelated():
        return bridge.mark_request_ephemeral("request")

    assert await asyncio.create_task(unrelated()) is False
    assert await bridge.send_request_message(client=client, request_id="request",
                                              payload=payload("result", "retained"),
                                              require_in_flight=True)
    assert b"retained" in journal.read_bytes()


@pytest.mark.asyncio
async def test_ephemeral_policy_does_not_follow_reused_request_id(tmp_path):
    journal = tmp_path / "outbox.jsonl"
    client = _Client()
    active = {}
    bridge = IPCBridge(server=None, active_tasks=active, cancelled_requests=set(),
                       outbox=OutboundMessageQueue(journal))

    async def old_request():
        active["request"] = asyncio.current_task()
        assert bridge.mark_request_ephemeral("request")
        sender = bridge.bind_request_sender(client=client, request_id="request",
                                             require_in_flight=True)
        assert await sender(payload("result"))
        return sender

    stale_sender = await asyncio.create_task(old_request())
    assert not journal.exists()
    active["request"] = asyncio.current_task()
    assert not await stale_sender(payload("result", "stale"))
    assert await bridge.send_request_message(client=client, request_id="request",
                                              payload=payload("result", "new retained response"),
                                              require_in_flight=True)
    assert b"new retained response" in journal.read_bytes()
    assert b"EphemeralPayloadSentinel" not in journal.read_bytes()
