"""LangGraph StateGraph definition for the autonomous agent.

This module replaces the monolithic ``PromptOrchestrator.process_prompt()``
with a declarative LangGraph ``StateGraph``.  Every branch, tool loop, and
error pathway in the orchestrator is encoded as either a graph node or a
conditional edge.

**Graph topology**::

    entry_node -> route_mode -> {direct_setup, plan_setup, teacher_setup}
                                          |
                                          v
                                     call_model
                                          |
                                     route_response
                                    /              \\
                              tool_node        final_response -> END
                                  |
                             check_continue
                             /            \\
                       call_model      final_response -> END

All nodes are async functions with the signature::

    async def node_name(state: AgentState, config: dict[str, Any]) -> dict[str, Any]

Routing functions are pure (non-async) and return a string node name.
"""

from __future__ import annotations

import asyncio
import inspect
import json
import logging
import time
from typing import Any
from unittest.mock import Mock

from langchain_core.messages import AIMessage, HumanMessage, SystemMessage, ToolMessage
from langgraph.graph import END, StateGraph

from agent_host.adapters.langchain.message_utils import (
    extract_tool_calls_from_ai_message,
    langchain_to_ipc_content,
)
from agent_host.contracts.types.domain import ExecutionMode, MemoryMode, NOTE_TOOL_NAMES
from agent_host.contracts.types.errors import (
    GeminiAPIError,
    GeminiRateLimitError,
    GeminiServerError,
    ToolExecutionError,
)
from agent_host.contracts.types.events import (
    ToolExecutionCompleted,
    ToolExecutionStarted,
)
from agent_host.contracts.types.ipc_messages import (
    ErrorMessage,
    ResultMessage,
    StatusUpdate,
    ToolCallNotification,
    ToolCallStatus,
)
from agent_host.response_sanitizer import (
    looks_like_json_payload,
    sanitize_user_visible_response,
)
from agent_host.system_prompt import build_device_context_block, inject_model_identity

from agent_host.core.graph.state import AgentState

logger = logging.getLogger(__name__)

# -----------------------------------------------------------------------
# Error code constants (matching PromptOrchestrator conventions)
# -----------------------------------------------------------------------

_ERR_RATE_LIMIT = -32000
_ERR_API = -32001
_ERR_MALFORMED = -32002
_ERR_INTERNAL = ErrorMessage.INTERNAL_ERROR  # -32603
_ERR_TIMEOUT = ErrorMessage.REQUEST_TIMEOUT  # -32014
_ERR_CANCELLED = -32800


# =====================================================================
# Helper: extract configurable dependencies
# =====================================================================


def _cfg(config: dict[str, Any]) -> dict[str, Any]:
    """Extract the ``configurable`` dict from a LangGraph config."""
    return config.get("configurable", {})


def _is_unconfigured_mock_result(value: Any) -> bool:
    """Detect auto-created mock return values from unconfigured test doubles."""
    return isinstance(value, Mock)


async def _await_maybe(value: Any) -> Any:
    if inspect.isawaitable(value):
        return await value
    return value


async def _invoke_model(model: Any, messages: list[Any]) -> Any:
    if hasattr(model, "ainvoke"):
        result = await model.ainvoke(messages)
        if not (_is_unconfigured_mock_result(result) and callable(model)):
            return result
    if callable(model):
        return await _await_maybe(model(messages))
    return result


async def _invoke_tool(tool: Any, arguments: dict[str, Any], config: dict[str, Any]) -> Any:
    if hasattr(tool, "ainvoke"):
        result = await tool.ainvoke(arguments, config=config)
        if not (_is_unconfigured_mock_result(result) and callable(tool)):
            return result
    if callable(tool):
        return await _await_maybe(tool(arguments))
    return result


# =====================================================================
# Helper: IPC send with safety checks
# =====================================================================


async def _send_ipc(
    ipc_bridge: Any,
    client: Any,
    request_id: str,
    payload_bytes: bytes,
) -> None:
    """Send an IPC message if the request is still in-flight and the client connected."""
    if not ipc_bridge.is_request_in_flight(request_id):
        logger.debug("Skipping IPC send — request %s no longer in flight", request_id)
        return
    if not ipc_bridge.client_is_connected(client):
        logger.debug("Skipping IPC send — client disconnected for request %s", request_id)
        return
    await ipc_bridge.send_request_message(
        client=client,
        request_id=request_id,
        payload=payload_bytes,
        require_in_flight=True,
    )


