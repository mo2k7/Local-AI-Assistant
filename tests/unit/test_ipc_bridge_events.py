"""D-10 event sequencing and the current task-identity ownership boundary."""

import asyncio
import json
from types import SimpleNamespace
from uuid import UUID

import pytest

from agent_host.contracts.types.ipc_messages import SystemMessage
from agent_host.core.services.ipc_bridge import IPCBridge


class Server:
    def __init__(self):
        self.messages = []

    async def broadcast(self, data):
        message = json.loads(data)
        # Without one shared broadcast lock, odd seqs are overtaken by even seqs.
        await asyncio.sleep(0.001 if message["system"]["seq"] % 2 else 0)
        self.messages.append(message)


class Client:
    address = "fixture-client"

    def __init__(self):
        self.messages = []
        self.closed = False
        self.fail_next = False
        self.writer = SimpleNamespace(is_closing=lambda: self.closed)

    async def send(self, data):
        await asyncio.sleep(0)
        if self.fail_next:
            self.fail_next = False
            raise OSError("fixture transport failure")
        self.messages.append(json.loads(data))


def bridge_for(*requests):
    return IPCBridge(server=Server(), active_tasks={key: asyncio.current_task() for key in requests},
                     cancelled_requests=set())


async def send(bridge, client, request_id="request", **kwargs):
    arguments = {"client": client, "request_id": request_id, "domain": "task",
                 "action": "started", "payload": {}}
    arguments.update(kwargs)
    return await bridge.send_task_event(**arguments)


def seqs(client):
    return [message["system"]["payload"]["task_seq"] for message in client.messages]


@pytest.mark.asyncio
async def test_broadcast_lifecycle_envelope():
    bridge = bridge_for()
    assert await bridge.broadcast_lifecycle("folders", "changed", {"version": 4}) == 1
    message, = bridge._server.messages
    assert str(UUID(message["id"])) == message["id"]
    assert message["system"] == {"event": "lifecycle", "domain": "folders", "action": "changed",
                                 "payload": {"version": 4}, "seq": 1}


@pytest.mark.asyncio
async def test_broadcast_seq_shared_with_notes_events():
    bridge = bridge_for()
    await bridge.broadcast_lifecycle("folders", "changed", {})
    await bridge.broadcast_notes_event(action="created", session_id="session", note_id="note")
    await bridge.broadcast_lifecycle("permissions", "changed", {})
    assert [message["system"]["seq"] for message in bridge._server.messages] == [1, 2, 3]


@pytest.mark.asyncio
async def test_concurrent_broadcasts_share_legacy_ordering():
    bridge = bridge_for()
    tasks = []
    for _ in range(10):
        tasks.extend([
            bridge.broadcast_lifecycle("folders", "changed", {}),
            bridge.broadcast_notes_event(action="created", session_id="s", note_id="n"),
            bridge.broadcast_session_event(action="updated", session={"id": "s"}),
            bridge.broadcast_memory_event(action="updated", session_id="s", memory_id="m"),
        ])
    await asyncio.gather(*tasks)
    assert [message["system"]["seq"] for message in bridge._server.messages] == list(range(1, 41))


@pytest.mark.asyncio
@pytest.mark.parametrize("domain,action", [("task", "changed"), ("folders", "Changed!"),
                                          ("folders", ""), ("folders", "x" * 41)])
async def test_broadcast_rejects_request_domain_and_bad_action(domain, action):
    bridge = bridge_for()
    with pytest.raises(ValueError):
        await bridge.broadcast_lifecycle(domain, action, {})
    assert bridge._server.messages == []
    assert await bridge.broadcast_lifecycle("folders", "changed", {}) == 1


@pytest.mark.asyncio
@pytest.mark.parametrize("payload", [{"bad": object()}, {"bad": float("nan")}, {1: "bad"}, []])
async def test_broadcast_rejects_non_json_payload(payload):
    bridge = bridge_for()
    with pytest.raises(ValueError):
        await bridge.broadcast_lifecycle("folders", "changed", payload)
    assert bridge._server.messages == []


