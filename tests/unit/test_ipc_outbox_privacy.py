"""H4/A-18: the durable outbox retains ACK metadata, never content."""

import json
import os
import stat
from dataclasses import asdict

import pytest

from agent_host.core.reliability import OutboundMessageQueue, OutboundMessageRecord
from agent_host.contracts.types.errors import AdapterError
from agent_host.memory.outbox_journal import MetadataOutboxJournal

CONTENT = "PRIVATE_PROMPT_COMMAND_NOTE_MARKER"
FAILURE = "PRIVATE_TRANSPORT_ERROR_MARKER"


def queue(path, *, max_pending=2000):
    return OutboundMessageQueue(MetadataOutboxJournal(path), max_pending=max_pending)


def prepare(outbox, kind="result", **body):
    return outbox.prepare_payload(
        request_id="request-1", client_address="fixture-client",
        payload_bytes=json.dumps({"jsonrpc": "2.0", "id": "request-1", "type": kind,
                                  **body}).encode(),
    )


def test_no_payload_or_transport_error_is_persisted(tmp_path):
    path = tmp_path / "reliability/ipc_outbox.jsonl"
    outbox = queue(path)
    wire, record = prepare(outbox, result={"content": CONTENT})
    assert json.loads(wire)["result"]["content"] == CONTENT
    outbox.mark_sent(record.message_id)
    outbox.mark_failed(record.message_id, FAILURE)
    assert outbox.ack(record.message_id)
    journal = path.read_text()
    assert CONTENT not in journal
    assert FAILURE not in journal
    assert '"payload"' not in journal
    assert '"client_address"' not in journal


def test_noncritical_messages_do_not_create_durable_records(tmp_path):
    path = tmp_path / "reliability/ipc_outbox.jsonl"
    outbox = queue(path)
    for kind, body in (("stream", {"delta": CONTENT}),
                       ("status", {"status": "thinking", "detail": CONTENT}),
                       ("system", {"system": {"domain": "task", "action": "started",
                                               "payload": {"task_seq": 1}}})):
        _, record = prepare(outbox, kind, **body)
        assert not record.ack_required
        outbox.mark_sent(record.message_id)
        outbox.mark_failed(record.message_id, FAILURE)
    assert not path.exists() or not path.read_text()
    assert outbox.pending_critical(older_than_seconds=0) == []


def test_noncritical_streams_cannot_evict_pending_critical_acks(tmp_path):
    outbox = queue(tmp_path / "reliability/ipc_outbox.jsonl", max_pending=2)
    _, critical = prepare(outbox, result={"content": CONTENT})
    for _ in range(10):
        prepare(outbox, "stream", delta=CONTENT)
    pending = outbox.pending_critical(older_than_seconds=0)
    assert [record["message_id"] for record in pending] == [critical.message_id]


def test_restart_releases_an_earlier_runs_tracking_without_recovering_content(tmp_path):
    # No live connection can acknowledge what an earlier process sent, and nothing replays it.
    path = tmp_path / "reliability/ipc_outbox.jsonl"
    outbox = queue(path)
    _, record = prepare(outbox, result={"content": CONTENT})
    restarted = queue(path)
    assert restarted.pending_critical(older_than_seconds=0) == []
    assert not restarted.ack(record.message_id)
    assert MetadataOutboxJournal(path).load() == ()
    assert CONTENT not in path.read_text()


def test_legacy_journal_is_scrubbed_on_load(tmp_path):
    path = tmp_path / "reliability/ipc_outbox.jsonl"
    path.parent.mkdir()
    rows = []
    for number, (kind, critical) in enumerate((("result", True), ("stream", False)), 1):
        record = OutboundMessageRecord(
            message_id=f"message-{number}", request_id="request-1", client_address="fixture",
            sequence=number, payload={"type": kind, "content": CONTENT},
            ack_required=critical, created_at=1000.0, last_error=FAILURE,
        )
        rows.append({"event": "queued", "message_id": record.message_id, "record": asdict(record)})
    path.write_text("\n".join(json.dumps(row) for row in rows) + "\n")
    entries = MetadataOutboxJournal(path).load()  # the journal scrubs on load
    assert [(entry.message_id, entry.message_type) for entry in entries] == [("message-1", "result")]
    assert CONTENT not in path.read_text()
    assert FAILURE not in path.read_text()
    assert queue(path).pending_critical(older_than_seconds=0) == []  # an earlier run's: released
    assert CONTENT not in path.read_text() and FAILURE not in path.read_text()