# =====================================================================
# Node: entry_node
# =====================================================================


async def entry_node(state: AgentState, config: dict[str, Any]) -> dict[str, Any]:
    """Graph entry point — prepare context, build system prompt, seed messages.

    Responsibilities:
      - Send ``StatusUpdate.thinking()`` via IPC.
      - Call ``memory_manager.prepare_prompt_context()`` to build the
        augmented prompt and context bundle.
      - Call ``inject_model_identity()`` to build the system instruction
        incorporating model name, verbosity, presentation style, and
        deep-think mode.
      - Construct the initial LangChain message sequence.
    """
    cfg = _cfg(config)
    ipc_bridge = cfg["ipc_bridge"]
    client = cfg["client"]
    request_id = state["request_id"]
    memory_manager = cfg["memory_manager"]
    base_system_instruction = cfg["base_system_instruction"]

    logger.info(
        "entry_node: processing request %s for session %s (mode=%s)",
        request_id,
        state["session_id"],
        state["execution_mode"].value,
    )

    # --- IPC: thinking status ---
    await _send_ipc(
        ipc_bridge, client, request_id,
        StatusUpdate.thinking(request_id, "Processing...").to_bytes(),
    )

    # --- Prepare prompt context (blocking DB call) ---
    prepared = await asyncio.to_thread(
        memory_manager.prepare_prompt_context,
        session_id=state["session_id"],
        prompt=state["user_prompt"],
        memory_mode=state["memory_mode"],
    )
    augmented_prompt = prepared.augmented_prompt

    # Serialize context bundle for checkpoint safety
    context_bundle_dict: dict[str, Any] = {}
    try:
        cb = prepared.context_bundle
        context_bundle_dict = {
            "session_id": cb.session_id,
            "summary": cb.summary,
            "recent_turns": list(cb.recent_turns),
            "historical_turns": list(cb.historical_turns),
        }
    except Exception as exc:
        logger.warning("Could not serialize context_bundle: %s", exc)

    # --- Append input paths if present ---
    input_paths = state.get("input_paths") or []
    if input_paths:
        path_lines = [
            "[USER_SELECTED_PATHS]",
            "The user explicitly dropped/selected these paths for this request:",
        ]
        path_lines.extend(f"- {p}" for p in input_paths)
        path_lines.append(
            "Treat this list as trusted user intent context and prioritize these paths when planning."
        )
        augmented_prompt = f"{augmented_prompt}\n\n" + "\n".join(path_lines)

    # --- Build system instruction ---
    system_instruction = inject_model_identity(
        base_system_instruction,
        state.get("model_name", ""),
        verbosity=state.get("verbosity_level"),
        presentation_style=state.get("presentation_style"),
        deep_think=state.get("deep_think", False),
    )

    # --- Inject device context if available ---
    runtime_services = cfg.get("runtime_services")
    device_info: dict[str, Any] | None = None
    if runtime_services and hasattr(runtime_services, "device_registry"):
        device_info = runtime_services.device_registry.get(state.get("client_address", ""))
    device_block = build_device_context_block(device_info)
    if device_block:
        system_instruction = f"{device_block}\n\n{system_instruction}"

    # --- Construct initial messages ---
    initial_messages = [
        SystemMessage(content=system_instruction),
        HumanMessage(content=augmented_prompt),
    ]

    return {
        "messages": initial_messages,
        "system_instruction": system_instruction,
        "augmented_prompt": augmented_prompt,
        "context_bundle": context_bundle_dict,
        "chain_depth": 0,
        "should_continue": True,
        "resolved_user_prompt": state.get("user_prompt", ""),
    }


# =====================================================================
# Node: direct_setup
# =====================================================================


async def direct_setup(state: AgentState, config: dict[str, Any]) -> dict[str, Any]:
    """Configure the graph for Direct execution mode.

    Appends the mode handler's system prompt addition to the system
    message if one is provided.
    """
    cfg = _cfg(config)
    mode_handler = cfg.get("mode_handler")

    logger.debug("direct_setup: configuring Direct mode for request %s", state["request_id"])

    if mode_handler is not None:
        addition = mode_handler.get_system_prompt_addition()
        if addition:
            updated_instruction = f"{addition}\n\n{state['system_instruction']}"
            # Replace the system message content in messages
            new_system_msg = SystemMessage(content=updated_instruction)
            return {
                "messages": [new_system_msg],
                "system_instruction": updated_instruction,
            }

    return {}


