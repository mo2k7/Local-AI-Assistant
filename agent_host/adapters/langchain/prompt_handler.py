"""LangGraph prompt pipeline wiring: graph build and ``prompt`` IPC handler.

Moved out of ``agent_host/main.py`` so that the composition root only wires
dependencies.  It is enabled by ``AI_AGENT_USE_LANGGRAPH`` (default off).

Every tool call on this path goes through the same safeguards as the live
``PromptOrchestrator`` path: schema validation, ``ToolExecutor`` (rate limit,
circuit breaker, idempotency), the ``tool.confirm`` destructive-op
handshake, and the computer-use launcher.  See
``agent_host/adapters/langchain/graph/tool_pipeline.py``.
"""

from __future__ import annotations

import asyncio
import hashlib
import logging
from collections.abc import Awaitable, Callable
from dataclasses import dataclass
from typing import Any

from agent_host.adapters.langchain.streaming_bridge import (
    IPCStreamingBridge as LGStreamingBridge,
)
from agent_host.contracts.types.domain import ExecutionMode, MemoryMode
from agent_host.contracts.types.ipc_messages import ErrorMessage, StatusUpdate, SystemMessage
from agent_host.contracts.types.result import Failure
from agent_host.contracts.types.tool_context import (
    ImageToolContext,
    NoteToolContext,
    ScreenToolContext,
)
from agent_host.core.reliability import TimeoutBudget, run_with_prompt_timeout
from agent_host.core.services.prompt_service import (
    _VERBOSITY_LEVEL_BY_NAME,
    _model_supports_native_deep_think,
    _normalize_session_id,
    _parse_browse_profile_strict,
    _parse_deep_think_flag_strict,
    _parse_execution_mode_strict,
    _parse_memory_mode_strict,
    _parse_presentation_style_strict,
    _parse_stream_animation_style_strict,
    _parse_verbosity_level_strict,
    _resolve_model_timeout_seconds,
    _resolve_prompt_timeout_seconds,
)
from agent_host.observability import reset_request_context, set_request_context

logger = logging.getLogger(__name__)

PromptHandler = Callable[[Any, Any], Awaitable[None]]


@dataclass(frozen=True)
class LangGraphAgent:
    """Compiled LangGraph agent plus the model/tool bindings it runs with."""

    agent_app: Any
    model_with_tools: Any
    tools_by_name: dict[str, Any]


def build_langgraph_agent(
    *,
    config: Any,
    tool_executor: Any,
    async_plugins: dict[str, Any],
    memory_manager: Any,
) -> LangGraphAgent:
    """Build the LangChain model and tool bindings and compile the agent graph.

    The LangChain tool wrappers exist only to expose tool schemas to the
    model.  The graph never executes them.  Execution goes through
    ``tool_pipeline``, which runs validation, ToolExecutor and confirmation.
    """
    from agent_host.adapters.langchain.checkpointer import EncryptedCheckpointSaver
    from agent_host.adapters.langchain.graph import build_agent_graph
    from agent_host.adapters.langchain.llm import LangChainLLMAdapter
    from agent_host.adapters.langchain.tool_factory import build_langchain_tools

    logger.info("LangGraph mode ENABLED: building agent graph")
    langchain_llm = LangChainLLMAdapter(
        api_key=config.gemini_api_key,
        model_name=config.model_name,
        max_retries=config.max_retries,
        use_vertexai=config.use_vertexai,
        vertex_project=config.vertex_project,
        vertex_location=config.vertex_location,
    )
    langchain_tools = build_langchain_tools(
        sync_plugins=[tool_executor.get(name) for name in tool_executor.list_plugins()],
        note_plugins={
            name: plugin for name, plugin in async_plugins.items()
            if name in ("manage_notes", "generate_image")
        },
        screen_plugin=async_plugins.get("read_screen"),
    )
    model_with_tools = langchain_llm.bind_tools(langchain_tools)

    checkpointer = None
    if config.langgraph_checkpoint_enabled:
        checkpointer = EncryptedCheckpointSaver(
            db_path=str(memory_manager.store.db_path),
            master_box=memory_manager.store._master_box,
            session_box_factory=memory_manager.store._session_box,
        )
    # Destructive-op confirmation happens inside tool_node (inline future on
    # the existing ``tool.confirm`` handshake), so no ``interrupt_before``.
    agent_app = build_agent_graph(checkpointer=checkpointer)
    logger.info("LangGraph agent graph compiled successfully")
    return LangGraphAgent(
        agent_app=agent_app,
        model_with_tools=model_with_tools,
        tools_by_name={tool.name: tool for tool in langchain_tools},
    )


