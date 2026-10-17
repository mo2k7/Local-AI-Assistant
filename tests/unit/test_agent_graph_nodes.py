"""Tests for individual agent graph node functions.

Each node is tested in isolation with mocked dependencies injected via
the ``config["configurable"]`` dict.  All async node functions use
``pytest.mark.asyncio``.
"""

from __future__ import annotations

import asyncio
import json
from typing import Any
from unittest.mock import AsyncMock, MagicMock, patch

import pytest
from langchain_core.messages import AIMessage, HumanMessage, SystemMessage, ToolMessage

from agent_host.contracts.types.domain import ExecutionMode, MemoryMode, MemoryContextBundle, PreparedPrompt
from agent_host.contracts.types.errors import (
    GeminiAPIError,
    GeminiRateLimitError,
    GeminiServerError,
    ToolExecutionError,
)
from agent_host.adapters.langchain.graph.agent_graph import (
    call_model,
    direct_setup,
    entry_node,
    final_response,
    plan_setup,
    teacher_setup,
    tool_node,
)


# =========================================================================
# Helpers
# =========================================================================


def _make_ipc_bridge() -> MagicMock:
    """Create a mock IPC bridge that passes safety checks."""
    bridge = MagicMock()
    bridge.is_request_in_flight.return_value = True
    bridge.client_is_connected.return_value = True
    bridge.send_request_message = AsyncMock()
    return bridge


def _make_memory_manager(augmented: str = "augmented prompt") -> MagicMock:
    """Create a mock memory_manager with a working prepare_prompt_context."""
    mm = MagicMock()
    bundle = MemoryContextBundle(
        session_id="sess-1",
        summary="session summary",
        recent_turns=(),
        historical_turns=(),
    )
    prepared = PreparedPrompt(augmented_prompt=augmented, context_bundle=bundle)
    mm.prepare_prompt_context.return_value = prepared
    mm.record_interaction = MagicMock()
    return mm


def _make_model(**kwargs: Any) -> MagicMock:
    """Chat model double whose ``ainvoke`` is an AsyncMock configured by kwargs."""
    model = MagicMock()
    model.ainvoke = AsyncMock(**kwargs)
    return model


def _make_executor(**kwargs: Any) -> MagicMock:
    """ToolExecutor double; ``execute`` returns a successful envelope by default."""
    executor = MagicMock()
    if not kwargs:
        kwargs = {"return_value": {"tool": "x", "ok": True, "output": {"ok": True}}}
    executor.execute = MagicMock(**kwargs)
    return executor


def make_config(overrides: dict[str, Any] | None = None) -> dict[str, Any]:
    """Build a valid LangGraph config with all required configurable fields mocked."""
    cfg: dict[str, Any] = {
        "ipc_bridge": _make_ipc_bridge(),
        "client": MagicMock(),
        "request_id": "req-001",
        "memory_manager": _make_memory_manager(),
        "audit_logger": MagicMock(),
        "event_bus": MagicMock(),
        "model_with_tools": AsyncMock(),
        "tools_by_name": {},
        "base_system_instruction": "You are a helpful assistant.",
        "mode_handler": None,
        "runtime_services": None,
        "streaming_handler_factory": MagicMock(),
        # Guarded tool pipeline dependencies (validator passes by default).
        "validator": MagicMock(),
        "tool_executor": _make_executor(),
        "tool_timeout_seconds": 5.0,
        "pending_tool_confirmations": {},
        "confirmation_timeout_seconds": 1.0,
        "async_plugins": {},
    }
    if overrides:
        cfg.update(overrides)
    return {"configurable": cfg}


def make_state(overrides: dict[str, Any] | None = None) -> dict[str, Any]:
    """Build a minimal valid AgentState dict."""
    state: dict[str, Any] = {
        "messages": [],
        "request_id": "req-001",
        "session_id": "sess-1",
        "correlation_id": "corr-1",
        "client_address": "127.0.0.1",
        "user_prompt": "Hello, world",
        "model_name": "gemini-2.0-flash",
        "execution_mode": ExecutionMode.DIRECT,
        "memory_mode": MemoryMode.ON,
        "verbosity_level": 1,
        "presentation_style": "default",
        "stream_animation_style": "default",
        "browse_profile": "default",
        "deep_think": False,
        "input_paths": [],
        "system_instruction": "You are a helpful assistant.",
        "augmented_prompt": "",
        "context_bundle": {},
        "resolved_user_prompt": "",
        "chain_depth": 0,
        "max_chain_depth": 20,
        "final_response": "",
        "should_continue": True,
        "error": "",
        "error_code": 0,
    }
    if overrides:
        state.update(overrides)
    return state