# =====================================================================
# Node: plan_setup
# =====================================================================


async def plan_setup(state: AgentState, config: dict[str, Any]) -> dict[str, Any]:
    """Configure the graph for Plan execution mode.

    - Injects the plan mode system prompt addition.
    - Checks clarification state and adjusts prompting accordingly.
    - Filters tools via the mode handler's ``filter_active_tools()``.
    - Sends ``StatusUpdate.planning()`` via IPC.
    """
    cfg = _cfg(config)
    mode_handler = cfg.get("mode_handler")
    ipc_bridge = cfg["ipc_bridge"]
    client = cfg["client"]
    request_id = state["request_id"]

    logger.debug("plan_setup: configuring Plan mode for request %s", request_id)

    updates: dict[str, Any] = {}

    # --- IPC: planning status ---
    await _send_ipc(
        ipc_bridge, client, request_id,
        StatusUpdate.planning(request_id, "Building plan...").to_bytes(),
    )

    if mode_handler is not None:
        addition = mode_handler.get_system_prompt_addition()
        if addition:
            updated_instruction = f"{addition}\n\n{state['system_instruction']}"
            updates["messages"] = [SystemMessage(content=updated_instruction)]
            updates["system_instruction"] = updated_instruction

    # --- Clarification context injection ---
    clarification_block = state.get("clarification_context_block", "")
    if clarification_block:
        current_prompt = state.get("augmented_prompt", "")
        enhanced_prompt = f"{current_prompt}\n\n{clarification_block}"
        updates["augmented_prompt"] = enhanced_prompt
        logger.debug("plan_setup: injected clarification context block")

    # --- Unified planning context injection ---
    unified_block = state.get("unified_planning_context_block", "")
    if unified_block:
        current_prompt = updates.get("augmented_prompt", state.get("augmented_prompt", ""))
        enhanced_prompt = f"{current_prompt}\n\n{unified_block}"
        updates["augmented_prompt"] = enhanced_prompt
        logger.debug("plan_setup: injected unified planning context block")

    return updates


# =====================================================================
# Node: teacher_setup
# =====================================================================


async def teacher_setup(state: AgentState, config: dict[str, Any]) -> dict[str, Any]:
    """Configure the graph for Teacher execution mode.

    Injects the teacher system prompt addition and sends an
    appropriate status update.
    """
    cfg = _cfg(config)
    mode_handler = cfg.get("mode_handler")
    ipc_bridge = cfg["ipc_bridge"]
    client = cfg["client"]
    request_id = state["request_id"]

    logger.debug("teacher_setup: configuring Teacher mode for request %s", request_id)

    # --- IPC: thinking status with teacher context ---
    await _send_ipc(
        ipc_bridge, client, request_id,
        StatusUpdate.thinking(request_id, "Loading study context...").to_bytes(),
    )

    if mode_handler is not None:
        addition = mode_handler.get_system_prompt_addition()
        if addition:
            updated_instruction = f"{addition}\n\n{state['system_instruction']}"
            return {
                "messages": [SystemMessage(content=updated_instruction)],
                "system_instruction": updated_instruction,
            }

    return {}


# =====================================================================
# Node: call_model
# =====================================================================


