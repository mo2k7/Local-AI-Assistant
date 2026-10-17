"""Integration test: graph execution -> IPC message verification.

Uses a fully mocked LLM (returns canned responses) but real graph
compilation and real IPC message serialization to verify that the
agent graph produces IPC messages matching the expected protocol.
"""

from __future__ import annotations

import asyncio
import json
from pathlib import Path
from typing import Any
from unittest.mock import AsyncMock, MagicMock

import pytest
from langchain_core.messages import AIMessage

from agent_host.contracts.types.domain import ExecutionMode, MemoryMode
from agent_host.contracts.types.ipc_messages import (
    AgentStatus,
    ErrorMessage,
    MessageType,
)
from agent_host.adapters.langchain.graph.agent_graph import build_agent_graph
from agent_host.schema_validator import SchemaValidator

_SCHEMAS_DIR = Path(__file__).resolve().parents[2] / "schemas"


# ---------------------------------------------------------------------------
# Helpers
# ---------------------------------------------------------------------------


def _build_mock_memory_manager() -> MagicMock:
    """Create a MagicMock that satisfies the MemoryManager contract."""
    mm = MagicMock()
    prepared = MagicMock()
    prepared.augmented_prompt = "augmented user prompt"
    bundle = MagicMock()
    bundle.session_id = "sess-001"
    bundle.summary = ""
    bundle.recent_turns = []
    bundle.historical_turns = []
    prepared.context_bundle = bundle
    mm.prepare_prompt_context.return_value = prepared
    mm.record_interaction.return_value = None
    return mm


def _build_mock_ipc_bridge(messages_list: list[dict[str, Any]]) -> MagicMock:
    """Create a mock IPC bridge that captures all sent payloads.

    The bridge records decoded payloads into *messages_list* and always
    reports the request as in-flight and the client as connected.
    """
    ipc = MagicMock()
    ipc.is_request_in_flight.return_value = True
    ipc.client_is_connected.return_value = True

    async def capture(*, client, request_id, payload, require_in_flight=False):
        if isinstance(payload, bytes):
            try:
                messages_list.append(json.loads(payload.decode("utf-8")))
            except (json.JSONDecodeError, UnicodeDecodeError):
                pass
        return True

    ipc.send_request_message = capture
    return ipc


def _build_minimal_state(
    request_id: str = "req-int-001",
    session_id: str = "sess-001",
    execution_mode: ExecutionMode = ExecutionMode.DIRECT,
) -> dict[str, Any]:
    """Build the minimal AgentState dict needed to invoke the graph."""
    return {
        "messages": [],
        "request_id": request_id,
        "session_id": session_id,
        "correlation_id": "corr-001",
        "client_address": "127.0.0.1:9999",
        "user_prompt": "Hello world",
        "model_name": "gemini-2.5-flash",
        "execution_mode": execution_mode,
        "memory_mode": MemoryMode.ON,
        "verbosity_level": 2,
        "presentation_style": "standard",
        "stream_animation_style": "wave_reveal",
        "browse_profile": "default",
        "deep_think": False,
        "input_paths": [],
        "system_instruction": "",
        "augmented_prompt": "",
        "context_bundle": {},
        "resolved_user_prompt": "",
        "chain_depth": 0,
        "max_chain_depth": 20,
        "final_response": "",
        "should_continue": True,
        "plan_id": "",
        "plan_approved": False,
        "plan_mode_auto_execute": False,
        "plan_mode_is_followup": False,
        "plan_mode_requires_unified_planning": False,
        "clarification_state": {},
        "clarification_round": 0,
        "clarification_context_block": "",
        "plan_mode_clarification_resolved_this_turn": False,
        "plan_mode_clarification_required": False,
        "discovery_budget": 0,
        "discovery_calls_made": 0,
        "plan_created_at": 0.0,
        "plan_mode_planner_used": False,
        "plan_mode_plan_produced": False,
        "plan_mode_alignment_retry_used": False,
        "plan_mode_post_clarification_retry_used": False,
        "plan_mode_nudge_used": False,
        "unified_planning_context_block": "",
        "session_learning_for_ranking": {},
        "global_learning_for_ranking": {},
        "current_tool_name": "",
        "current_tool_args": {},
        "tool_result": "",
        "pending_confirmation": False,
        "screen_capture_bytes": b"",
        "browse_web_called_this_turn": False,
        "live_web_audit_used": False,
        "teacher_note_captured": False,
        "teacher_completion_tools_used": [],
        "last_non_terminal_result_text": "",
        "last_non_terminal_result_payload": {},
        "error": "",
        "error_code": 0,
    }