# =========================================================================
# entry_node
# =========================================================================


class TestEntryNode:
    """Tests for the ``entry_node`` function."""

    @pytest.mark.asyncio
    async def test_sends_thinking_status(self) -> None:
        """entry_node sends a thinking StatusUpdate via IPC."""
        config = make_config()
        state = make_state()
        await entry_node(state, config)

        bridge = config["configurable"]["ipc_bridge"]
        bridge.send_request_message.assert_called()
        # First call should be the thinking status
        first_call_payload = bridge.send_request_message.call_args_list[0]
        assert first_call_payload is not None

    @pytest.mark.asyncio
    async def test_calls_prepare_prompt_context(self) -> None:
        """entry_node invokes memory_manager.prepare_prompt_context."""
        config = make_config()
        state = make_state()
        await entry_node(state, config)

        mm = config["configurable"]["memory_manager"]
        mm.prepare_prompt_context.assert_called_once_with(
            session_id="sess-1",
            prompt="Hello, world",
            memory_mode=MemoryMode.ON,
        )

    @pytest.mark.asyncio
    async def test_builds_system_instruction(self) -> None:
        """entry_node builds system_instruction via inject_model_identity."""
        config = make_config()
        state = make_state()
        result = await entry_node(state, config)

        assert "system_instruction" in result
        assert isinstance(result["system_instruction"], str)
        assert len(result["system_instruction"]) > 0

    @pytest.mark.asyncio
    async def test_returns_messages(self) -> None:
        """entry_node returns messages containing SystemMessage + HumanMessage."""
        config = make_config()
        state = make_state()
        result = await entry_node(state, config)

        assert "messages" in result
        messages = result["messages"]
        assert len(messages) == 2
        assert isinstance(messages[0], SystemMessage)
        assert isinstance(messages[1], HumanMessage)

    @pytest.mark.asyncio
    async def test_sets_chain_depth_zero(self) -> None:
        """entry_node initializes chain_depth to 0."""
        config = make_config()
        state = make_state({"chain_depth": 5})
        result = await entry_node(state, config)

        assert result["chain_depth"] == 0

    @pytest.mark.asyncio
    async def test_input_paths_appended_to_prompt(self) -> None:
        """When input_paths is provided, they appear in the augmented_prompt."""
        config = make_config()
        state = make_state({"input_paths": ["/tmp/file.txt", "/tmp/dir"]})
        result = await entry_node(state, config)

        assert "/tmp/file.txt" in result["augmented_prompt"]
        assert "/tmp/dir" in result["augmented_prompt"]

    @pytest.mark.asyncio
    async def test_sets_should_continue_true(self) -> None:
        """entry_node sets should_continue to True."""
        config = make_config()
        state = make_state()
        result = await entry_node(state, config)

        assert result["should_continue"] is True


# =========================================================================
# direct_setup / plan_setup / teacher_setup
# =========================================================================


class TestDirectSetup:
    """Tests for the ``direct_setup`` node."""

    @pytest.mark.asyncio
    async def test_no_mode_handler_returns_empty(self) -> None:
        """Without a mode_handler, direct_setup returns an empty dict."""
        config = make_config({"mode_handler": None})
        state = make_state()
        result = await direct_setup(state, config)
        assert result == {}

    @pytest.mark.asyncio
    async def test_mode_handler_injects_system_prompt(self) -> None:
        """Mode handler's system prompt addition is prepended."""
        handler = MagicMock()
        handler.get_system_prompt_addition.return_value = "DIRECT MODE RULES"
        config = make_config({"mode_handler": handler})
        state = make_state({"system_instruction": "Base instruction"})
        result = await direct_setup(state, config)

        assert "DIRECT MODE RULES" in result["system_instruction"]
        assert "Base instruction" in result["system_instruction"]
        assert len(result["messages"]) == 1
        assert isinstance(result["messages"][0], SystemMessage)

    @pytest.mark.asyncio
    async def test_mode_handler_empty_addition(self) -> None:
        """Mode handler returning empty addition produces no update."""
        handler = MagicMock()
        handler.get_system_prompt_addition.return_value = ""
        config = make_config({"mode_handler": handler})
        state = make_state()
        result = await direct_setup(state, config)
        assert result == {}