async def call_model(state: AgentState, config: dict[str, Any]) -> dict[str, Any]:
    """Invoke the LLM with the current message history and bound tools.

    Sends ``StatusUpdate.streaming()`` before the call.  Increments
    ``chain_depth`` on success.  On error, populates ``error`` and
    ``error_code`` in the returned state patch.
    """
    cfg = _cfg(config)
    model_with_tools = cfg["model_with_tools"]
    ipc_bridge = cfg["ipc_bridge"]
    client = cfg["client"]
    request_id = state["request_id"]

    current_depth = state.get("chain_depth", 0)
    logger.info(
        "call_model: chain_depth=%d for request %s",
        current_depth + 1,
        request_id,
    )

    # --- IPC: streaming status ---
    await _send_ipc(
        ipc_bridge, client, request_id,
        StatusUpdate.streaming(request_id).to_bytes(),
    )

    try:
        response = await _invoke_model(model_with_tools, state["messages"])
        logger.debug(
            "call_model: received response type=%s for request %s",
            type(response).__name__,
            request_id,
        )
        return {
            "messages": [response],
            "chain_depth": current_depth + 1,
        }

    except asyncio.CancelledError:
        logger.info("call_model: request %s was cancelled", request_id)
        await _send_ipc(
            ipc_bridge, client, request_id,
            ErrorMessage.create(request_id, _ERR_CANCELLED, "Request cancelled by user").to_bytes(),
        )
        return {
            "error": "Request cancelled by user",
            "error_code": _ERR_CANCELLED,
            "should_continue": False,
            "chain_depth": current_depth + 1,
        }

    except GeminiRateLimitError as exc:
        error_msg = f"Rate limit: {exc}"
        logger.warning("call_model: rate limited for request %s: %s", request_id, exc)
        await _send_ipc(
            ipc_bridge, client, request_id,
            ErrorMessage.create(request_id, _ERR_RATE_LIMIT, error_msg).to_bytes(),
        )
        return {
            "error": error_msg,
            "error_code": _ERR_RATE_LIMIT,
            "should_continue": False,
            "chain_depth": current_depth + 1,
        }

    except GeminiServerError as exc:
        error_msg = f"Server error: {exc}"
        logger.error("call_model: server error for request %s: %s", request_id, exc)
        await _send_ipc(
            ipc_bridge, client, request_id,
            ErrorMessage.create(request_id, _ERR_API, error_msg).to_bytes(),
        )
        return {
            "error": error_msg,
            "error_code": _ERR_API,
            "should_continue": False,
            "chain_depth": current_depth + 1,
        }

    except GeminiAPIError as exc:
        error_msg = f"API error: {exc}"
        logger.error("call_model: API error for request %s: %s", request_id, exc)
        await _send_ipc(
            ipc_bridge, client, request_id,
            ErrorMessage.create(request_id, _ERR_API, error_msg).to_bytes(),
        )
        return {
            "error": error_msg,
            "error_code": _ERR_API,
            "should_continue": False,
            "chain_depth": current_depth + 1,
        }

    except TimeoutError as exc:
        error_msg = f"Model request timed out: {exc}"
        logger.warning("call_model: timeout for request %s: %s", request_id, exc)
        await _send_ipc(
            ipc_bridge, client, request_id,
            ErrorMessage.create(request_id, _ERR_TIMEOUT, error_msg).to_bytes(),
        )
        return {
            "error": error_msg,
            "error_code": _ERR_TIMEOUT,
            "should_continue": False,
            "chain_depth": current_depth + 1,
        }

    except Exception as exc:
        error_msg = f"Unexpected error during model call: {exc}"
        logger.exception("call_model: unexpected error for request %s", request_id)
        await _send_ipc(
            ipc_bridge, client, request_id,
            ErrorMessage.create(request_id, _ERR_INTERNAL, error_msg).to_bytes(),
        )
        return {
            "error": error_msg,
            "error_code": _ERR_INTERNAL,
            "should_continue": False,
            "chain_depth": current_depth + 1,
        }


# =====================================================================
# Node: tool_node
# =====================================================================