def _build_config(
    ipc_bridge: Any,
    client: Any,
    memory_manager: Any,
    model_with_tools: Any,
    mode_handler: Any | None = None,
    tools_by_name: dict[str, Any] | None = None,
    tool_executor: Any | None = None,
) -> dict[str, Any]:
    """Build the LangGraph config dict with configurable dependencies."""
    return {
        "configurable": {
            "ipc_bridge": ipc_bridge,
            "client": client,
            "memory_manager": memory_manager,
            "model_with_tools": model_with_tools,
            "mode_handler": mode_handler,
            "base_system_instruction": "You are a helpful assistant.",
            "tools_by_name": tools_by_name or {},
            "audit_logger": None,
            "event_bus": None,
            "runtime_services": None,
            "validator": SchemaValidator(_SCHEMAS_DIR),
            "tool_executor": tool_executor,
            "tool_timeout_seconds": 5.0,
        },
    }


# =========================================================================
# TestGraphIPCRoundtrip
# =========================================================================


class TestGraphIPCRoundtrip:
    """Integration test: graph execution -> IPC message verification.

    Uses a fully mocked LLM (returns canned responses) but real graph
    compilation and real IPC message serialization.
    """

    @pytest.fixture
    def captured_messages(self):
        """Return a list that captures all IPC messages plus the mock bridge."""
        messages: list[dict[str, Any]] = []
        ipc = _build_mock_ipc_bridge(messages)
        return messages, ipc

    @pytest.mark.asyncio
    async def test_direct_mode_text_response(self, captured_messages):
        """Direct mode: mock LLM returns text -> IPC messages include status/result/complete."""
        messages, ipc = captured_messages
        client = MagicMock()
        mm = _build_mock_memory_manager()

        # Mock model that returns a simple text response
        model = AsyncMock()
        model.ainvoke = AsyncMock(
            return_value=AIMessage(content="Hello world")
        )

        graph = build_agent_graph()
        state = _build_minimal_state()
        config = _build_config(ipc, client, mm, model)

        await graph.ainvoke(state, config)

        # Verify essential message types present
        types = [m.get("type") for m in messages]
        statuses = [m for m in messages if m.get("type") == "status"]
        status_values = [s["status"] for s in statuses]

        assert AgentStatus.THINKING.value in status_values
        assert AgentStatus.STREAMING.value in status_values
        assert AgentStatus.COMPLETE.value in status_values
        assert MessageType.RESULT.value in types

    @pytest.mark.asyncio
    async def test_direct_mode_tool_call_then_response(self, captured_messages):
        """Direct mode: mock LLM first returns tool call, then text."""
        messages, ipc = captured_messages
        client = MagicMock()
        mm = _build_mock_memory_manager()

        # First call returns a tool call, second returns text
        tool_call_response = AIMessage(
            content="",
            tool_calls=[
                {
                    "name": "search_files",
                    "args": {"query": "*.py"},
                    "id": "tc-001",
                }
            ],
        )
        text_response = AIMessage(content="Found 5 files.")
        model = AsyncMock()
        model.ainvoke = AsyncMock(
            side_effect=[tool_call_response, text_response]
        )

        # Bound tool (schema only) + executor double: execution must go
        # through the ToolExecutor, never the bound LangChain tool.
        mock_tool = AsyncMock()
        mock_tool.ainvoke = AsyncMock(side_effect=AssertionError("bound tool must not run"))
        tools_by_name = {"search_files": mock_tool}
        executor = MagicMock()
        executor.execute = MagicMock(
            return_value={"tool": "search_files", "ok": True, "output": {"matches": 5}},
        )

        graph = build_agent_graph()
        state = _build_minimal_state()
        config = _build_config(
            ipc, client, mm, model, tools_by_name=tools_by_name, tool_executor=executor,
        )

        await graph.ainvoke(state, config)

        executor.execute.assert_called_once()
        assert all(m.get("tool", {}).get("status") != "failed" for m in messages)

        # Verify tool call notifications present
        tool_notifs = [m for m in messages if m.get("type") == "tool_call"]
        assert len(tool_notifs) >= 2  # executing + success

        # Verify result message present
        results = [m for m in messages if m.get("type") == "result"]
        assert len(results) >= 1

    @pytest.mark.asyncio
    async def test_plan_mode_sends_planning_status(self, captured_messages):
        """Plan mode: graph should send planning status update."""
        messages, ipc = captured_messages
        client = MagicMock()
        mm = _build_mock_memory_manager()

        model = AsyncMock()
        model.ainvoke = AsyncMock(
            return_value=AIMessage(content="Here is your plan.")
        )

        # Mode handler that provides plan system prompt
        mode_handler = MagicMock()
        mode_handler.get_system_prompt_addition.return_value = "Plan mode active."
        mode_handler.post_generation_hook = AsyncMock()

        graph = build_agent_graph()
        state = _build_minimal_state(execution_mode=ExecutionMode.PLAN)
        config = _build_config(
            ipc, client, mm, model, mode_handler=mode_handler
        )

        await graph.ainvoke(state, config)

        statuses = [m for m in messages if m.get("type") == "status"]
        status_values = [s["status"] for s in statuses]
        assert AgentStatus.PLANNING.value in status_values

    @pytest.mark.asyncio
    async def test_error_produces_error_message(self, captured_messages):
        """When the LLM raises, graph should produce an error message."""
        messages, ipc = captured_messages
        client = MagicMock()
        mm = _build_mock_memory_manager()

        model = AsyncMock()
        model.ainvoke = AsyncMock(
            side_effect=RuntimeError("Model exploded")
        )

        graph = build_agent_graph()
        state = _build_minimal_state()
        config = _build_config(ipc, client, mm, model)

        await graph.ainvoke(state, config)

        errors = [m for m in messages if m.get("type") == "error"]
        assert len(errors) >= 1
        assert any("Model exploded" in str(e.get("error", {})) for e in errors)

    @pytest.mark.asyncio
    async def test_messages_are_valid_json(self, captured_messages):
        """Every captured message must be valid JSON (already decoded by fixture)."""
        messages, ipc = captured_messages
        client = MagicMock()
        mm = _build_mock_memory_manager()

        model = AsyncMock()
        model.ainvoke = AsyncMock(
            return_value=AIMessage(content="Validity test")
        )

        graph = build_agent_graph()
        state = _build_minimal_state()
        config = _build_config(ipc, client, mm, model)

        await graph.ainvoke(state, config)

        assert len(messages) > 0
        for m in messages:
            # Re-serialise to confirm roundtrip integrity
            serialised = json.dumps(m)
            reparsed = json.loads(serialised)
            assert isinstance(reparsed, dict)

    @pytest.mark.asyncio
    async def test_request_id_consistent(self, captured_messages):
        """Every captured message should carry the same request_id."""
        messages, ipc = captured_messages
        client = MagicMock()
        mm = _build_mock_memory_manager()
        request_id = "req-consistency-check"

        model = AsyncMock()
        model.ainvoke = AsyncMock(
            return_value=AIMessage(content="Consistency")
        )

        graph = build_agent_graph()
        state = _build_minimal_state(request_id=request_id)
        config = _build_config(ipc, client, mm, model)

        await graph.ainvoke(state, config)

        assert len(messages) > 0
        for m in messages:
            assert m.get("id") == request_id, (
                f"Expected request_id '{request_id}', got '{m.get('id')}' in message type={m.get('type')}"
            )

    @pytest.mark.asyncio
    async def test_complete_status_is_last(self, captured_messages):
        """The very last status message should be 'complete'."""
        messages, ipc = captured_messages
        client = MagicMock()
        mm = _build_mock_memory_manager()

        model = AsyncMock()
        model.ainvoke = AsyncMock(
            return_value=AIMessage(content="Done.")
        )

        graph = build_agent_graph()
        state = _build_minimal_state()
        config = _build_config(ipc, client, mm, model)

        await graph.ainvoke(state, config)

        statuses = [m for m in messages if m.get("type") == "status"]
        assert len(statuses) >= 1
        assert statuses[-1]["status"] == AgentStatus.COMPLETE.value

    @pytest.mark.asyncio
    async def test_memory_record_interaction_called(self, captured_messages):
        """Memory manager record_interaction should be called on success."""
        messages, ipc = captured_messages
        client = MagicMock()
        mm = _build_mock_memory_manager()

        model = AsyncMock()
        model.ainvoke = AsyncMock(
            return_value=AIMessage(content="Recorded response")
        )

        graph = build_agent_graph()
        state = _build_minimal_state()
        config = _build_config(ipc, client, mm, model)

        await graph.ainvoke(state, config)

        mm.record_interaction.assert_called_once()
        call_kwargs = mm.record_interaction.call_args
        assert call_kwargs.kwargs["session_id"] == "sess-001"
        assert "Recorded response" in call_kwargs.kwargs["assistant_response"]