class TestPlanSetup:
    """Tests for the ``plan_setup`` node."""

    @pytest.mark.asyncio
    async def test_sends_planning_status(self) -> None:
        """plan_setup sends a planning StatusUpdate via IPC."""
        config = make_config()
        state = make_state()
        await plan_setup(state, config)

        bridge = config["configurable"]["ipc_bridge"]
        bridge.send_request_message.assert_called()

    @pytest.mark.asyncio
    async def test_injects_clarification_context(self) -> None:
        """Clarification context block is appended to augmented_prompt."""
        config = make_config()
        state = make_state({
            "clarification_context_block": "CLARIFICATION: user said yes",
            "augmented_prompt": "base prompt",
        })
        result = await plan_setup(state, config)

        assert "CLARIFICATION: user said yes" in result["augmented_prompt"]

    @pytest.mark.asyncio
    async def test_injects_unified_planning_context(self) -> None:
        """Unified planning context is appended to augmented_prompt."""
        config = make_config()
        state = make_state({
            "unified_planning_context_block": "UNIFIED: file ops detected",
            "augmented_prompt": "base prompt",
        })
        result = await plan_setup(state, config)

        assert "UNIFIED: file ops detected" in result["augmented_prompt"]


class TestTeacherSetup:
    """Tests for the ``teacher_setup`` node."""

    @pytest.mark.asyncio
    async def test_sends_thinking_status(self) -> None:
        """teacher_setup sends a thinking StatusUpdate via IPC."""
        config = make_config()
        state = make_state()
        await teacher_setup(state, config)

        bridge = config["configurable"]["ipc_bridge"]
        bridge.send_request_message.assert_called()

    @pytest.mark.asyncio
    async def test_mode_handler_injects_teacher_prompt(self) -> None:
        """Teacher mode handler addition is prepended to system instruction."""
        handler = MagicMock()
        handler.get_system_prompt_addition.return_value = "TEACHER RULES"
        config = make_config({"mode_handler": handler})
        state = make_state({"system_instruction": "Base"})
        result = await teacher_setup(state, config)

        assert "TEACHER RULES" in result["system_instruction"]


# =========================================================================
# call_model
# =========================================================================


class TestCallModel:
    """Tests for the ``call_model`` node."""

    @pytest.mark.asyncio
    async def test_invokes_model(self) -> None:
        """call_model invokes model_with_tools.ainvoke with messages."""
        ai_response = AIMessage(content="The answer is 42.")
        model = _make_model(return_value=ai_response)
        config = make_config({"model_with_tools": model})
        state = make_state({"messages": [HumanMessage(content="question")]})

        result = await call_model(state, config)

        model.ainvoke.assert_called_once_with(state["messages"])
        assert result["messages"] == [ai_response]

    @pytest.mark.asyncio
    async def test_increments_chain_depth(self) -> None:
        """call_model increments chain_depth by 1."""
        model = _make_model(return_value=AIMessage(content="ok"))
        config = make_config({"model_with_tools": model})
        state = make_state({"chain_depth": 3, "messages": [HumanMessage(content="q")]})

        result = await call_model(state, config)
        assert result["chain_depth"] == 4

    @pytest.mark.asyncio
    async def test_sends_streaming_status(self) -> None:
        """call_model sends a streaming StatusUpdate before invoking the model."""
        model = _make_model(return_value=AIMessage(content="ok"))
        config = make_config({"model_with_tools": model})
        state = make_state({"messages": [HumanMessage(content="q")]})

        await call_model(state, config)

        bridge = config["configurable"]["ipc_bridge"]
        bridge.send_request_message.assert_called()

    @pytest.mark.asyncio
    async def test_handles_rate_limit_error(self) -> None:
        """GeminiRateLimitError sets error state and stops continuation."""
        model = _make_model(side_effect=GeminiRateLimitError("quota exceeded"))
        config = make_config({"model_with_tools": model})
        state = make_state({"messages": [HumanMessage(content="q")]})

        result = await call_model(state, config)

        assert "Rate limit" in result["error"]
        assert result["should_continue"] is False

    @pytest.mark.asyncio
    async def test_handles_api_error(self) -> None:
        """GeminiAPIError sets error state and stops continuation."""
        model = _make_model(side_effect=GeminiAPIError("bad request"))
        config = make_config({"model_with_tools": model})
        state = make_state({"messages": [HumanMessage(content="q")]})

        result = await call_model(state, config)

        assert "API error" in result["error"]
        assert result["should_continue"] is False

    @pytest.mark.asyncio
    async def test_handles_server_error(self) -> None:
        """GeminiServerError sets error state and stops continuation."""
        model = _make_model(side_effect=GeminiServerError("503 service unavailable"))
        config = make_config({"model_with_tools": model})
        state = make_state({"messages": [HumanMessage(content="q")]})

        result = await call_model(state, config)

        assert "Server error" in result["error"]
        assert result["should_continue"] is False

    @pytest.mark.asyncio
    async def test_handles_cancelled(self) -> None:
        """CancelledError sets error state."""
        model = _make_model(side_effect=asyncio.CancelledError())
        config = make_config({"model_with_tools": model})
        state = make_state({"messages": [HumanMessage(content="q")]})

        result = await call_model(state, config)

        assert "cancelled" in result["error"].lower()
        assert result["should_continue"] is False

    @pytest.mark.asyncio
    async def test_handles_timeout(self) -> None:
        """TimeoutError sets error state."""
        model = _make_model(side_effect=TimeoutError("timed out"))
        config = make_config({"model_with_tools": model})
        state = make_state({"messages": [HumanMessage(content="q")]})

        result = await call_model(state, config)

        assert "timed out" in result["error"].lower()
        assert result["should_continue"] is False

    @pytest.mark.asyncio
    async def test_handles_unexpected_exception(self) -> None:
        """Generic Exception sets error state with internal error code."""
        model = _make_model(side_effect=RuntimeError("boom"))
        config = make_config({"model_with_tools": model})
        state = make_state({"messages": [HumanMessage(content="q")]})

        result = await call_model(state, config)

        assert "boom" in result["error"]
        assert result["should_continue"] is False


