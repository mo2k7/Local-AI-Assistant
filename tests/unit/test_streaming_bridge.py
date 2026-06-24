"""Tests for LangGraph -> IPC streaming bridge.

Covers ``IPCStreamingBridge`` event handling, including chat model streaming,
tool call notifications, chain lifecycle events, full flow simulations,
error handling, and edge cases.
"""

from __future__ import annotations

import asyncio
import json
from typing import Any, AsyncIterator
from unittest.mock import AsyncMock, MagicMock, call

import pytest
from langchain_core.messages import AIMessageChunk

from agent_host.adapters.langchain.streaming_bridge import IPCStreamingBridge
from agent_host.contracts.types.ipc_messages import (
    AgentStatus,
    ErrorMessage,
    StatusUpdate,
    StreamChunk,
    ToolCallNotification,
    ToolCallStatus,
)


# ---------------------------------------------------------------------------
# Helpers
# ---------------------------------------------------------------------------


async def mock_event_stream(events: list[dict[str, Any]]) -> AsyncIterator[dict[str, Any]]:
    """Yield events from a pre-built list as an async iterator."""
    for event in events:
        yield event


async def failing_event_stream(
    events: list[dict[str, Any]],
    error: Exception,
    fail_after: int | None = None,
) -> AsyncIterator[dict[str, Any]]:
    """Yield some events then raise an exception.

    If *fail_after* is None the error is raised immediately (no events yielded).
    """
    for idx, event in enumerate(events):
        if fail_after is not None and idx >= fail_after:
            raise error
        yield event
    raise error


def _decode_payloads(ipc_mock: AsyncMock) -> list[dict[str, Any]]:
    """Extract and decode all IPC payloads sent through the mock bridge."""
    payloads: list[dict[str, Any]] = []
    for c in ipc_mock.send_request_message.call_args_list:
        raw = c.kwargs.get("payload") or (c.args[0] if c.args else b"")
        if isinstance(raw, bytes):
            try:
                payloads.append(json.loads(raw.decode("utf-8")))
            except (json.JSONDecodeError, UnicodeDecodeError):
                pass
    return payloads


# =========================================================================
# TestIPCStreamingBridge
# =========================================================================