@pytest.mark.asyncio
async def test_new_bridge_starts_seq_at_one():
    assert await bridge_for().broadcast_lifecycle("notes", "changed", {}) == 1
    assert await bridge_for().broadcast_lifecycle("notes", "changed", {}) == 1


@pytest.mark.asyncio
async def test_task_event_envelope_has_request_id_and_no_seq():
    bridge, client = bridge_for("request"), Client()
    assert await send(bridge, client)
    assert client.messages == [{"jsonrpc": "2.0", "id": "request", "type": "system",
                                "system": {"event": "lifecycle", "domain": "task",
                                           "action": "started", "payload": {"task_seq": 1}}}]


@pytest.mark.asyncio
async def test_task_seq_starts_at_one_per_request_and_is_independent():
    bridge, client = bridge_for("first", "second"), Client()
    for request_id in ("first", "second", "first", "second"):
        assert await send(bridge, client, request_id)
    assert seqs(client) == [1, 1, 2, 2]


@pytest.mark.asyncio
async def test_concurrent_task_events_arrive_in_seq_order():
    bridge, client = bridge_for(), Client()
    # Only the explicit internal-RPC path permits unrelated tasks. Default
    # prompt-owned sends retain the main branch's stronger identity check below.
    results = await asyncio.gather(*(send(bridge, client, require_in_flight=False) for _ in range(50)))
    assert all(results)
    assert seqs(client) == list(range(1, 51))


@pytest.mark.asyncio
async def test_task_event_not_in_flight_uses_no_number():
    bridge, client = bridge_for(), Client()
    assert not await send(bridge, client)
    assert bridge._task_seq == {}
    assert client.messages == []


@pytest.mark.asyncio
async def test_child_task_cannot_emit_for_the_request_owner():
    bridge, client = bridge_for("request"), Client()
    assert not await asyncio.create_task(send(bridge, client))
    assert bridge._task_seq == {}
    assert await send(bridge, client)
    assert seqs(client) == [1]


@pytest.mark.asyncio
async def test_task_event_not_delivered_when_disconnected():
    bridge, client = bridge_for("request"), Client()
    client.closed = True
    assert not await send(bridge, client)
    assert bridge._task_seq == {}


@pytest.mark.asyncio
async def test_task_event_transport_failure_leaves_gap():
    bridge, client = bridge_for("request"), Client()
    assert await send(bridge, client)
    client.fail_next = True
    assert not await send(bridge, client)
    assert await send(bridge, client)
    assert seqs(client) == [1, 3]


@pytest.mark.asyncio
@pytest.mark.parametrize("arguments", [{"domain": "folders"}, {"payload": {"task_seq": 7}},
                                        {"payload": {"bad": object()}}, {"payload": {1: "bad"}},
                                        {"action": "Bad"}])
async def test_task_event_rejects_reserved_task_seq_key_and_broadcast_domain(arguments):
    bridge, client = bridge_for("request"), Client()
    with pytest.raises(ValueError):
        await send(bridge, client, **arguments)
    assert bridge._task_seq == {}
    assert client.messages == []


@pytest.mark.asyncio
async def test_release_task_events_forgets_counter():
    bridge, client = bridge_for("request"), Client()
    assert await send(bridge, client)
    bridge.release_task_events("request")
    assert "request" not in bridge._task_seq
    assert "request" not in bridge._task_locks


@pytest.mark.asyncio
async def test_is_request_cancelled_reads_the_shared_cancel_set():
    cancelled = set()
    bridge = IPCBridge(server=Server(), active_tasks={}, cancelled_requests=cancelled)
    assert not bridge.is_request_cancelled("request")
    cancelled.add("request")
    assert bridge.is_request_cancelled("request")


@pytest.mark.asyncio
async def test_task_event_caller_seq_is_used_and_no_counter_kept():
    bridge, client = bridge_for("caller", "allocated"), Client()
    assert await send(bridge, client, "caller", task_seq=7)
    assert "caller" not in bridge._task_seq
    assert await send(bridge, client, "allocated")
    assert seqs(client) == [7, 1]


