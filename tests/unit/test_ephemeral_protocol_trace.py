"""Debug tracing obeys volatile conversation transport retention."""

import asyncio
import json

import pytest

from agent_host.core.reliability import OutboundMessageQueue
from agent_host.core.services.ipc_bridge import IPCBridge
from agent_host.ipc.server import IPCServer
from agent_host.memory.outbox_journal import MetadataOutboxJournal


@pytest.fixture
def traced_server(tmp_path):
    server = IPCServer.__new__(IPCServer)
    server._trace_enabled = True
    server._trace_path = tmp_path / "trace.jsonl"
    server._trace_max_bytes = 4096
    return server


def read_trace(server):
    text = server._trace_path.read_text()
    assert "PrivateConversationSentinel" not in text
    return json.loads(text.splitlines()[-1])


@pytest.mark.parametrize("kind", ["thought", "stream"])
@pytest.mark.parametrize("large", [False, True])
def test_trace_omits_live_content_even_when_type_is_after_truncation(traced_server, kind, large):
    text = "PrivateConversationSentinel" * (1000 if large else 1)
    wire = json.dumps({"delta": text, "type": kind, "id": "request"}).encode()
    traced_server._trace_message("out", "owner", wire)
    entry = read_trace(traced_server)
    assert entry["request_id"] == "request"
    assert entry["payload"]["content_omitted"] is True
    assert entry["payload"]["type"] == kind


@pytest.mark.parametrize("memory_mode", ["off", "on", "ephemeral"])
def test_trace_keeps_all_prompt_input_metadata_only(traced_server, memory_mode):
    wire = json.dumps({"method": "prompt", "id": "request", "params": {
        "prompt": "PrivateConversationSentinel", "memory_mode": memory_mode,
    }}).encode()
    traced_server._trace_message("in", "owner", wire)
    entry = read_trace(traced_server)
    assert entry["method"] == "prompt"
    assert entry["payload"]["content_omitted"] is True


@pytest.mark.parametrize("wire", [
    b'{"prompt":"PrivateConversationSentinel',
    b'["PrivateConversationSentinel"]',
    b'\xffPrivateConversationSentinel',
])
def test_trace_does_not_save_unparseable_or_nonobject_frame_content(traced_server, wire):
    traced_server._trace_message("in", "owner", wire)
    assert read_trace(traced_server)["payload"]["content_omitted"] is True


def test_trace_omits_temporary_final_result_from_outbox(traced_server, tmp_path):
    journal = tmp_path / "reliability/outbox.jsonl"
    outbox = OutboundMessageQueue(MetadataOutboxJournal(journal))
    wire, _ = outbox.prepare_payload(
        request_id="request", client_address="owner", durable=False,
        payload_bytes=json.dumps({"id": "request", "type": "result", "result": {
            "content": "PrivateConversationSentinel",
        }}).encode(),
    )
    assert json.loads(wire)["meta"]["ephemeral"] is True
    traced_server._trace_message("out", "owner", wire)
    assert read_trace(traced_server)["payload"]["content_omitted"] is True
    assert not journal.exists()


@pytest.mark.asyncio
async def test_temporary_output_is_marked_even_without_outbox(traced_server):
    class Client:
        address = "owner"

        async def send(self, wire):
            traced_server._trace_message("out", self.address, wire)

    bridge = IPCBridge(server=None, active_tasks={"request": asyncio.current_task()},
                       cancelled_requests=set())
    assert bridge.mark_request_ephemeral("request")
    assert await bridge.send_request_message(
        client=Client(), request_id="request", require_in_flight=True,
        payload=json.dumps({"id": "request", "type": "result", "result": {
            "content": "PrivateConversationSentinel",
        }}).encode(),
    )
    assert read_trace(traced_server)["payload"]["content_omitted"] is True


def test_retained_tool_event_still_has_diagnostic_fields(traced_server):
    wire = json.dumps({"id": "request", "type": "tool_call", "tool": {
        "name": "files", "status": "pending",
    }}).encode()
    traced_server._trace_message("out", "owner", wire)
    entry = read_trace(traced_server)
    assert entry["payload"]["tool"] == {"name": "files", "status": "pending"}