@pytest.mark.parametrize("unsafe", ["file_link", "parent_link", "hardlink", "fifo"])
def test_outbox_refuses_unsafe_storage_without_modifying_target(tmp_path, unsafe):
    path = tmp_path / "reliability/ipc_outbox.jsonl"
    target = tmp_path / "owner-data"
    target.write_text(CONTENT)
    original_mode = stat.S_IMODE(target.stat().st_mode)
    if unsafe == "parent_link":
        destination = tmp_path / "other"
        destination.mkdir()
        (destination / path.name).write_text(CONTENT)
        path.parent.symlink_to(destination, target_is_directory=True)
    else:
        path.parent.mkdir()
        if unsafe == "file_link":
            path.symlink_to(target)
        elif unsafe == "hardlink":
            os.link(target, path)
        else:
            os.mkfifo(path)
    with pytest.raises(AdapterError):
        queue(path)
    assert target.read_text() == CONTENT
    assert stat.S_IMODE(target.stat().st_mode) == original_mode
    if unsafe == "parent_link":
        assert (destination / path.name).read_text() == CONTENT


def test_outbox_migration_creates_private_atomic_metadata_file(tmp_path):
    path = tmp_path / "reliability/ipc_outbox.jsonl"
    path.parent.mkdir(mode=0o755)
    path.write_text(json.dumps({"event": "failed", "error": FAILURE}) + "\n")
    path.chmod(0o644)
    outbox = queue(path)
    prepare(outbox, result={"content": CONTENT})
    assert stat.S_IMODE(path.parent.stat().st_mode) == 0o700
    assert stat.S_IMODE(path.stat().st_mode) == 0o600
    assert CONTENT not in path.read_text() and FAILURE not in path.read_text()
    assert sorted(p.name for p in path.parent.iterdir()) == [path.name]


def test_outbox_rejects_shared_parent_without_chmod(tmp_path, monkeypatch):
    monkeypatch.setenv("HOME", str(tmp_path))
    before = stat.S_IMODE(tmp_path.stat().st_mode)
    with pytest.raises(ValueError, match="dedicated"):
        MetadataOutboxJournal(tmp_path / "ipc_outbox.jsonl")
    assert stat.S_IMODE(tmp_path.stat().st_mode) == before


def test_failed_commit_preserves_pending_acks_and_complete_previous_file(tmp_path, monkeypatch):
    path = tmp_path / "reliability/ipc_outbox.jsonl"
    outbox = queue(path)
    _, first = prepare(outbox, result={"content": CONTENT})
    original = path.read_bytes()

    def fail_replace(*args, **kwargs):
        raise OSError("fixture replace failure")

    monkeypatch.setattr("agent_host.memory.outbox_journal.os.replace", fail_replace)
    with pytest.raises(AdapterError):
        outbox.ack(first.message_id)
    with pytest.raises(AdapterError):
        prepare(outbox, result={"content": CONTENT})
    assert path.read_bytes() == original
    assert [record["message_id"] for record in outbox.pending_critical(older_than_seconds=0)] == [
        first.message_id,
    ]
    assert sorted(p.name for p in path.parent.iterdir()) == [path.name]


@pytest.mark.parametrize("ephemeral_first", [False, True])
def test_durable_snapshots_never_capture_neighboring_ephemeral_acks(
    tmp_path, monkeypatch, ephemeral_first,
):
    path = tmp_path / "reliability/ipc_outbox.jsonl"
    journal = MetadataOutboxJournal(path)
    outbox = OutboundMessageQueue(journal)
    durable_ids = set()
    ephemeral = None
    for durable in ((False, True) if ephemeral_first else (True, False)):
        _, record = outbox.prepare_payload(
            request_id="durable-request" if durable else "ephemeral-request",
            client_address="fixture-client",
            payload_bytes=json.dumps({"type": "result", "content": CONTENT}).encode(),
            durable=durable,
        )
        if durable:
            durable_ids.add(record.message_id)
        else:
            ephemeral = record
    _, neighbor = prepare(outbox, result={"content": CONTENT})
    durable_ids.add(neighbor.message_id)
    assert ephemeral is not None
    raw = path.read_text()
    assert "ephemeral-request" not in raw and ephemeral.message_id not in raw
    assert CONTENT not in raw
    assert {entry.message_id for entry in MetadataOutboxJournal(path).load()} == durable_ids
    outbox.mark_failed(ephemeral.message_id, FAILURE)
    pending = outbox.pending_critical(older_than_seconds=0)
    assert len(pending) == 3
    assert FAILURE not in json.dumps(pending)
    assert CONTENT not in json.dumps(pending)
    for message_id in durable_ids:
        assert outbox.ack(message_id)
        assert ephemeral.message_id not in path.read_text()
    assert path.read_text() == ""

    def forbidden_save(_entries):
        pytest.fail("Acknowledging an ephemeral record must not write the journal")

    monkeypatch.setattr(journal, "save", forbidden_save)
    assert outbox.ack(ephemeral.message_id)
    assert outbox.pending_critical(older_than_seconds=0) == []