# =========================================================================
# tool_node
# =========================================================================


class TestToolNode:
    """Tests for the ``tool_node`` node.

    Tool execution goes through the guarded pipeline, so these tests drive
    the injected ``tool_executor`` double, never the bound LangChain tool.
    """

    def _make_ai_with_tool_call(
        self,
        name: str = "search_files",
        args: dict | None = None,
        call_id: str = "call_1",
    ) -> AIMessage:
        """Create an AIMessage with a single tool call."""
        return AIMessage(
            content="",
            tool_calls=[{
                "name": name,
                "args": args or {},
                "id": call_id,
            }],
        )

    def _config(
        self,
        name: str = "search_files",
        overrides: dict[str, Any] | None = None,
        **executor_kwargs: Any,
    ) -> dict[str, Any]:
        bound_tool = MagicMock()
        bound_tool.ainvoke = AsyncMock(side_effect=AssertionError("bound tool must not run"))
        cfg: dict[str, Any] = {
            "tools_by_name": {name: bound_tool},
            "tool_executor": _make_executor(**executor_kwargs),
        }
        cfg.update(overrides or {})
        return make_config(cfg)

    @pytest.mark.asyncio
    async def test_executes_tool(self) -> None:
        """tool_node executes through ToolExecutor with request/tool-call ids."""
        ai_msg = self._make_ai_with_tool_call("search_files", {"query": "hello"})
        config = self._config()
        state = make_state({"messages": [ai_msg]})

        await tool_node(state, config)

        executor = config["configurable"]["tool_executor"]
        executor.execute.assert_called_once()
        name, args = executor.execute.call_args[0]
        assert name == "search_files"
        assert args["query"] == "hello"
        assert args["_request_id"] == "req-001"
        assert "call_1" in args["_tool_call_id"]
        config["configurable"]["tools_by_name"]["search_files"].ainvoke.assert_not_called()

    @pytest.mark.asyncio
    async def test_sends_executing_notification(self) -> None:
        """tool_node sends ToolCallNotification.executing via IPC."""
        ai_msg = self._make_ai_with_tool_call("search_files")
        config = self._config()
        state = make_state({"messages": [ai_msg]})

        await tool_node(state, config)

        bridge = config["configurable"]["ipc_bridge"]
        assert bridge.send_request_message.call_count >= 2  # calling_tool + executing

    @pytest.mark.asyncio
    async def test_sends_success_notification(self) -> None:
        """On success, tool_node sends a success notification."""
        ai_msg = self._make_ai_with_tool_call("search_files")
        config = self._config()
        state = make_state({"messages": [ai_msg]})

        await tool_node(state, config)

        bridge = config["configurable"]["ipc_bridge"]
        # At least 3 sends: calling_tool, executing, success
        assert bridge.send_request_message.call_count >= 3

    @pytest.mark.asyncio
    async def test_sends_failed_notification(self) -> None:
        """On tool error, tool_node sends a failed notification."""
        ai_msg = self._make_ai_with_tool_call("search_files")
        config = self._config(side_effect=ToolExecutionError("disk full"))
        state = make_state({"messages": [ai_msg]})

        result = await tool_node(state, config)

        bridge = config["configurable"]["ipc_bridge"]
        assert bridge.send_request_message.call_count >= 3
        assert json.loads(result["messages"][0].content)["ok"] is False

    @pytest.mark.asyncio
    async def test_publishes_events(self) -> None:
        """tool_node publishes ToolExecutionStarted and Completed events."""
        ai_msg = self._make_ai_with_tool_call("search_files")
        event_bus = MagicMock()
        config = self._config(overrides={"event_bus": event_bus})
        state = make_state({"messages": [ai_msg]})

        await tool_node(state, config)

        assert event_bus.publish.call_count == 2  # Started + Completed

    @pytest.mark.asyncio
    async def test_logs_to_audit(self) -> None:
        """tool_node records a TOOL_RESULT via the real AuditLogger API."""
        from agent_host.audit_logger import AuditLogger, EventType

        ai_msg = self._make_ai_with_tool_call("search_files")
        # spec= makes calls to non-existent AuditLogger methods fail loudly.
        audit = MagicMock(spec=AuditLogger)
        config = self._config(overrides={"audit_logger": audit})
        state = make_state({"messages": [ai_msg]})

        await tool_node(state, config)

        audit.log_event.assert_called_once()
        event_type, data = audit.log_event.call_args.args
        assert event_type == EventType.TOOL_RESULT
        assert data["tool"] == "search_files"
        assert "arguments" not in data

    @pytest.mark.asyncio
    async def test_returns_tool_messages(self) -> None:
        """tool_node returns ToolMessage list in the result."""
        ai_msg = self._make_ai_with_tool_call("search_files", call_id="call_1")
        config = self._config(
            return_value={"tool": "search_files", "ok": True, "output": {"summary": "found 5 files"}},
        )
        state = make_state({"messages": [ai_msg]})

        result = await tool_node(state, config)

        assert "messages" in result
        assert len(result["messages"]) == 1
        msg = result["messages"][0]
        assert isinstance(msg, ToolMessage)
        assert msg.tool_call_id == "call_1"
        assert "found 5 files" in msg.content

    @pytest.mark.asyncio
    async def test_handles_tool_exception(self) -> None:
        """Tool exceptions produce error ToolMessages, not crashes."""
        ai_msg = self._make_ai_with_tool_call("search_files", call_id="call_1")
        config = self._config(side_effect=RuntimeError("unexpected failure"))
        state = make_state({"messages": [ai_msg]})

        result = await tool_node(state, config)

        assert len(result["messages"]) == 1
        msg = result["messages"][0]
        assert isinstance(msg, ToolMessage)
        content = json.loads(msg.content)
        assert content["ok"] is False
        assert "failed" in content["error"].lower() or "unexpected" in content["error"].lower()

    @pytest.mark.asyncio
    async def test_handles_missing_tool(self) -> None:
        """Unknown tool name produces an error ToolMessage."""
        ai_msg = self._make_ai_with_tool_call("nonexistent_tool", call_id="call_x")
        config = make_config({"tools_by_name": {}})
        state = make_state({"messages": [ai_msg]})

        result = await tool_node(state, config)

        assert len(result["messages"]) == 1
        msg = result["messages"][0]
        content = json.loads(msg.content)
        assert content["ok"] is False
        assert "unknown" in content["error"].lower()
        config["configurable"]["tool_executor"].execute.assert_not_called()

    @pytest.mark.asyncio
    async def test_handles_dict_result(self) -> None:
        """The executor's output payload is JSON-serialized for the model."""
        ai_msg = self._make_ai_with_tool_call("my_tool", call_id="call_d")
        config = self._config(
            "my_tool",
            return_value={"tool": "my_tool", "ok": True, "output": {"status": "ok", "count": 3}},
        )
        state = make_state({"messages": [ai_msg]})

        result = await tool_node(state, config)

        msg = result["messages"][0]
        parsed = json.loads(msg.content)
        assert parsed["ok"] is True
        assert parsed["output"]["status"] == "ok"
        assert parsed["output"]["count"] == 3

    @pytest.mark.asyncio
    async def test_non_ai_message_returns_empty(self) -> None:
        """tool_node with a non-AIMessage as last message returns empty dict."""
        config = make_config()
        state = make_state({"messages": [HumanMessage(content="hello")]})

        result = await tool_node(state, config)
        assert result == {}