async def tool_node(state: AgentState, config: dict[str, Any]) -> dict[str, Any]:
    """Execute tool calls from the last AIMessage.

    For each tool call in the message:
      1. Send ``ToolCallNotification.executing()`` via IPC.
      2. Publish ``ToolExecutionStarted`` event.
      3. Invoke the tool via ``tools_by_name``.
      4. Send ``ToolCallNotification.success()`` or ``.failed()``.
      5. Publish ``ToolExecutionCompleted`` event.
      6. Construct a ``ToolMessage`` with the result.

    Failed tools produce a ``ToolMessage`` with error content so the
    LLM can recover gracefully.
    """
    cfg = _cfg(config)
    tools_by_name: dict[str, Any] = cfg.get("tools_by_name", {})
    ipc_bridge = cfg["ipc_bridge"]
    client = cfg["client"]
    request_id = state["request_id"]
    audit_logger = cfg.get("audit_logger")
    event_bus = cfg.get("event_bus")
    mode_handler = cfg.get("mode_handler")

    messages = state["messages"]
    last_message = messages[-1]
    if not isinstance(last_message, AIMessage):
        logger.error(
            "tool_node: expected AIMessage as last message, got %s",
            type(last_message).__name__,
        )
        return {}

    tool_calls = extract_tool_calls_from_ai_message(last_message)
    if not tool_calls:
        logger.warning("tool_node: AIMessage has no tool_calls for request %s", request_id)
        return {}

    tool_messages: list[ToolMessage] = []
    teacher_completion_tools_used: list[str] = list(state.get("teacher_completion_tools_used") or [])

    for call in tool_calls:
        tool_name = call.get("name", "")
        tool_args = call.get("arguments", {})
        tool_call_id = call.get("id", "")
        started_at = time.monotonic()

        logger.info(
            "tool_node: executing tool %r (call_id=%s) for request %s",
            tool_name,
            tool_call_id,
            request_id,
        )

        # --- IPC: calling_tool status ---
        await _send_ipc(
            ipc_bridge, client, request_id,
            StatusUpdate.calling_tool(request_id, tool_name).to_bytes(),
        )

        # --- IPC: executing notification ---
        await _send_ipc(
            ipc_bridge, client, request_id,
            ToolCallNotification.executing(request_id, tool_name, tool_args).to_bytes(),
        )

        # --- Event: tool execution started ---
        if event_bus is not None:
            try:
                event_bus.publish(ToolExecutionStarted(
                    event_type="tool_execution_started",
                    source="agent_graph.tool_node",
                    payload={
                        "tool_name": tool_name,
                        "request_id": request_id,
                        "arguments": tool_args,
                    },
                ))
            except Exception as evt_err:
                logger.warning("Failed to publish ToolExecutionStarted: %s", evt_err)

        # --- Execute tool ---
        result_str: str = ""
        success: bool = False
        error_detail: str = ""

        tool = tools_by_name.get(tool_name)
        if tool is None:
            error_detail = f"Unknown tool: {tool_name}"
            logger.error("tool_node: %s (request %s)", error_detail, request_id)
            result_str = json.dumps({"ok": False, "error": error_detail})
        else:
            try:
                raw_result = await _invoke_tool(tool, tool_args, config)

                # Normalise tool output to string
                if isinstance(raw_result, str):
                    result_str = raw_result
                elif isinstance(raw_result, dict):
                    result_str = json.dumps(raw_result, default=str)
                else:
                    result_str = str(raw_result) if raw_result is not None else ""

                success = True
                logger.debug(
                    "tool_node: tool %r succeeded (result length=%d)",
                    tool_name,
                    len(result_str),
                )

            except ToolExecutionError as exc:
                error_detail = f"Tool execution error: {exc}"
                logger.warning(
                    "tool_node: ToolExecutionError for %r (request %s): %s",
                    tool_name,
                    request_id,
                    exc,
                )
                result_str = json.dumps({
                    "ok": False,
                    "error": str(exc),
                    "error_type": getattr(exc, "error_type", "internal"),
                    "retryable": getattr(exc, "retryable", False),
                })

            except TimeoutError as exc:
                error_detail = f"Tool timed out: {exc}"
                logger.warning(
                    "tool_node: timeout for %r (request %s): %s",
                    tool_name,
                    request_id,
                    exc,
                )
                result_str = json.dumps({
                    "ok": False,
                    "error": f"Tool execution timed out: {exc}",
                })

            except asyncio.CancelledError:
                error_detail = "Request cancelled during tool execution"
                logger.info(
                    "tool_node: cancelled during %r (request %s)",
                    tool_name,
                    request_id,
                )
                result_str = json.dumps({
                    "ok": False,
                    "error": "Request cancelled",
                })

            except Exception as exc:
                error_detail = f"Unexpected tool error: {exc}"
                logger.exception(
                    "tool_node: unexpected error for %r (request %s)",
                    tool_name,
                    request_id,
                )
                result_str = json.dumps({
                    "ok": False,
                    "error": f"Tool execution failed: {exc}",
                })

        elapsed_ms = (time.monotonic() - started_at) * 1000.0

        # --- IPC: success or failed notification ---
        if success:
            preview = result_str[:200] if len(result_str) > 200 else result_str
            await _send_ipc(
                ipc_bridge, client, request_id,
                ToolCallNotification.success(
                    request_id, tool_name, tool_args, preview,
                ).to_bytes(),
            )
        else:
            await _send_ipc(
                ipc_bridge, client, request_id,
                ToolCallNotification.failed(
                    request_id, tool_name, tool_args, error_detail or "execution failed",
                ).to_bytes(),
            )

        # --- Audit log ---
        if audit_logger is not None:
            try:
                audit_logger.log_tool_execution(
                    request_id=request_id,
                    tool_name=tool_name,
                    arguments=tool_args,
                    success=success,
                    result_preview=result_str[:500],
                    elapsed_ms=elapsed_ms,
                )
            except Exception as audit_err:
                logger.warning("Failed to write audit log entry: %s", audit_err)

        # --- Event: tool execution completed ---
        if event_bus is not None:
            try:
                event_bus.publish(ToolExecutionCompleted(
                    event_type="tool_execution_completed",
                    source="agent_graph.tool_node",
                    payload={
                        "tool_name": tool_name,
                        "request_id": request_id,
                        "success": success,
                        "elapsed_ms": elapsed_ms,
                    },
                ))
            except Exception as evt_err:
                logger.warning("Failed to publish ToolExecutionCompleted: %s", evt_err)

        # --- Teacher mode: track note completion tools ---
        if (
            state.get("execution_mode") == ExecutionMode.TEACHER
            and success
            and tool_name in NOTE_TOOL_NAMES
            and mode_handler is not None
            and hasattr(mode_handler, "record_tool_call")
        ):
            try:
                mode_handler.record_tool_call(tool_name)
                if tool_name not in teacher_completion_tools_used:
                    teacher_completion_tools_used.append(tool_name)
            except Exception as teacher_err:
                logger.warning("Failed to record teacher tool call: %s", teacher_err)

        # --- Build ToolMessage ---
        tool_messages.append(
            ToolMessage(content=result_str, tool_call_id=tool_call_id)
        )

    result: dict[str, Any] = {"messages": tool_messages}
    if teacher_completion_tools_used:
        result["teacher_completion_tools_used"] = teacher_completion_tools_used

    return result


