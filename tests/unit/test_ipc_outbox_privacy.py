"""H4/A-18: no delivery's content is ever persisted, and the retired journal leaves with its content.

Since 2026-10-27 the outbox keeps nothing on disk at all (see test_outbox_no_journal.py). These
check the privacy side through the real bridge and the real reliability stores on a private
memory root: content-bearing frames, a failed send and a legacy content-bearing journal.
"""

import json
from types import SimpleNamespace

import pytest

from agent_host.composition import build_reliability
from agent_host.core.services.ipc_bridge import IPCBridge

CONTENT = "PRIVATE_PROMPT_COMMAND_NOTE_MARKER"


def _files(root):
    return {path: path.read_bytes() for path in root.rglob("*") if path.is_file()}


@pytest.mark.asyncio
async def test_full_bridge_scenario_never_persists_content(tmp_path):
    from tests.unit.test_ipc_bridge_events import Client, Server

    memory = tmp_path / "memory"
    _, lifecycle, outbox, *_ = build_reliability(SimpleNamespace(memory_root=memory))
    client = Client()
    bridge = IPCBridge(server=Server(), active_tasks={}, cancelled_requests=set(),
                       outbox=outbox, lifecycle=lifecycle)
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
    await bridge.release_request_state("request-1")

    assert not any(CONTENT.encode() in data for data in _files(memory).values())
    assert not (memory / "reliability" / "ipc_outbox.jsonl").exists()
    assert outbox._sequences == {}


def test_a_legacy_journal_with_content_is_removed_at_first_start(tmp_path):
    reliability = tmp_path / "memory" / "reliability"
    reliability.mkdir(parents=True)
    # Before WP0.4 the journal held every frame in full.
    legacy = {"event": "queued", "message_id": "m-1", "record": {
        "message_id": "m-1", "request_id": "r-1", "ack_required": True, "sequence": 1,
        "created_at": 1.0, "payload": {"type": "result", "result": {"content": CONTENT}}}}
    (reliability / "ipc_outbox.jsonl").write_text(json.dumps(legacy) + "\n")

    build_reliability(SimpleNamespace(memory_root=tmp_path / "memory"))

    assert not any(CONTENT.encode() in data for data in _files(tmp_path / "memory").values())