@pytest.mark.asyncio
@pytest.mark.parametrize("value", [0, -1, True, "7", 1.5])
@pytest.mark.parametrize("connected", [False, True])
async def test_invalid_caller_seq_rejected_before_liveness_checks(value, connected):
    bridge, client = bridge_for(), Client()
    client.closed = not connected
    with pytest.raises(ValueError):
        await send(bridge, client, task_seq=value)
    assert bridge._task_seq == {}


@pytest.mark.asyncio
async def test_task_counters_evicted_only_when_inactive():
    bridge, client = bridge_for("active"), Client()
    assert await send(bridge, client, "active")
    for number in range(600):
        assert await send(bridge, client, f"inactive-{number}", require_in_flight=False)
    assert len(bridge._task_seq) <= bridge._TASK_SEQ_SOFT_CAP
    assert bridge._task_seq["active"] == 1
    assert await send(bridge, client, "active")
    assert seqs(client)[-1] == 2


@pytest.mark.asyncio
async def test_caller_allocated_locks_are_bounded_too():
    bridge, client = bridge_for(), Client()
    for number in range(600):
        assert await send(bridge, client, f"inactive-{number}", require_in_flight=False, task_seq=1)
    assert bridge._task_seq == {}
    assert len(bridge._task_locks) <= bridge._TASK_SEQ_SOFT_CAP


@pytest.mark.asyncio
async def test_release_during_send_keeps_queued_sends_on_same_lock():
    bridge, client = bridge_for(), Client()
    entered, resume = asyncio.Event(), asyncio.Event()
    original = client.send

    async def held_send(data):
        entered.set()
        await resume.wait()
        await original(data)

    client.send = held_send
    first = asyncio.create_task(send(bridge, client, require_in_flight=False))
    try:
        await asyncio.wait_for(entered.wait(), 1)
    except TimeoutError:
        # Surface a missing/failing API instead of hanging the red test.
        await first
        raise
    second = asyncio.create_task(send(bridge, client, require_in_flight=False))
    await asyncio.sleep(0)
    original_lock = bridge._task_locks["request"]
    bridge.release_task_events("request")
    assert bridge._task_locks["request"] is original_lock
    resume.set()
    assert all(await asyncio.gather(first, second))
    assert seqs(client) == [1, 2]
    assert "request" not in bridge._task_locks
    assert "request" not in bridge._task_seq


@pytest.mark.asyncio
async def test_queued_send_rechecks_connection_without_consuming_a_number():
    bridge, client = bridge_for(), Client()
    assert await send(bridge, client, require_in_flight=False)
    lock = bridge._task_locks["request"]
    await lock.acquire()
    pending = asyncio.create_task(send(bridge, client, require_in_flight=False))
    await asyncio.sleep(0)
    client.closed = True
    lock.release()
    assert not await pending
    assert bridge._task_seq["request"] == 1


@pytest.mark.asyncio
async def test_cancelling_queued_send_releases_its_lock_reference():
    bridge, client = bridge_for(), Client()
    assert await send(bridge, client, require_in_flight=False)
    lock = bridge._task_locks["request"]
    await lock.acquire()
    pending = asyncio.create_task(send(bridge, client, require_in_flight=False))
    await asyncio.sleep(0)
    pending.cancel()
    with pytest.raises(asyncio.CancelledError):
        await pending
    lock.release()
    bridge.release_task_events("request")
    assert "request" not in bridge._task_locks
    assert "request" not in bridge._task_seq


@pytest.mark.parametrize("kwargs", [{"task_seq": True}, {"task_seq": 0}, {"domain": "folders"},
                                    {"action": "Bad"}, {"payload": {"task_seq": 3}},
                                    {"payload": {"value": float("nan")}},
                                    {"payload": {"nested": {1: "bad"}}}])
def test_task_event_builder_rejects_invalid_metadata(kwargs):
    arguments = {"domain": "task", "action": "started", "task_seq": 1}
    arguments.update(kwargs)
    with pytest.raises(ValueError):
        SystemMessage.task_event("request", **arguments)