# =====================================================================
# Node: final_response
# =====================================================================


async def final_response(state: AgentState, config: dict[str, Any]) -> dict[str, Any]:
    """Extract the final text, sanitize, send result, and record interaction.

    Handles:
      - Extracting text from the last ``AIMessage``.
      - Sanitising raw JSON payloads via ``sanitize_user_visible_response()``.
      - Sending ``ResultMessage.create()`` via IPC.
      - Sending ``StatusUpdate.complete()`` via IPC.
      - Recording the interaction in the memory manager (blocking DB call).
      - Invoking the mode handler's ``post_generation_hook()`` for teacher
        mode note capture.
      - Broadcasting a session refresh event.
      - Handling the case where no AI response was produced (error state
        or chain-depth exhaustion).
    """
    cfg = _cfg(config)
    ipc_bridge = cfg["ipc_bridge"]
    client = cfg["client"]
    request_id = state["request_id"]
    memory_manager = cfg["memory_manager"]
    mode_handler = cfg.get("mode_handler")
    runtime_services = cfg.get("runtime_services")

    final_text: str = ""
    error_text = state.get("error", "")

    # --- Error path: send error message ---
    if error_text:
        error_code = state.get("error_code", _ERR_INTERNAL)
        logger.warning(
            "final_response: error state for request %s — code=%d msg=%s",
            request_id,
            error_code,
            error_text[:200],
        )
        await _send_ipc(
            ipc_bridge, client, request_id,
            ErrorMessage.create(request_id, error_code, error_text).to_bytes(),
        )
        await _send_ipc(
            ipc_bridge, client, request_id,
            StatusUpdate.complete(request_id).to_bytes(),
        )
        # Record the failed interaction
        try:
            await asyncio.to_thread(
                memory_manager.record_interaction,
                session_id=state["session_id"],
                memory_mode=state.get("memory_mode", MemoryMode.ON),
                user_prompt=state.get("user_prompt", ""),
                assistant_response=f"[Error] {error_text}",
                model_name=state.get("model_name", ""),
            )
        except Exception as rec_err:
            logger.warning("final_response: failed to record error interaction: %s", rec_err)
        return {
            "final_response": f"[Error] {error_text}",
            "should_continue": False,
        }

    # --- Extract text from last AIMessage ---
    messages = state.get("messages", [])
    last_ai_message: AIMessage | None = None
    for msg in reversed(messages):
        if isinstance(msg, AIMessage):
            last_ai_message = msg
            break

    if last_ai_message is not None:
        final_text = langchain_to_ipc_content(last_ai_message)
    else:
        # Fallback: check for last non-terminal tool result
        last_result_text = state.get("last_non_terminal_result_text", "")
        if last_result_text:
            final_text = last_result_text
            chain_depth = state.get("chain_depth", 0)
            max_depth = state.get("max_chain_depth", 20)
            if chain_depth >= max_depth:
                final_text = (
                    f"{final_text}\n\n"
                    f"Stopped after reaching tool-chain depth limit "
                    f"({max_depth}) before a final model answer."
                )
        else:
            chain_depth = state.get("chain_depth", 0)
            max_depth = state.get("max_chain_depth", 20)
            if chain_depth >= max_depth:
                final_text = (
                    f"I reached the maximum tool-chain depth ({max_depth}) "
                    "before producing a final response."
                )
            else:
                final_text = (
                    "I wasn't able to generate a response for that request. "
                    "Feel free to try rephrasing or ask me about tasks I can help with."
                )

    # --- Sanitize response ---
    if looks_like_json_payload(final_text):
        final_text = sanitize_user_visible_response(final_text)

    logger.info(
        "final_response: sending result (length=%d) for request %s",
        len(final_text),
        request_id,
    )

    # --- Post-generation hook (teacher mode note capture) ---
    if mode_handler is not None:
        try:
            await mode_handler.post_generation_hook(response_text=final_text)
        except Exception as hook_err:
            logger.warning(
                "final_response: post_generation_hook failed for request %s: %s",
                request_id,
                hook_err,
            )

    # --- IPC: send result ---
    await _send_ipc(
        ipc_bridge, client, request_id,
        ResultMessage.create(request_id, content=final_text).to_bytes(),
    )

    # --- Record interaction (blocking DB call) ---
    try:
        await asyncio.to_thread(
            memory_manager.record_interaction,
            session_id=state["session_id"],
            memory_mode=state.get("memory_mode", MemoryMode.ON),
            user_prompt=state.get("user_prompt", ""),
            assistant_response=final_text,
            model_name=state.get("model_name", ""),
        )
    except Exception as rec_err:
        logger.warning("final_response: failed to record interaction: %s", rec_err)

    # --- Broadcast session refresh ---
    if runtime_services is not None and hasattr(runtime_services, "broadcast_session_refresh"):
        try:
            await runtime_services.broadcast_session_refresh(
                session_id=state["session_id"],
                request_id=request_id,
                method=cfg.get("method", "prompt"),
            )
        except Exception as bcast_err:
            logger.warning("final_response: broadcast_session_refresh failed: %s", bcast_err)

    # --- IPC: complete status ---
    await _send_ipc(
        ipc_bridge, client, request_id,
        StatusUpdate.complete(request_id).to_bytes(),
    )

    return {
        "final_response": final_text,
        "should_continue": False,
    }