def test_ephemeral_critical_ack_counts_toward_capacity_without_disk_retention(tmp_path):
    path = tmp_path / "reliability/ipc_outbox.jsonl"
    outbox = queue(path, max_pending=1)
    _, first = outbox.prepare_payload(
        request_id="ephemeral-request", client_address="fixture-client",
        payload_bytes=json.dumps({"type": "result", "content": CONTENT}).encode(), durable=False,
    )
    pending = outbox.pending_critical(older_than_seconds=0)
    assert [record["message_id"] for record in pending] == [first.message_id]
    assert pending[0]["durable"] is False
    assert not path.exists()
    _, second = prepare(outbox, result={"content": CONTENT})  # full: the oldest goes, no refusal
    assert [record["message_id"] for record in outbox.pending_critical(older_than_seconds=0)] == [
        second.message_id]
    assert not outbox.ack(first.message_id)
    assert "ephemeral-request" not in path.read_text() and CONTENT not in path.read_text()


def test_oversized_outbox_refused_without_reading_or_overwriting_content(tmp_path):
    path = tmp_path / "reliability/ipc_outbox.jsonl"
    path.parent.mkdir()
    path.write_text(CONTENT * 100)
    original = path.read_bytes()
    journal = MetadataOutboxJournal(path, max_bytes=100)
    with pytest.raises(AdapterError):
        journal.load()
    assert path.read_bytes() == original


@pytest.mark.asyncio
async def test_full_bridge_scenario_never_persists_content(tmp_path):
    from agent_host.core.services.ipc_bridge import IPCBridge
    from tests.unit.test_ipc_bridge_events import Client, Server

    path = tmp_path / "reliability/ipc_outbox.jsonl"
    outbox, client = queue(path), Client()
    bridge = IPCBridge(server=Server(), active_tasks={}, cancelled_requests=set(), outbox=outbox)
    messages = [
        {"type": "stream", "delta": CONTENT},
        {"type": "tool_call", "tool": {"name": "files", "arguments": {"text": CONTENT}}},
        {"type": "result", "result": {"content": CONTENT}},
        {"type": "error", "error": {"code": -32600, "message": CONTENT}},
        {"type": "status", "status": "complete", "detail": CONTENT},
    ]
    for message in messages:
        assert await bridge.send_request_message(
            client=client, request_id="request-1", payload=json.dumps(message).encode(),
            require_in_flight=False,
        )
    assert await bridge.send_task_event(
        client=client, request_id="request-1", domain="task", action="finished",
        payload={"steps": 2}, require_in_flight=False,
    )
    assert CONTENT in json.dumps(client.messages)  # Owner still receives the complete wire content.
    client.fail_next = True
    assert not await bridge.send_request_message(
        client=client, request_id="request-1",
        payload=json.dumps({"type": "result", "result": {"content": CONTENT}}).encode(),
        require_in_flight=False,
    )
    journal = path.read_text()
    assert CONTENT not in journal and FAILURE not in journal
    assert '"payload"' not in journal and '"client_address"' not in journal
    pending = outbox.pending_critical(older_than_seconds=0)
    assert len(pending) == 5
    assert CONTENT not in json.dumps(pending)
    for record in pending:
        assert bridge.ack_message(record["message_id"])
    assert path.read_text() == ""
    assert not bridge.ack_message(pending[0]["message_id"])


def test_legacy_ack_and_corrupt_rows_do_not_recover_payloads(tmp_path):
    path = tmp_path / "reliability/ipc_outbox.jsonl"
    outbox = queue(path)
    _, first = prepare(outbox, result={"content": CONTENT})
    with path.open("a") as stream:
        for row in [
            {"event": "acked", "message_id": first.message_id, "private": CONTENT},
            {"event": "queued", "message_id": "wrong-type", "record": {"payload": CONTENT}},
            {"event": "queued", "message_id": "wrong-id", "record": {"message_id": []}},
            [CONTENT],
        ]:
            stream.write(json.dumps(row) + "\n")
        stream.write("invalid-json " + CONTENT + "\n")
    assert queue(path).pending_critical(older_than_seconds=0) == []
    assert path.read_text() == ""


def test_failed_exclusive_temporary_open_does_not_remove_someone_elses_file(tmp_path, monkeypatch):
    from uuid import UUID

    path = tmp_path / "reliability/ipc_outbox.jsonl"
    outbox = queue(path)
    path.parent.mkdir()
    fixed_id = UUID("ac290a1f-4f69-43b5-a7a5-1cbef58e1d01")
    collision = path.parent / (".pending-" + fixed_id.hex)
    collision.write_text(CONTENT)
    monkeypatch.setattr("agent_host.memory.outbox_journal.uuid.uuid4",
                        lambda: fixed_id)
    with pytest.raises(AdapterError):
        prepare(outbox, result={"content": CONTENT})
    assert collision.read_text() == CONTENT
    assert not path.exists()