class TestIPCStreamingBridge:
    """Exhaustive tests for IPCStreamingBridge event handling."""

    @pytest.fixture
    def bridge(self):
        """Create a bridge with a mocked IPC bridge and client."""
        ipc = AsyncMock()
        ipc.send_request_message = AsyncMock(return_value=True)
        client = MagicMock()
        b = IPCStreamingBridge(
            ipc_bridge=ipc, client=client, request_id="req-001"
        )
        return b, ipc, client

    # ------------------------------------------------------------------
    # Chat model streaming events
    # ------------------------------------------------------------------

    @pytest.mark.asyncio
    async def test_chat_model_start_sends_streaming_status(self, bridge):
        """on_chat_model_start should send StatusUpdate.streaming()."""
        b, ipc, _ = bridge
        events = [
            {"event": "on_chat_model_start", "name": "call_model", "data": {}},
        ]
        await b.consume_events(mock_event_stream(events))

        payloads = _decode_payloads(ipc)
        statuses = [p for p in payloads if p.get("type") == "status"]
        assert any(
            s["status"] == AgentStatus.STREAMING.value for s in statuses
        ), f"Expected streaming status, got {statuses}"

    @pytest.mark.asyncio
    async def test_chat_model_stream_sends_chunk(self, bridge):
        """on_chat_model_stream with text should send a StreamChunk."""
        b, ipc, _ = bridge
        events = [
            {"event": "on_chat_model_start", "name": "call_model", "data": {}},
            {
                "event": "on_chat_model_stream",
                "name": "call_model",
                "data": {"chunk": AIMessageChunk(content="Hello")},
            },
        ]
        await b.consume_events(mock_event_stream(events))

        payloads = _decode_payloads(ipc)
        chunks = [p for p in payloads if p.get("type") == "stream"]
        assert len(chunks) >= 1
        assert chunks[0]["delta"] == "Hello"
        assert chunks[0]["done"] is False

    @pytest.mark.asyncio
    async def test_chat_model_stream_accumulates_text(self, bridge):
        """Multiple stream events should accumulate in accumulated_text."""
        b, ipc, _ = bridge
        events = [
            {"event": "on_chat_model_start", "name": "call_model", "data": {}},
            {
                "event": "on_chat_model_stream",
                "name": "call_model",
                "data": {"chunk": AIMessageChunk(content="Hello")},
            },
            {
                "event": "on_chat_model_stream",
                "name": "call_model",
                "data": {"chunk": AIMessageChunk(content=" World")},
            },
            {
                "event": "on_chat_model_stream",
                "name": "call_model",
                "data": {"chunk": AIMessageChunk(content="!")},
            },
        ]
        result = await b.consume_events(mock_event_stream(events))

        assert b.accumulated_text == "Hello World!"
        assert result == "Hello World!"

    @pytest.mark.asyncio
    async def test_chat_model_stream_list_content(self, bridge):
        """chunk.content as a list with text blocks should extract text."""
        b, ipc, _ = bridge
        chunk = AIMessageChunk(content=[{"type": "text", "text": "partial"}])
        events = [
            {"event": "on_chat_model_start", "name": "call_model", "data": {}},
            {
                "event": "on_chat_model_stream",
                "name": "call_model",
                "data": {"chunk": chunk},
            },
        ]
        await b.consume_events(mock_event_stream(events))

        payloads = _decode_payloads(ipc)
        chunks = [p for p in payloads if p.get("type") == "stream"]
        assert len(chunks) >= 1
        assert chunks[0]["delta"] == "partial"

    @pytest.mark.asyncio
    async def test_chat_model_stream_empty_content_skipped(self, bridge):
        """Empty string content should not produce a StreamChunk."""
        b, ipc, _ = bridge
        events = [
            {"event": "on_chat_model_start", "name": "call_model", "data": {}},
            {
                "event": "on_chat_model_stream",
                "name": "call_model",
                "data": {"chunk": AIMessageChunk(content="")},
            },
        ]
        await b.consume_events(mock_event_stream(events))

        payloads = _decode_payloads(ipc)
        chunks = [p for p in payloads if p.get("type") == "stream"]
        assert len(chunks) == 0

    @pytest.mark.asyncio
    async def test_chat_model_stream_tool_use_only_skipped(self, bridge):
        """Content with only tool_use blocks should not send a StreamChunk."""
        b, ipc, _ = bridge
        chunk = AIMessageChunk(content=[{"type": "tool_use", "id": "x", "name": "search"}])
        events = [
            {"event": "on_chat_model_start", "name": "call_model", "data": {}},
            {
                "event": "on_chat_model_stream",
                "name": "call_model",
                "data": {"chunk": chunk},
            },
        ]
        await b.consume_events(mock_event_stream(events))

        payloads = _decode_payloads(ipc)
        chunks = [p for p in payloads if p.get("type") == "stream"]
        assert len(chunks) == 0

    @pytest.mark.asyncio
    async def test_chat_model_end_sends_final(self, bridge):
        """on_chat_model_end should send StreamChunk.final when streaming was active."""
        b, ipc, _ = bridge
        events = [
            {"event": "on_chat_model_start", "name": "call_model", "data": {}},
            {
                "event": "on_chat_model_stream",
                "name": "call_model",
                "data": {"chunk": AIMessageChunk(content="Hi")},
            },
            {"event": "on_chat_model_end", "name": "call_model", "data": {}},
        ]
        await b.consume_events(mock_event_stream(events))

        payloads = _decode_payloads(ipc)
        final_chunks = [
            p for p in payloads if p.get("type") == "stream" and p.get("done") is True
        ]
        assert len(final_chunks) == 1

    @pytest.mark.asyncio
    async def test_chat_model_end_no_final_if_not_streaming(self, bridge):
        """on_chat_model_end without prior start should not send final."""
        b, ipc, _ = bridge
        events = [
            {"event": "on_chat_model_end", "name": "call_model", "data": {}},
        ]
        await b.consume_events(mock_event_stream(events))

        payloads = _decode_payloads(ipc)
        final_chunks = [
            p for p in payloads if p.get("type") == "stream" and p.get("done") is True
        ]
        assert len(final_chunks) == 0

    # ------------------------------------------------------------------
    # Tool events
    # ------------------------------------------------------------------

    @pytest.mark.asyncio
    async def test_tool_start_sends_executing_notification(self, bridge):
        """on_tool_start should send ToolCallNotification.executing()."""
        b, ipc, _ = bridge
        events = [
            {
                "event": "on_tool_start",
                "name": "search_files",
                "data": {"input": {"query": "test"}},
            },
        ]
        await b.consume_events(mock_event_stream(events))

        payloads = _decode_payloads(ipc)
        tool_notifs = [p for p in payloads if p.get("type") == "tool_call"]
        assert len(tool_notifs) >= 1
        assert tool_notifs[0]["tool"]["name"] == "search_files"
        assert tool_notifs[0]["tool"]["status"] == ToolCallStatus.EXECUTING.value

    @pytest.mark.asyncio
    async def test_tool_start_sends_calling_tool_status(self, bridge):
        """on_tool_start should also send StatusUpdate.calling_tool()."""
        b, ipc, _ = bridge
        events = [
            {
                "event": "on_tool_start",
                "name": "search_files",
                "data": {"input": {"query": "test"}},
            },
        ]
        await b.consume_events(mock_event_stream(events))

        payloads = _decode_payloads(ipc)
        statuses = [p for p in payloads if p.get("type") == "status"]
        calling = [
            s for s in statuses
            if s.get("status") == AgentStatus.CALLING_TOOL.value
        ]
        assert len(calling) >= 1
        assert calling[0]["detail"] == "search_files"

    @pytest.mark.asyncio
    async def test_tool_end_success_sends_notification(self, bridge):
        """on_tool_end with non-error output sends success notification."""
        b, ipc, _ = bridge
        events = [
            {
                "event": "on_tool_start",
                "name": "search_files",
                "data": {"input": {"query": "test"}},
            },
            {
                "event": "on_tool_end",
                "name": "search_files",
                "data": {"output": '{"result": "ok"}'},
            },
        ]
        await b.consume_events(mock_event_stream(events))

        payloads = _decode_payloads(ipc)
        tool_notifs = [p for p in payloads if p.get("type") == "tool_call"]
        success_notifs = [
            t for t in tool_notifs
            if t["tool"]["status"] == ToolCallStatus.SUCCESS.value
        ]
        assert len(success_notifs) >= 1

    @pytest.mark.asyncio
    async def test_tool_end_failure_sends_notification(self, bridge):
        """on_tool_end with error output sends failed notification."""
        b, ipc, _ = bridge
        events = [
            {
                "event": "on_tool_start",
                "name": "search_files",
                "data": {"input": {"query": "test"}},
            },
            {
                "event": "on_tool_end",
                "name": "search_files",
                "data": {"output": '{"error": true, "message": "failed"}'},
            },
        ]
        await b.consume_events(mock_event_stream(events))

        payloads = _decode_payloads(ipc)
        tool_notifs = [p for p in payloads if p.get("type") == "tool_call"]
        failed_notifs = [
            t for t in tool_notifs
            if t["tool"]["status"] == ToolCallStatus.FAILED.value
        ]
        assert len(failed_notifs) >= 1

    @pytest.mark.asyncio
    async def test_tool_depth_tracking(self, bridge):
        """Two starts then two ends should return depth to 0 and send thinking."""
        b, ipc, _ = bridge
        events = [
            {
                "event": "on_tool_start",
                "name": "tool_a",
                "data": {"input": {}},
            },
            {
                "event": "on_tool_start",
                "name": "tool_b",
                "data": {"input": {}},
            },
            {
                "event": "on_tool_end",
                "name": "tool_b",
                "data": {"output": "ok"},
            },
            {
                "event": "on_tool_end",
                "name": "tool_a",
                "data": {"output": "ok"},
            },
        ]
        await b.consume_events(mock_event_stream(events))

        # Internal depth should be 0
        assert b._tool_call_depth == 0

        # After last tool_end, a thinking status should be sent
        payloads = _decode_payloads(ipc)
        statuses = [p for p in payloads if p.get("type") == "status"]
        thinking_after_tools = [
            s for s in statuses
            if s.get("status") == AgentStatus.THINKING.value
        ]
        assert len(thinking_after_tools) >= 1

    # ------------------------------------------------------------------
    # Chain events
    # ------------------------------------------------------------------

    @pytest.mark.asyncio
    async def test_entry_node_start_sends_thinking(self, bridge):
        """on_chain_start with name entry_node should send thinking status."""
        b, ipc, _ = bridge
        events = [
            {"event": "on_chain_start", "name": "entry_node", "data": {}},
        ]
        await b.consume_events(mock_event_stream(events))

        payloads = _decode_payloads(ipc)
        statuses = [p for p in payloads if p.get("type") == "status"]
        thinking = [
            s for s in statuses
            if s.get("status") == AgentStatus.THINKING.value
        ]
        assert len(thinking) >= 1

    @pytest.mark.asyncio
    async def test_plan_setup_sends_planning(self, bridge):
        """on_chain_start with name plan_setup should send planning status."""
        b, ipc, _ = bridge
        events = [
            {"event": "on_chain_start", "name": "plan_setup", "data": {}},
        ]
        await b.consume_events(mock_event_stream(events))

        payloads = _decode_payloads(ipc)
        statuses = [p for p in payloads if p.get("type") == "status"]
        planning = [
            s for s in statuses
            if s.get("status") == AgentStatus.PLANNING.value
        ]
        assert len(planning) >= 1

    @pytest.mark.asyncio
    async def test_plan_generation_sends_planning(self, bridge):
        """on_chain_start with name plan_generation should also send planning."""
        b, ipc, _ = bridge
        events = [
            {"event": "on_chain_start", "name": "plan_generation", "data": {}},
        ]
        await b.consume_events(mock_event_stream(events))

        payloads = _decode_payloads(ipc)
        statuses = [p for p in payloads if p.get("type") == "status"]
        planning = [
            s for s in statuses
            if s.get("status") == AgentStatus.PLANNING.value
        ]
        assert len(planning) >= 1

    @pytest.mark.asyncio
    async def test_plan_refinement_sends_planning(self, bridge):
        """on_chain_start with name plan_refinement should send planning."""
        b, ipc, _ = bridge
        events = [
            {"event": "on_chain_start", "name": "plan_refinement", "data": {}},
        ]
        await b.consume_events(mock_event_stream(events))

        payloads = _decode_payloads(ipc)
        statuses = [p for p in payloads if p.get("type") == "status"]
        planning = [
            s for s in statuses
            if s.get("status") == AgentStatus.PLANNING.value
        ]
        assert len(planning) >= 1

    @pytest.mark.asyncio
    async def test_final_response_end_sends_complete(self, bridge):
        """on_chain_end with name final_response sends complete status."""
        b, ipc, _ = bridge
        events = [
            {"event": "on_chain_end", "name": "final_response", "data": {}},
        ]
        await b.consume_events(mock_event_stream(events))

        payloads = _decode_payloads(ipc)
        statuses = [p for p in payloads if p.get("type") == "status"]
        complete = [
            s for s in statuses
            if s.get("status") == AgentStatus.COMPLETE.value
        ]
        assert len(complete) == 1

    @pytest.mark.asyncio
    async def test_unknown_chain_start_sends_thinking_if_first(self, bridge):
        """on_chain_start with an unknown name sends thinking if no prior status."""
        b, ipc, _ = bridge
        events = [
            {"event": "on_chain_start", "name": "some_unknown_node", "data": {}},
        ]
        await b.consume_events(mock_event_stream(events))

        payloads = _decode_payloads(ipc)
        statuses = [p for p in payloads if p.get("type") == "status"]
        # First unknown chain_start should send thinking since _last_status is ""
        thinking = [
            s for s in statuses
            if s.get("status") == AgentStatus.THINKING.value
        ]
        assert len(thinking) == 1

    @pytest.mark.asyncio
    async def test_unknown_chain_events_ignored_after_initial(self, bridge):
        """Unknown chain_start after initial status does not send extra messages."""
        b, ipc, _ = bridge
        events = [
            {"event": "on_chain_start", "name": "entry_node", "data": {}},
            {"event": "on_chain_start", "name": "some_other_node", "data": {}},
        ]
        await b.consume_events(mock_event_stream(events))

        payloads = _decode_payloads(ipc)
        statuses = [p for p in payloads if p.get("type") == "status"]
        # entry_node sends thinking, some_other_node should NOT re-send
        # because _last_status is already "thinking" (not "")
        thinking = [
            s for s in statuses
            if s.get("status") == AgentStatus.THINKING.value
        ]
        assert len(thinking) == 1

    @pytest.mark.asyncio
    async def test_unknown_chain_end_ignored(self, bridge):
        """on_chain_end with a non-final_response name sends nothing."""
        b, ipc, _ = bridge
        events = [
            {"event": "on_chain_end", "name": "some_other", "data": {}},
        ]
        await b.consume_events(mock_event_stream(events))

        payloads = _decode_payloads(ipc)
        assert len(payloads) == 0

    # ------------------------------------------------------------------
    # Full flow simulations
    # ------------------------------------------------------------------

    @pytest.mark.asyncio
    async def test_full_text_response_flow(self, bridge):
        """Simulate entry -> model start -> 3 chunks -> model end -> final_response."""
        b, ipc, _ = bridge
        events = [
            {"event": "on_chain_start", "name": "entry_node", "data": {}},
            {"event": "on_chat_model_start", "name": "call_model", "data": {}},
            {
                "event": "on_chat_model_stream",
                "name": "call_model",
                "data": {"chunk": AIMessageChunk(content="How ")},
            },
            {
                "event": "on_chat_model_stream",
                "name": "call_model",
                "data": {"chunk": AIMessageChunk(content="are ")},
            },
            {
                "event": "on_chat_model_stream",
                "name": "call_model",
                "data": {"chunk": AIMessageChunk(content="you?")},
            },
            {"event": "on_chat_model_end", "name": "call_model", "data": {}},
            {"event": "on_chain_end", "name": "final_response", "data": {}},
        ]
        result = await b.consume_events(mock_event_stream(events))

        assert result == "How are you?"
        assert b.accumulated_text == "How are you?"

        payloads = _decode_payloads(ipc)
        types_in_order = [p.get("type") for p in payloads]
        statuses = [p for p in payloads if p.get("type") == "status"]
        status_values = [s["status"] for s in statuses]

        # Should have: thinking, streaming, ..., complete
        assert AgentStatus.THINKING.value in status_values
        assert AgentStatus.STREAMING.value in status_values
        assert AgentStatus.COMPLETE.value in status_values

        # Stream chunks
        chunks = [p for p in payloads if p.get("type") == "stream"]
        text_chunks = [c for c in chunks if not c.get("done")]
        final_chunks = [c for c in chunks if c.get("done")]
        assert len(text_chunks) == 3
        assert len(final_chunks) == 1

    @pytest.mark.asyncio
    async def test_full_tool_call_flow(self, bridge):
        """Simulate: entry -> model -> tool_start -> tool_end -> model -> stream -> final."""
        b, ipc, _ = bridge
        events = [
            {"event": "on_chain_start", "name": "entry_node", "data": {}},
            {"event": "on_chat_model_start", "name": "call_model", "data": {}},
            {"event": "on_chat_model_end", "name": "call_model", "data": {}},
            {
                "event": "on_tool_start",
                "name": "search_files",
                "data": {"input": {"query": "*.py"}},
            },
            {
                "event": "on_tool_end",
                "name": "search_files",
                "data": {"output": '{"matches": 5}'},
            },
            {"event": "on_chat_model_start", "name": "call_model", "data": {}},
            {
                "event": "on_chat_model_stream",
                "name": "call_model",
                "data": {"chunk": AIMessageChunk(content="Found files.")},
            },
            {"event": "on_chat_model_end", "name": "call_model", "data": {}},
            {"event": "on_chain_end", "name": "final_response", "data": {}},
        ]
        result = await b.consume_events(mock_event_stream(events))

        assert result == "Found files."

        payloads = _decode_payloads(ipc)
        tool_notifs = [p for p in payloads if p.get("type") == "tool_call"]
        assert len(tool_notifs) >= 2  # executing + success

        statuses = [p for p in payloads if p.get("type") == "status"]
        status_values = [s["status"] for s in statuses]
        assert AgentStatus.CALLING_TOOL.value in status_values
        assert AgentStatus.COMPLETE.value in status_values

    @pytest.mark.asyncio
    async def test_full_plan_mode_flow(self, bridge):
        """Simulate: entry -> plan_setup -> model -> stream -> final."""
        b, ipc, _ = bridge
        events = [
            {"event": "on_chain_start", "name": "entry_node", "data": {}},
            {"event": "on_chain_start", "name": "plan_setup", "data": {}},
            {"event": "on_chat_model_start", "name": "call_model", "data": {}},
            {
                "event": "on_chat_model_stream",
                "name": "call_model",
                "data": {"chunk": AIMessageChunk(content="Plan ready.")},
            },
            {"event": "on_chat_model_end", "name": "call_model", "data": {}},
            {"event": "on_chain_end", "name": "final_response", "data": {}},
        ]
        result = await b.consume_events(mock_event_stream(events))

        assert result == "Plan ready."

        payloads = _decode_payloads(ipc)
        statuses = [p for p in payloads if p.get("type") == "status"]
        status_values = [s["status"] for s in statuses]
        assert AgentStatus.PLANNING.value in status_values
        assert AgentStatus.COMPLETE.value in status_values

    # ------------------------------------------------------------------
    # Error handling
    # ------------------------------------------------------------------

    @pytest.mark.asyncio
    async def test_cancelled_error_not_sent_as_error(self, bridge):
        """CancelledError should re-raise without sending ErrorMessage."""
        b, ipc, _ = bridge

        async def cancel_stream() -> AsyncIterator[dict[str, Any]]:
            yield {"event": "on_chain_start", "name": "entry_node", "data": {}}
            raise asyncio.CancelledError()

        with pytest.raises(asyncio.CancelledError):
            await b.consume_events(cancel_stream())

        payloads = _decode_payloads(ipc)
        errors = [p for p in payloads if p.get("type") == "error"]
        assert len(errors) == 0

    @pytest.mark.asyncio
    async def test_generic_error_sends_error_message(self, bridge):
        """RuntimeError should send ErrorMessage.internal_error and re-raise."""
        b, ipc, _ = bridge

        async def error_stream() -> AsyncIterator[dict[str, Any]]:
            yield {"event": "on_chain_start", "name": "entry_node", "data": {}}
            raise RuntimeError("boom")

        with pytest.raises(RuntimeError, match="boom"):
            await b.consume_events(error_stream())

        payloads = _decode_payloads(ipc)
        errors = [p for p in payloads if p.get("type") == "error"]
        assert len(errors) == 1
        assert errors[0]["error"]["code"] == ErrorMessage.INTERNAL_ERROR

    @pytest.mark.asyncio
    async def test_malformed_event_skipped(self, bridge):
        """An event without an 'event' key should be skipped, not crash."""
        b, ipc, _ = bridge
        events = [
            {"name": "no_event_type", "data": {}},
            {"event": "on_chain_start", "name": "entry_node", "data": {}},
        ]
        # Should not raise
        await b.consume_events(mock_event_stream(events))

        # The second event (entry_node) should still be processed
        payloads = _decode_payloads(ipc)
        statuses = [p for p in payloads if p.get("type") == "status"]
        assert len(statuses) >= 1

    @pytest.mark.asyncio
    async def test_unhandled_event_type_skipped(self, bridge):
        """An event with an unrecognized type should be silently skipped."""
        b, ipc, _ = bridge
        events = [
            {"event": "on_custom_thing", "name": "whatever", "data": {}},
        ]
        await b.consume_events(mock_event_stream(events))

        payloads = _decode_payloads(ipc)
        assert len(payloads) == 0

    # ------------------------------------------------------------------
    # Edge cases
    # ------------------------------------------------------------------

    @pytest.mark.asyncio
    async def test_empty_event_stream(self, bridge):
        """No events should produce empty accumulated text."""
        b, ipc, _ = bridge
        result = await b.consume_events(mock_event_stream([]))

        assert result == ""
        assert b.accumulated_text == ""

    @pytest.mark.asyncio
    async def test_none_chunk_content(self, bridge):
        """Chunk with content=None should be skipped."""
        b, ipc, _ = bridge

        chunk = MagicMock()
        chunk.content = None

        events = [
            {"event": "on_chat_model_start", "name": "call_model", "data": {}},
            {
                "event": "on_chat_model_stream",
                "name": "call_model",
                "data": {"chunk": chunk},
            },
        ]
        await b.consume_events(mock_event_stream(events))

        payloads = _decode_payloads(ipc)
        chunks = [p for p in payloads if p.get("type") == "stream"]
        assert len(chunks) == 0
        assert b.accumulated_text == ""

    @pytest.mark.asyncio
    async def test_none_chunk_object(self, bridge):
        """data with chunk=None should be skipped."""
        b, ipc, _ = bridge
        events = [
            {"event": "on_chat_model_start", "name": "call_model", "data": {}},
            {
                "event": "on_chat_model_stream",
                "name": "call_model",
                "data": {"chunk": None},
            },
        ]
        await b.consume_events(mock_event_stream(events))

        payloads = _decode_payloads(ipc)
        chunks = [p for p in payloads if p.get("type") == "stream"]
        assert len(chunks) == 0

    @pytest.mark.asyncio
    async def test_tool_end_with_error_string_prefix(self, bridge):
        """Tool output starting with 'error:' is detected as failure."""
        b, ipc, _ = bridge
        events = [
            {
                "event": "on_tool_start",
                "name": "bad_tool",
                "data": {"input": {}},
            },
            {
                "event": "on_tool_end",
                "name": "bad_tool",
                "data": {"output": "error: something went wrong"},
            },
        ]
        await b.consume_events(mock_event_stream(events))

        payloads = _decode_payloads(ipc)
        tool_notifs = [p for p in payloads if p.get("type") == "tool_call"]
        failed = [
            t for t in tool_notifs
            if t["tool"]["status"] == ToolCallStatus.FAILED.value
        ]
        assert len(failed) >= 1

    @pytest.mark.asyncio
    async def test_tool_end_with_tool_message_object(self, bridge):
        """Tool output as a ToolMessage-like object with .content attribute."""
        b, ipc, _ = bridge

        mock_output = MagicMock()
        mock_output.content = "tool result text"
        # Ensure it does not look like an error
        del mock_output.status

        events = [
            {
                "event": "on_tool_start",
                "name": "my_tool",
                "data": {"input": {}},
            },
            {
                "event": "on_tool_end",
                "name": "my_tool",
                "data": {"output": mock_output},
            },
        ]
        await b.consume_events(mock_event_stream(events))

        payloads = _decode_payloads(ipc)
        tool_notifs = [p for p in payloads if p.get("type") == "tool_call"]
        success = [
            t for t in tool_notifs
            if t["tool"]["status"] == ToolCallStatus.SUCCESS.value
        ]
        assert len(success) >= 1

    @pytest.mark.asyncio
    async def test_tool_end_with_error_status_attribute(self, bridge):
        """Tool output with status='error' attribute is detected as failure."""
        b, ipc, _ = bridge

        mock_output = MagicMock()
        mock_output.content = "failure reason"
        mock_output.status = "error"

        events = [
            {
                "event": "on_tool_start",
                "name": "error_tool",
                "data": {"input": {}},
            },
            {
                "event": "on_tool_end",
                "name": "error_tool",
                "data": {"output": mock_output},
            },
        ]
        await b.consume_events(mock_event_stream(events))

        payloads = _decode_payloads(ipc)
        tool_notifs = [p for p in payloads if p.get("type") == "tool_call"]
        failed = [
            t for t in tool_notifs
            if t["tool"]["status"] == ToolCallStatus.FAILED.value
        ]
        assert len(failed) >= 1

    @pytest.mark.asyncio
    async def test_request_id_consistent_across_all_messages(self, bridge):
        """Every IPC message should carry the same request_id."""
        b, ipc, _ = bridge
        events = [
            {"event": "on_chain_start", "name": "entry_node", "data": {}},
            {"event": "on_chat_model_start", "name": "call_model", "data": {}},
            {
                "event": "on_chat_model_stream",
                "name": "call_model",
                "data": {"chunk": AIMessageChunk(content="Hi")},
            },
            {"event": "on_chat_model_end", "name": "call_model", "data": {}},
            {"event": "on_chain_end", "name": "final_response", "data": {}},
        ]
        await b.consume_events(mock_event_stream(events))

        payloads = _decode_payloads(ipc)
        for p in payloads:
            assert p.get("id") == "req-001", (
                f"Expected request id 'req-001', got '{p.get('id')}' in {p}"
            )

    @pytest.mark.asyncio
    async def test_all_messages_are_valid_json(self, bridge):
        """Every payload sent through IPC must be valid JSON."""
        b, ipc, _ = bridge
        events = [
            {"event": "on_chain_start", "name": "entry_node", "data": {}},
            {"event": "on_chat_model_start", "name": "call_model", "data": {}},
            {
                "event": "on_chat_model_stream",
                "name": "call_model",
                "data": {"chunk": AIMessageChunk(content="test")},
            },
            {"event": "on_chat_model_end", "name": "call_model", "data": {}},
            {
                "event": "on_tool_start",
                "name": "search_files",
                "data": {"input": {"query": "x"}},
            },
            {
                "event": "on_tool_end",
                "name": "search_files",
                "data": {"output": "result"},
            },
            {"event": "on_chain_end", "name": "final_response", "data": {}},
        ]
        await b.consume_events(mock_event_stream(events))

        for c in ipc.send_request_message.call_args_list:
            raw = c.kwargs.get("payload") or b""
            if isinstance(raw, bytes) and raw:
                # Must not raise
                decoded = json.loads(raw.decode("utf-8"))
                assert isinstance(decoded, dict)

    @pytest.mark.asyncio
    async def test_events_processed_counter(self, bridge):
        """_events_processed should count every event regardless of type."""
        b, ipc, _ = bridge
        events = [
            {"event": "on_chain_start", "name": "entry_node", "data": {}},
            {"event": "on_custom_event", "name": "x", "data": {}},
            {"event": "on_chat_model_start", "name": "call_model", "data": {}},
        ]
        await b.consume_events(mock_event_stream(events))
        assert b._events_processed == 3

    @pytest.mark.asyncio
    async def test_tool_info_extraction_with_explicit_name_in_input(self, bridge):
        """Tool info should be extracted from input data when name key is present."""
        b, ipc, _ = bridge
        events = [
            {
                "event": "on_tool_start",
                "name": "fallback_name",
                "data": {
                    "input": {
                        "name": "explicit_tool",
                        "args": {"param": "value"},
                    }
                },
            },
        ]
        await b.consume_events(mock_event_stream(events))

        payloads = _decode_payloads(ipc)
        tool_notifs = [p for p in payloads if p.get("type") == "tool_call"]
        assert tool_notifs[0]["tool"]["name"] == "explicit_tool"
        assert tool_notifs[0]["tool"]["arguments"] == {"param": "value"}

    @pytest.mark.asyncio
    async def test_tool_info_extraction_fallback_to_event_name(self, bridge):
        """When input has no name key, tool name falls back to event name."""
        b, ipc, _ = bridge
        events = [
            {
                "event": "on_tool_start",
                "name": "event_level_name",
                "data": {"input": {"query": "test"}},
            },
        ]
        await b.consume_events(mock_event_stream(events))

        payloads = _decode_payloads(ipc)
        tool_notifs = [p for p in payloads if p.get("type") == "tool_call"]
        assert tool_notifs[0]["tool"]["name"] == "event_level_name"

    @pytest.mark.asyncio
    async def test_list_content_with_mixed_blocks(self, bridge):
        """List content mixing text and tool_use should extract only text."""
        b, ipc, _ = bridge
        chunk = AIMessageChunk(
            content=[
                {"type": "text", "text": "Hello "},
                {"type": "tool_use", "id": "t1", "name": "search"},
                {"type": "text", "text": "World"},
            ]
        )
        events = [
            {"event": "on_chat_model_start", "name": "call_model", "data": {}},
            {
                "event": "on_chat_model_stream",
                "name": "call_model",
                "data": {"chunk": chunk},
            },
        ]
        await b.consume_events(mock_event_stream(events))

        assert b.accumulated_text == "Hello World"

    @pytest.mark.asyncio
    async def test_streaming_resets_after_model_end(self, bridge):
        """After model end, _streaming_started should be False."""
        b, ipc, _ = bridge
        events = [
            {"event": "on_chat_model_start", "name": "call_model", "data": {}},
            {"event": "on_chat_model_end", "name": "call_model", "data": {}},
        ]
        await b.consume_events(mock_event_stream(events))
        assert b._streaming_started is False