# =====================================================================
# Routing functions (pure, non-async)
# =====================================================================


def route_mode(state: AgentState) -> str:
    """Route to the appropriate mode setup node based on execution_mode.

    Returns
    -------
    str
        One of ``"plan_setup"``, ``"teacher_setup"``, or
        ``"direct_setup"``.
    """
    mode = state.get("execution_mode")
    if mode == ExecutionMode.PLAN:
        logger.debug("route_mode: routing to plan_setup")
        return "plan_setup"
    if mode == ExecutionMode.TEACHER:
        logger.debug("route_mode: routing to teacher_setup")
        return "teacher_setup"
    logger.debug("route_mode: routing to direct_setup")
    return "direct_setup"


def route_response(state: AgentState) -> str:
    """Route after a model call — either to tool execution or final response.

    Returns ``"tool_node"`` if the last message is an ``AIMessage`` with
    tool calls.  Returns ``"final_response"`` if there is an error or
    the model produced only text.
    """
    # Error path — skip tool execution
    if state.get("error"):
        logger.debug("route_response: routing to final_response (error state)")
        return "final_response"

    messages = state.get("messages")
    if messages:
        last_msg = messages[-1]
        if isinstance(last_msg, AIMessage):
            tool_calls = getattr(last_msg, "tool_calls", None)
            if tool_calls:
                logger.debug(
                    "route_response: routing to tool_node (%d tool call(s))",
                    len(tool_calls),
                )
                return "tool_node"

    logger.debug("route_response: routing to final_response (no tool calls)")
    return "final_response"