def test_directory_sync_failure_can_leave_only_a_complete_new_snapshot(tmp_path, monkeypatch):
    path = tmp_path / "reliability/ipc_outbox.jsonl"
    outbox = queue(path)
    real_fsync = os.fsync

    def fail_directory_sync(descriptor):
        if stat.S_ISDIR(os.fstat(descriptor).st_mode):
            raise OSError("fixture directory sync failure")
        real_fsync(descriptor)

    with monkeypatch.context() as patch:
        patch.setattr("agent_host.memory.outbox_journal.os.fsync", fail_directory_sync)
        with pytest.raises(AdapterError):
            prepare(outbox, result={"content": CONTENT})
    entries = MetadataOutboxJournal(path).load()  # a complete new snapshot, metadata only
    assert [entry.message_type for entry in entries] == ["result"]
    assert CONTENT not in path.read_text()


def test_journal_persists_only_declared_metadata_even_for_an_extended_record(tmp_path):
    from dataclasses import dataclass
    from agent_host.contracts.ports.outbox_journal import OutboxEntry

    @dataclass(frozen=True)
    class ExtendedEntry(OutboxEntry):
        payload: str = CONTENT

    path = tmp_path / "reliability/ipc_outbox.jsonl"
    journal = MetadataOutboxJournal(path)
    journal.save((ExtendedEntry("message-1", "request-1", "result", 1, 1000.0),))
    assert CONTENT not in path.read_text()
    assert '"payload"' not in path.read_text()


# ---- 2026-10-27: the outbox filled and refused every result (owner's stuck "Writing…") ----------
# The app never acknowledges deliveries and nothing replays them, so pending acknowledgements only
# grew: across restarts the journal reached 2000 and every result, error and tool call after that
# was refused with "Outbox acknowledgement capacity exceeded", for good.


def _deliver(outbox, request_id, kind="result", **body):
    return outbox.prepare_payload(
        request_id=request_id, client_address="fixture-client",
        payload_bytes=json.dumps({"jsonrpc": "2.0", "id": request_id, "type": kind,
                                  **body}).encode(),
    )


def test_a_full_journal_left_by_earlier_runs_never_blocks_the_next_prompt(tmp_path):
    from agent_host.contracts.ports.outbox_journal import OutboxEntry

    path = tmp_path / "reliability/ipc_outbox.jsonl"
    # What today's earlier runs left: 2000 deliveries the app never acknowledged.
    MetadataOutboxJournal(path).save(tuple(
        OutboxEntry(message_id=f"old-{index}", request_id=f"req-old-{index // 4}",
                    message_type="result", sequence=index % 4 + 1, created_at=1.0, attempts=1)
        for index in range(2000)))
    assert len(MetadataOutboxJournal(path).load()) == 2000
    restarted = queue(path)  # the next launch
    assert restarted.pending_critical(older_than_seconds=0) == []  # no live client can ack them
    wire, record = _deliver(restarted, "req-new", result={"content": CONTENT})
    assert json.loads(wire)["result"]["content"] == CONTENT
    assert [entry.message_id for entry in MetadataOutboxJournal(path).load()] == [record.message_id]
    assert CONTENT not in path.read_text()


def test_a_finished_request_releases_the_deliveries_nobody_acknowledged(tmp_path):
    path = tmp_path / "reliability/ipc_outbox.jsonl"
    outbox = queue(path)
    for prompt in range(2500):  # more prompts than the queue holds, none ever acknowledged
        request = f"req-{prompt}"
        _deliver(outbox, request, "tool_call", tool={"name": "files", "status": "success"})
        _deliver(outbox, request, result={"content": CONTENT})
        _deliver(outbox, request, "status", status="complete")
        outbox.release_request(request)  # the prompt ended
    assert outbox.pending_critical(older_than_seconds=0) == []
    assert MetadataOutboxJournal(path).load() == ()


def test_a_full_queue_still_delivers_and_drops_its_oldest_entry(tmp_path, caplog):
    path = tmp_path / "reliability/ipc_outbox.jsonl"
    outbox = queue(path, max_pending=2)
    _, first = _deliver(outbox, "req-a", result={"content": CONTENT})
    _, second = _deliver(outbox, "req-b", result={"content": CONTENT})
    with caplog.at_level("WARNING"):
        wire, third = _deliver(outbox, "req-c", result={"content": CONTENT})  # never refused
    assert json.loads(wire)["result"]["content"] == CONTENT
    assert [row["message_id"] for row in outbox.pending_critical(older_than_seconds=0)] == [
        second.message_id, third.message_id]
    assert "Outbox full" in caplog.text and CONTENT not in caplog.text
    assert {entry.message_id for entry in MetadataOutboxJournal(path).load()} == {
        second.message_id, third.message_id}