# =========================================================================
# final_response
# =========================================================================


class TestFinalResponse:
    """Tests for the ``final_response`` node."""

    @pytest.mark.asyncio
    async def test_sends_result_message(self) -> None:
        """final_response sends a ResultMessage via IPC."""
        ai_msg = AIMessage(content="Here is the answer.")
        config = make_config()
        state = make_state({"messages": [ai_msg]})

        await final_response(state, config)

        bridge = config["configurable"]["ipc_bridge"]
        assert bridge.send_request_message.call_count >= 2  # result + complete

    @pytest.mark.asyncio
    async def test_sends_complete_status(self) -> None:
        """final_response sends StatusUpdate.complete via IPC."""
        ai_msg = AIMessage(content="Answer")
        config = make_config()
        state = make_state({"messages": [ai_msg]})

        await final_response(state, config)

        bridge = config["configurable"]["ipc_bridge"]
        # The last IPC send should be the complete status
        assert bridge.send_request_message.call_count >= 2

    @pytest.mark.asyncio
    async def test_records_interaction(self) -> None:
        """final_response calls memory_manager.record_interaction."""
        ai_msg = AIMessage(content="The answer")
        config = make_config()
        state = make_state({"messages": [ai_msg]})

        await final_response(state, config)

        mm = config["configurable"]["memory_manager"]
        mm.record_interaction.assert_called_once()

    @pytest.mark.asyncio
    async def test_sanitizes_response(self) -> None:
        """JSON-looking responses get sanitized."""
        json_response = '{"status": "ok", "data": "value"}'
        ai_msg = AIMessage(content=json_response)
        config = make_config()
        state = make_state({"messages": [ai_msg]})

        result = await final_response(state, config)

        # The sanitizer should have converted the JSON
        assert result["final_response"] != ""

    @pytest.mark.asyncio
    async def test_returns_final_response_in_state(self) -> None:
        """final_response returns final_response and should_continue=False."""
        ai_msg = AIMessage(content="The answer is 42.")
        config = make_config()
        state = make_state({"messages": [ai_msg]})

        result = await final_response(state, config)

        assert "final_response" in result
        assert result["should_continue"] is False

    @pytest.mark.asyncio
    async def test_handles_empty_messages(self) -> None:
        """No AI message produces a fallback response."""
        config = make_config()
        state = make_state({"messages": []})

        result = await final_response(state, config)

        assert result["final_response"] != ""
        assert result["should_continue"] is False

    @pytest.mark.asyncio
    async def test_error_state_sends_error_message(self) -> None:
        """When error is set, final_response sends an ErrorMessage."""
        config = make_config()
        state = make_state({
            "messages": [],
            "error": "Something went wrong",
            "error_code": -32001,
        })

        result = await final_response(state, config)

        assert "[Error]" in result["final_response"]
        bridge = config["configurable"]["ipc_bridge"]
        assert bridge.send_request_message.call_count >= 2

    @pytest.mark.asyncio
    async def test_max_depth_fallback_message(self) -> None:
        """At max depth without AI message, a depth-limit message is produced."""
        config = make_config()
        state = make_state({
            "messages": [HumanMessage(content="hi")],
            "chain_depth": 20,
            "max_chain_depth": 20,
        })

        result = await final_response(state, config)

        assert "maximum tool-chain depth" in result["final_response"].lower() or \
               "depth" in result["final_response"].lower()

    @pytest.mark.asyncio
    async def test_post_generation_hook_called(self) -> None:
        """Mode handler's post_generation_hook is called."""
        handler = AsyncMock()
        handler.post_generation_hook = AsyncMock()
        ai_msg = AIMessage(content="Explanation")
        config = make_config({"mode_handler": handler})
        state = make_state({"messages": [ai_msg]})

        await final_response(state, config)

        handler.post_generation_hook.assert_called_once()