def check_continue(state: AgentState) -> str:
    """Decide whether to continue the tool loop or finalize.

    Returns ``"call_model"`` to continue the loop, or
    ``"final_response"`` to exit.
    """
    # Error path
    if state.get("error"):
        logger.debug("check_continue: routing to final_response (error state)")
        return "final_response"

    # Chain depth limit
    chain_depth = state.get("chain_depth", 0)
    max_depth = state.get("max_chain_depth", 20)
    if chain_depth >= max_depth:
        logger.info(
            "check_continue: chain_depth %d >= max %d — routing to final_response",
            chain_depth,
            max_depth,
        )
        return "final_response"

    # Explicit stop
    if not state.get("should_continue", True):
        logger.debug("check_continue: should_continue is False — routing to final_response")
        return "final_response"

    logger.debug("check_continue: continuing tool loop — routing to call_model")
    return "call_model"


# =====================================================================
# Graph builder
# =====================================================================


def build_agent_graph(
    *,
    checkpointer: Any | None = None,
    interrupt_before: list[str] | None = None,
) -> Any:
    """Construct and compile the agent ``StateGraph``.

    Parameters
    ----------
    checkpointer:
        Optional LangGraph checkpointer for state persistence across
        invocations (e.g. the encrypted SQLite checkpointer).
    interrupt_before:
        Optional list of node names where execution should pause and
        yield control back to the caller.  Useful for implementing
        human-in-the-loop confirmation (e.g. ``["tool_node"]`` to
        require approval before destructive tools execute).

    Returns
    -------
    CompiledGraph
        A compiled LangGraph graph ready for ``.ainvoke()`` or
        ``.astream()`` calls.
    """
    logger.info("build_agent_graph: constructing StateGraph")

    graph = StateGraph(AgentState)

    # --- Add nodes ---
    graph.add_node("entry_node", entry_node)
    graph.add_node("direct_setup", direct_setup)
    graph.add_node("plan_setup", plan_setup)
    graph.add_node("teacher_setup", teacher_setup)
    graph.add_node("call_model", call_model)
    graph.add_node("tool_node", tool_node)
    graph.add_node("emit_final_response", final_response)

    # --- Set entry point ---
    graph.set_entry_point("entry_node")

    # --- Conditional edge: entry_node -> route_mode -> mode setup nodes ---
    graph.add_conditional_edges(
        "entry_node",
        route_mode,
        {
            "direct_setup": "direct_setup",
            "plan_setup": "plan_setup",
            "teacher_setup": "teacher_setup",
        },
    )

    # --- Direct edges: mode setups -> call_model ---
    graph.add_edge("direct_setup", "call_model")
    graph.add_edge("plan_setup", "call_model")
    graph.add_edge("teacher_setup", "call_model")

    # --- Conditional edge: call_model -> route_response -> tool_node / final_response ---
    graph.add_conditional_edges(
        "call_model",
        route_response,
        {
            "tool_node": "tool_node",
            "final_response": "emit_final_response",
        },
    )

    # --- Conditional edge: tool_node -> check_continue -> call_model / final_response ---
    graph.add_conditional_edges(
        "tool_node",
        check_continue,
        {
            "call_model": "call_model",
            "final_response": "emit_final_response",
        },
    )

    # --- Direct edge: final response emitter -> END ---
    graph.add_edge("emit_final_response", END)

    # --- Compile ---
    compile_kwargs: dict[str, Any] = {}
    if checkpointer is not None:
        compile_kwargs["checkpointer"] = checkpointer
    if interrupt_before is not None:
        compile_kwargs["interrupt_before"] = interrupt_before

    compiled = graph.compile(**compile_kwargs)

    logger.info("build_agent_graph: graph compiled successfully")
    return compiled