def create_langgraph_prompt_handler(
    *,
    agent: LangGraphAgent,
    config: Any,
    runtime: Any,
    ipc_bridge: Any,
    memory_manager: Any,
    gemini_client: Any,
    audit_logger: Any,
    event_bus: Any,
    validator: Any,
    tool_executor: Any,
    async_plugins: dict[str, Any],
    pending_tool_confirmations: dict[str, Any],
    pending_screen_captures: dict[str, Any],
    computer_use_launcher: Callable[..., Awaitable[dict[str, Any]]] | None,
    active_prompt_tasks: dict[str, asyncio.Task[None]],
    create_mode_handler: Callable[[ExecutionMode, dict], Any],
    normalize_path_fn: Callable[..., Any],
    plan_mode_nlp_state: dict[str, Any],
    get_plan_mode_nlp_preload_task: Callable[[], asyncio.Task[None] | None],
    base_system_instruction: str,
    destructive_tool_names: set[str],
    plan_mode_allowed_tools: set[str],
    max_tool_chain_depth: int,
    db_timeout_seconds: float,
    model_timeout_seconds: float,
    tool_timeout_seconds: float,
    prompt_timeout_seconds: float,
    prompt_timeout_max_seconds: float,
    confirmation_timeout_seconds: float,
    image_timeout_seconds: float,
    image_output_root: Any,
    image_model_override: Any,
    deep_think_model_timeout_multiplier: float,
    teacher_model_timeout_multiplier: float,
    continuation_model_timeout_multiplier: float,
    model_timeout_max_seconds: float,
    read_screen_ocr_max_chars: int,
    read_screen_ocr_max_lines: int,
) -> PromptHandler:
    """Return the ``prompt`` IPC handler that runs the LangGraph agent."""

    async def handle_prompt_langgraph(request: Any, client: Any) -> None:
        """Handle prompt requests using the LangGraph agent graph."""
        request_id = request.id
        params = request.params
        correlation_id = runtime.extract_correlation_id(request)
        context_tokens = set_request_context(
            correlation_id=correlation_id,
            request_id=request_id,
            method=request.method,
        )

        async def _send_invalid(message: str) -> None:
            await client.send(ErrorMessage.invalid_request(request_id, message).to_bytes())

        try:
            prompt_raw = params.get("prompt")
            model_raw = params.get("model")
            raw_session_id = params.get("session_id")
            session_id_provided = "session_id" in params
            memory_mode_provided = "memory_mode" in params
            execution_mode_provided = "execution_mode" in params
            verbosity_provided = "verbosity" in params
            presentation_style_provided = "presentation_style" in params
            stream_animation_style_provided = "stream_animation" in params
            deep_think_provided = "deep_think" in params
            browse_profile_provided = "browse_profile" in params
            input_paths_raw = params.get("input_paths")

            if not isinstance(prompt_raw, str) or not prompt_raw.strip():
                await _send_invalid("Missing 'prompt' parameter (must be a non-empty string)")
                return
            prompt = prompt_raw
            resolved_user_prompt = prompt_raw.strip()

            if "model" in params:
                if not isinstance(model_raw, str) or not model_raw.strip():
                    await _send_invalid("Invalid model: expected non-empty string")
                    return
                model = model_raw.strip()
            else:
                model = config.model_name

            existing_session = None
            if session_id_provided:
                if not isinstance(raw_session_id, str) or not raw_session_id.strip():
                    await _send_invalid("Invalid session_id")
                    return
                session_id = _normalize_session_id(raw_session_id, fallback="")
                if not session_id:
                    await _send_invalid("Invalid session_id")
                    return
                existing_session = await runtime.run_blocking_with_timeout(
                    label="db.get_session",
                    timeout_seconds=db_timeout_seconds,
                    func=memory_manager.get_session,
                    args=(session_id,),
                    request_id=request_id,
                    method=request.method,
                )
                if existing_session is None:
                    await _send_invalid(f"Unknown session_id: {session_id}")
                    return
            else:
                logger.warning(
                    "Prompt request missing session_id from client %s (request_id=%s)",
                    client.address,
                    request_id,
                )
                await _send_invalid(
                    "Missing required 'session_id' parameter. "
                    "Create a session via 'session.create' first."
                )
                return

            if memory_mode_provided:
                memory_mode = _parse_memory_mode_strict(params.get("memory_mode"))
                if memory_mode is None:
                    await _send_invalid(f"Invalid memory_mode: {params.get('memory_mode')}")
                    return
            elif existing_session is not None:
                memory_mode = existing_session.memory_mode
            else:
                memory_mode = MemoryMode.ON

            if verbosity_provided:
                verbosity_level = _parse_verbosity_level_strict(params.get("verbosity"))
                if verbosity_level is None:
                    await _send_invalid(
                        f"Invalid verbosity: {params.get('verbosity')} "
                        "(expected: low, medium, high, extra_high)"
                    )
                    return
            else:
                verbosity_level = _VERBOSITY_LEVEL_BY_NAME["medium"]

            if execution_mode_provided:
                execution_mode = _parse_execution_mode_strict(params.get("execution_mode"))
                if execution_mode is None:
                    await _send_invalid(
                        f"Invalid execution_mode: {params.get('execution_mode')} "
                        "(expected: direct, plan, teacher)"
                    )
                    return
            else:
                execution_mode = ExecutionMode.DIRECT

            plan_mode_nlp_ready = plan_mode_nlp_state.get("ready", False)
            plan_mode_nlp_error = plan_mode_nlp_state.get("error")
            if execution_mode == ExecutionMode.PLAN and not plan_mode_nlp_ready:
                preload_task = get_plan_mode_nlp_preload_task()
                if preload_task is not None and not preload_task.done():
                    try:
                        await asyncio.wait_for(
                            asyncio.shield(preload_task),
                            timeout=8.0,
                        )
                    except asyncio.TimeoutError:
                        await _send_invalid(
                            "Plan mode is unavailable: NLP classifier is still initializing."
                        )
                        return
                plan_mode_nlp_ready = plan_mode_nlp_state.get("ready", False)
                plan_mode_nlp_error = plan_mode_nlp_state.get("error")
                if not plan_mode_nlp_ready:
                    reason = plan_mode_nlp_error or "plan clarification classifier failed to initialize"
                    await _send_invalid(
                        "Plan mode is unavailable because NLP classifier startup failed: "
                        f"{reason}"
                    )
                    return

            if presentation_style_provided:
                presentation_style = _parse_presentation_style_strict(
                    params.get("presentation_style")
                )
                if presentation_style is None:
                    await _send_invalid(
                        f"Invalid presentation_style: {params.get('presentation_style')} "
                        "(expected: readable_pro, glass_editorial, dense_technical)"
                    )
                    return
            else:
                presentation_style = "readable_pro"

            if stream_animation_style_provided:
                stream_animation_style = _parse_stream_animation_style_strict(
                    params.get("stream_animation")
                )
                if stream_animation_style is None:
                    await _send_invalid(
                        f"Invalid stream_animation: {params.get('stream_animation')} "
                        "(expected: wave_reveal, typewriter_luxe, minimal_motion)"
                    )
                    return
            else:
                stream_animation_style = "wave_reveal"

            if deep_think_provided:
                deep_think = _parse_deep_think_flag_strict(params.get("deep_think"))
                if deep_think is None:
                    await _send_invalid("Invalid deep_think: expected boolean true or false")
                    return
            else:
                deep_think = False

            if browse_profile_provided:
                browse_profile = _parse_browse_profile_strict(params.get("browse_profile"))
                if browse_profile is None:
                    await _send_invalid(
                        f"Invalid browse_profile: {params.get('browse_profile')} "
                        "(expected: strict, standard, flexible)"
                    )
                    return
            else:
                browse_profile = "standard"

            if deep_think and not _model_supports_native_deep_think(model):
                await _send_invalid(
                    "Deep-think mode requires a reasoning-enabled model with native "
                    f"thinking controls (got '{model}'). Use Gemini 3 or Gemini 2.5."
                )
                return

            input_paths: list[str] = []
            if input_paths_raw is not None:
                if not isinstance(input_paths_raw, list):
                    await _send_invalid("Invalid input_paths: expected array of path strings")
                    return
                if len(input_paths_raw) > 100:
                    await _send_invalid("Too many input_paths: maximum is 100")
                    return
                seen_paths: set[str] = set()
                for idx, raw_path in enumerate(input_paths_raw):
                    if not isinstance(raw_path, str) or not raw_path.strip():
                        await _send_invalid(
                            f"Invalid input_paths[{idx}] (must be non-empty string)"
                        )
                        return
                    path_result = normalize_path_fn(
                        raw_path,
                        allowed_roots=list(config.allowed_roots),
                        must_exist=True,
                    )
                    if isinstance(path_result, Failure):
                        await _send_invalid(
                            f"Invalid input_paths[{idx}]: {path_result.error.message}"
                        )
                        return
                    normalized_str = str(path_result.unwrap())
                    if normalized_str in seen_paths:
                        continue
                    seen_paths.add(normalized_str)
                    input_paths.append(normalized_str)

            effective_model_timeout = _resolve_model_timeout_seconds(
                base_timeout_seconds=model_timeout_seconds,
                deep_think=deep_think,
                execution_mode=execution_mode,
                is_continuation=True,
                deep_think_multiplier=deep_think_model_timeout_multiplier,
                teacher_multiplier=teacher_model_timeout_multiplier,
                continuation_multiplier=continuation_model_timeout_multiplier,
                max_timeout_seconds=model_timeout_max_seconds,
            )
            effective_prompt_timeout_seconds = _resolve_prompt_timeout_seconds(
                base_timeout_seconds=prompt_timeout_seconds,
                model_timeout_seconds=effective_model_timeout,
                tool_timeout_seconds=tool_timeout_seconds,
                deep_think=deep_think,
                execution_mode=execution_mode,
                max_timeout_seconds=prompt_timeout_max_seconds,
            )
            timeout_budget = TimeoutBudget(
                request_id=request_id,
                prompt_timeout_seconds=effective_prompt_timeout_seconds,
                model_timeout_seconds=effective_model_timeout,
                tool_timeout_seconds=tool_timeout_seconds,
                db_timeout_seconds=db_timeout_seconds,
                confirmation_timeout_seconds=confirmation_timeout_seconds,
                image_timeout_seconds=image_timeout_seconds,
            )

            if request_id in active_prompt_tasks and not active_prompt_tasks[request_id].done():
                await _send_invalid("A request with this id is already in progress")
                return

            async def _screen_send_status(rid: str) -> None:
                await ipc_bridge.send_request_message(
                    client=client,
                    request_id=rid,
                    payload=StatusUpdate.capturing_screen(rid).to_bytes(),
                    require_in_flight=True,
                )

            async def _screen_send_capture_request(rid: str) -> None:
                await ipc_bridge.send_request_message(
                    client=client,
                    request_id=rid,
                    payload=SystemMessage.lifecycle_event(
                        rid,
                        domain="device",
                        action="screen_capture_requested",
                        payload={"request_id": rid},
                    ).to_bytes(),
                    require_in_flight=True,
                )

            async def _teacher_send_status(detail: str) -> None:
                await ipc_bridge.send_request_message(
                    client=client,
                    request_id=request_id,
                    payload=StatusUpdate.thinking(request_id, str(detail)).to_bytes(),
                    require_in_flight=True,
                )

            note_tool_ctx = NoteToolContext(
                session_id=session_id,
                memory_manager=memory_manager,
                db_timeout_seconds=db_timeout_seconds,
                request_id=request_id,
                method=request.method,
                execution_mode=execution_mode,
                resolved_user_prompt=resolved_user_prompt,
                run_blocking=runtime.run_blocking_with_timeout,
                resolve_note_id=runtime.resolve_note_id,
            )
            image_tool_ctx = ImageToolContext(
                session_id=session_id,
                memory_manager=memory_manager,
                db_timeout_seconds=db_timeout_seconds,
                request_id=request_id,
                method=request.method,
                execution_mode=execution_mode,
                resolved_user_prompt=resolved_user_prompt,
                run_blocking=runtime.run_blocking_with_timeout,
                resolve_note_id=runtime.resolve_note_id,
                gemini_client=gemini_client,
                image_output_root=image_output_root,
                image_timeout_seconds=image_timeout_seconds,
                image_model_override=image_model_override,
                config_allowed_roots=list(config.allowed_roots),
            )
            screen_tool_ctx = ScreenToolContext(
                request_id=request_id,
                client_address=client.address,
                pending_screen_captures=pending_screen_captures,
                send_status=_screen_send_status,
                send_capture_request=_screen_send_capture_request,
                client_capabilities=runtime.client_capabilities_for,
                resolved_user_prompt=resolved_user_prompt,
                read_screen_ocr_max_chars=read_screen_ocr_max_chars,
                read_screen_ocr_max_lines=read_screen_ocr_max_lines,
            )
            mode_handler = create_mode_handler(
                execution_mode,
                {
                    "is_followup": False,
                    "requires_unified_planning": False,
                    "discovery_budget": 0,
                    "allowed_tools": set(plan_mode_allowed_tools),
                    "memory_manager": memory_manager,
                    "send_status": _teacher_send_status,
                    "session_id": session_id,
                },
            )

            initial_state: dict[str, Any] = {
                "messages": [],
                "request_id": request_id,
                "session_id": session_id,
                "correlation_id": correlation_id,
                "client_address": getattr(client, "address", "unknown"),
                "user_prompt": resolved_user_prompt,
                "model_name": model,
                "execution_mode": execution_mode,
                "memory_mode": memory_mode,
                "verbosity_level": verbosity_level,
                "presentation_style": presentation_style,
                "stream_animation_style": stream_animation_style,
                "browse_profile": browse_profile,
                "deep_think": deep_think,
                "input_paths": input_paths,
                "system_instruction": "",
                "augmented_prompt": "",
                "context_bundle": {},
                "resolved_user_prompt": resolved_user_prompt,
                "chain_depth": 0,
                "max_chain_depth": max_tool_chain_depth,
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

            run_config: dict[str, Any] = {
                "configurable": {
                    "thread_id": session_id,
                    "ipc_bridge": ipc_bridge,
                    "memory_manager": memory_manager,
                    "audit_logger": audit_logger,
                    "event_bus": event_bus,
                    "runtime_services": runtime,
                    "gemini_client": gemini_client,
                    "client": client,
                    "request_id": request_id,
                    "method": request.method,
                    "model_with_tools": agent.model_with_tools,
                    "tools_by_name": agent.tools_by_name,
                    "base_system_instruction": base_system_instruction,
                    "mode_handler": mode_handler,
                    "note_tool_ctx": note_tool_ctx,
                    "image_tool_ctx": image_tool_ctx,
                    "screen_tool_ctx": screen_tool_ctx,
                    # Tool safeguards: the same pipeline as the live path
                    # (see adapters/langchain/graph/tool_pipeline.py).
                    "validator": validator,
                    "tool_executor": tool_executor,
                    "run_blocking": runtime.run_blocking_with_timeout,
                    "async_plugins": async_plugins,
                    "pending_tool_confirmations": pending_tool_confirmations,
                    "computer_use_launcher": computer_use_launcher,
                    "destructive_tool_names": frozenset(destructive_tool_names),
                    "plan_mode_allowed_tools": frozenset(plan_mode_allowed_tools),
                    "model_timeout_seconds": effective_model_timeout,
                    "tool_timeout_seconds": tool_timeout_seconds,
                    "confirmation_timeout_seconds": confirmation_timeout_seconds,
                    "image_timeout_seconds": image_timeout_seconds,
                    "db_timeout_seconds": db_timeout_seconds,
                    "prompt_timeout_seconds": timeout_budget.prompt_timeout_seconds,
                    "timeout_budget": timeout_budget,
                    "deep_think_model_timeout_multiplier": deep_think_model_timeout_multiplier,
                    "teacher_model_timeout_multiplier": teacher_model_timeout_multiplier,
                    "continuation_model_timeout_multiplier": continuation_model_timeout_multiplier,
                    "model_timeout_max_seconds": model_timeout_max_seconds,
                }
            }

            bridge = LGStreamingBridge(
                ipc_bridge=ipc_bridge,
                client=client,
                request_id=request_id,
                stream_animation_style=stream_animation_style,
            )
            task_start_gate = asyncio.Event()

            async def _run_langgraph_with_timeout() -> None:
                await task_start_gate.wait()
                try:
                    async def _consume_graph() -> None:
                        event_stream = agent.agent_app.astream_events(
                            initial_state,
                            config=run_config,
                            version="v2",
                        )
                        final_text = await bridge.consume_events(event_stream)
                        logger.info(
                            "LangGraph prompt completed: request_id=%s chars=%d",
                            request_id,
                            len(final_text),
                        )

                    # Ruling 112: a computer-use session inside this prompt is exempt.
                    await run_with_prompt_timeout(
                        _consume_graph(), timeout_budget.prompt_timeout_seconds
                    )
                except asyncio.TimeoutError:
                    timeout_data = {
                        "code": "prompt_timeout",
                        "request_id": request_id,
                        "phase": "prompt",
                        "operation": "prompt",
                        "timeout_seconds": round(float(timeout_budget.prompt_timeout_seconds), 3),
                        "elapsed_seconds": round(float(timeout_budget.prompt_timeout_seconds), 3),
                        "user_message": (
                            "The request exceeded the overall prompt timeout budget. "
                            "Your backend connection is still active, so you can retry."
                        ),
                    }
                    await ipc_bridge.send_request_error(
                        client=client,
                        request_id=request_id,
                        code=ErrorMessage.REQUEST_TIMEOUT,
                        message=str(timeout_data["user_message"]),
                        data=timeout_data,
                    )
                except asyncio.CancelledError:
                    logger.info("LangGraph prompt cancelled: request_id=%s", request_id)
                    raise
                except Exception:
                    logger.error(
                        "LangGraph prompt failed: request_id=%s",
                        request_id,
                        exc_info=True,
                    )
                    await ipc_bridge.send_request_error(
                        client=client,
                        request_id=request_id,
                        code=ErrorMessage.INTERNAL_ERROR,
                        message="LangGraph agent execution failed",
                    )

            task = asyncio.create_task(_run_langgraph_with_timeout())
            runtime.track_prompt_task(
                request_id,
                client,
                task,
                session_id=session_id,
                method=request.method,
                prompt_hash=hashlib.sha256(prompt.encode("utf-8")).hexdigest(),
                correlation_id=correlation_id,
            )
            task_start_gate.set()
        finally:
            reset_request_context(context_tokens)

    return handle_prompt_langgraph
