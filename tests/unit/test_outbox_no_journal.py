"""The outbox tracks no acknowledgements and keeps no journal file (owner decision, 2026-10-27).

The app never sent ``ipc.ack`` and nothing replayed a delivery, so the acknowledgement journal
(``reliability/ipc_outbox.jsonl``) was bookkeeping only: it filled to its cap across restarts and
then refused every final result. The outbox now only stamps each frame's delivery metadata in
memory; the first start removes the old journal and leaves any backup beside it alone.
"""

from __future__ import annotations

import json
import logging
from types import SimpleNamespace

import pytest

from agent_host.composition import build_ipc_meta_handlers, build_reliability
from agent_host.core.reliability import OutboundMessageQueue
from agent_host.ipc.protocol import IncomingRequest

BACKUP = "ipc_outbox.jsonl.full-20261027-203805.bak"


def _config(tmp_path):
    return SimpleNamespace(memory_root=tmp_path / "memory")


def _result(request_id: str, text: str = "The invoice total is 1,284.50.") -> bytes:
    return json.dumps({"id": request_id, "type": "result", "content": text}).encode()


def _old_journal(reliability):
    reliability.mkdir(parents=True)
    lines = [json.dumps({"event": "queued", "message_id": f"m-{n}", "record": {
        "message_id": f"m-{n}", "request_id": f"r-{n}", "message_type": "result",
        "sequence": 1, "created_at": 1.0, "attempts": 1}}) for n in range(2000)]
    (reliability / "ipc_outbox.jsonl").write_text("\n".join(lines) + "\n")
    (reliability / BACKUP).write_text(lines[0] + "\n")


def test_first_start_removes_the_old_journal_and_keeps_the_backup(tmp_path) -> None:
    reliability = tmp_path / "memory" / "reliability"
    _old_journal(reliability)
    backup = (reliability / BACKUP).read_bytes()

    build_reliability(_config(tmp_path))

    assert not (reliability / "ipc_outbox.jsonl").exists()
    assert (reliability / BACKUP).read_bytes() == backup


def test_a_linked_old_journal_goes_without_touching_what_it_points_at(tmp_path) -> None:
    reliability = tmp_path / "memory" / "reliability"
    reliability.mkdir(parents=True)
    elsewhere = tmp_path / "owner-notes.txt"
    elsewhere.write_text("not the agent's file")
    (reliability / "ipc_outbox.jsonl").symlink_to(elsewhere)

    build_reliability(_config(tmp_path))

    assert not (reliability / "ipc_outbox.jsonl").is_symlink()
    assert elsewhere.read_text() == "not the agent's file"


def test_an_old_journal_that_cannot_go_never_blocks_startup(tmp_path, caplog) -> None:
    reliability = tmp_path / "memory" / "reliability"
    (reliability / "ipc_outbox.jsonl").mkdir(parents=True)  # not a file: unlink refuses it

    with caplog.at_level(logging.WARNING):
        reliability_parts = build_reliability(_config(tmp_path))

    assert reliability_parts[2].prepare_payload(
        request_id="r", client_address="owner", payload_bytes=_result("r"))[1].sequence == 1
    assert "Couldn't remove the retired outbox journal" in caplog.text


def test_thousands_of_deliveries_write_nothing_and_leave_nothing_behind(tmp_path) -> None:
    outbox = build_reliability(_config(tmp_path))[2]
    for n in range(3000):
        request_id = f"req-{n}"
        wire, record = outbox.prepare_payload(request_id=request_id, client_address="owner",
                                              payload_bytes=_result(request_id))
        assert json.loads(wire)["content"] == "The invoice total is 1,284.50."
        outbox.release_request(request_id)

    reliability = tmp_path / "memory" / "reliability"
    assert not (reliability / "ipc_outbox.jsonl").exists()
    assert outbox._sequences == {}


def test_frames_carry_delivery_metadata_and_no_acknowledgement_request() -> None:
    outbox = OutboundMessageQueue()
    first, _ = outbox.prepare_payload(request_id="req-1", client_address="owner",
                                      payload_bytes=_result("req-1"))
    second, record = outbox.prepare_payload(request_id="req-1", client_address="owner",
                                            payload_bytes=_result("req-1"), durable=False)

    meta = json.loads(second)["meta"]
    assert sorted(meta) == ["ephemeral", "message_id", "queued_at", "request_id", "sequence"]
    assert (meta["request_id"], meta["sequence"], meta["ephemeral"]) == ("req-1", 2, True)
    assert json.loads(first)["meta"]["sequence"] == 1
    assert record.message_id == meta["message_id"]
    outbox.release_request("req-1")
    again, _ = outbox.prepare_payload(request_id="req-1", client_address="owner",
                                      payload_bytes=_result("req-1"))
    assert json.loads(again)["meta"]["sequence"] == 1


def test_the_self_check_no_longer_counts_acknowledgements(tmp_path) -> None:
    self_check = build_reliability(_config(tmp_path))[6]
    assert self_check.run_once() == {"ok": True, "active_requests": 0, "open_tool_circuits": []}


class _Client:
    address = "owner"

    def __init__(self) -> None:
        self.sent: list[dict] = []

    async def send(self, wire: bytes) -> None:
        self.sent.append(json.loads(wire))


@pytest.mark.asyncio
async def test_an_older_clients_ack_is_answered_and_changes_nothing() -> None:
    handle_ipc_ack = build_ipc_meta_handlers(
        reload_manager=SimpleNamespace(), ipc_bridge=SimpleNamespace(),
        log=logging.getLogger(__name__))[2]
    client = _Client()

    await handle_ipc_ack(IncomingRequest(id="req-ack", method="ipc.ack",
                                         params={"message_id": "m-1"}), client)
    await handle_ipc_ack(IncomingRequest(id="req-bad", method="ipc.ack", params={}), client)

    assert json.loads(client.sent[0]["result"]["content"]) == {"acked": False, "message_id": "m-1"}
    assert client.sent[1]["type"] == "error"
