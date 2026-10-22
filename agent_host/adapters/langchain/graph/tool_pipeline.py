"""Guarded tool dispatch for the LangGraph agent graph.

Every tool call made on the LangGraph path goes through the same
safeguards as the live ``PromptOrchestrator`` loop.  The LLM is an
untrusted principal, so nothing it asks for reaches a plugin directly:

1. **Bound-tool check**: only tools bound to the model (``tools_by_name``)
   are dispatchable.
2. **Plan-mode allow-list**: in Plan mode only ``plan_mode_allowed_tools``
   may run.  This keeps ``apply_ops`` behind the plan approval flow.
3. **Schema validation**: ``SchemaValidator.validate_tool_call`` runs
   before anything executes.  A failure goes back to the model as an error
   result.
4. **Destructive-op confirmation**: this uses the existing
   ``tool.confirm`` handshake, unchanged.  The future is registered as
   ``pending_tool_confirmations[request_id] = (client.address, future)``,
   ``StatusUpdate.awaiting_approval`` is sent, and the
   ``confirmation_timeout_seconds`` budget applies.  A denial or a timeout
   means the tool does NOT run.
5. **Dispatch**:

   - ``computer_use`` goes to the injected ``computer_use_launcher`` (the
     same launcher the orchestrator uses).  It never goes to the plugin,
     and it never reports success that did not happen.
   - Async context plugins (``manage_notes``, ``generate_image``,
     ``read_screen``) are dispatched with their per-request context object.
   - Everything else goes through ``ToolExecutor.execute``.  That covers
     plugin ``validate``, rate limiting, the circuit breaker and
     idempotency.  The call runs off the event loop with the same
     ``tool_timeout_seconds`` the live path uses.

Each safeguard fails closed.  If the validator, the executor or the
confirmation registry is missing from the graph config, the tool is
refused rather than run unguarded.

Device proxying for iOS clients (live path only) is not supported here.
On this path tools always run locally through ``ToolExecutor``.
"""

from __future__ import annotations

import asyncio
import contextlib
import json
import logging
from dataclasses import dataclass
from typing import Any

from agent_host.adapters.langchain.async_tools import _serialise_result
from agent_host.adapters.langchain.graph.confirmation import confirmation_reasons
from agent_host.contracts.types.domain import ExecutionMode
from agent_host.contracts.types.errors import ToolExecutionError
from agent_host.contracts.types.ipc_messages import (
    StatusUpdate,
    ToolCallNotification,
    ToolCallStatus,
)
from agent_host.contracts.types.result import Failure
from agent_host.core.reliability import exempt_from_prompt_timeout

logger = logging.getLogger(__name__)

COMPUTER_USE_TOOL = "computer_use"

ASYNC_CONTEXT_KEYS: dict[str, str] = {
    "manage_notes": "note_tool_ctx",
    "generate_image": "image_tool_ctx",
    "read_screen": "screen_tool_ctx",
}
"""Async plugins dispatched with a per-request context object, mapped to the
``config["configurable"]`` key that holds that context."""


@dataclass(frozen=True)
class ToolOutcome:
    """Result of one guarded tool call."""

    ok: bool
    content: str  # Text handed back to the model as the ToolMessage content
    error: str = ""  # Short summary for the failed-tool notification
    executed: bool = False  # True only when the tool (or launcher) actually ran


def _error_outcome(message: str, *, executed: bool = False, **extra: Any) -> ToolOutcome:
    payload: dict[str, Any] = {"ok": False, "error": message}
    payload.update(extra)
    return ToolOutcome(
        ok=False,
        content=json.dumps(payload, default=str),
        error=message,
        executed=executed,
    )


async def send_ipc(ipc_bridge: Any, client: Any, request_id: str, payload_bytes: bytes) -> None:
    """Send an IPC message only if the request is in flight and the client is connected."""
    if not ipc_bridge.is_request_in_flight(request_id):
        logger.debug("Skipping IPC send: request %s no longer in flight", request_id)
        return
    if not ipc_bridge.client_is_connected(client):
        logger.debug("Skipping IPC send: client disconnected for request %s", request_id)
        return
    await ipc_bridge.send_request_message(
        client=client,
        request_id=request_id,
        payload=payload_bytes,
        require_in_flight=True,
    )


# =====================================================================
# Confirmation gate
# =====================================================================


async def await_tool_confirmation(
    *,
    ipc_bridge: Any,
    client: Any,
    request_id: str,
    tool_name: str,
    tool_args: dict[str, Any],
    pending_tool_confirmations: dict[str, tuple[str, asyncio.Future[bool]]],
    timeout_seconds: float,
) -> str:
    """Ask the user to approve a destructive tool call.

    Reuses the live path's ``tool.confirm`` handshake unchanged.  The answer
    arrives through ``InfrastructureHandlers.handle_tool_confirm``, which
    resolves the future registered under ``request_id``.

    Returns ``"approved"``, ``"denied"`` or ``"timeout"``.
    """
    future: asyncio.Future[bool] = asyncio.get_running_loop().create_future()
    pending_tool_confirmations[request_id] = (client.address, future)
    try:
        await send_ipc(
            ipc_bridge, client, request_id,
            StatusUpdate.awaiting_approval(
                request_id, f"Awaiting approval for {tool_name}",
            ).to_bytes(),
        )
        await send_ipc(
            ipc_bridge, client, request_id,
            ToolCallNotification.create(
                request_id,
                tool_name,
                tool_args,
                status=ToolCallStatus.PENDING,
                result="Awaiting confirmation for destructive operation",
            ).to_bytes(),
        )
        try:
            # Ruling 112: waiting for the owner to approve a computer-use task is not
            # prompt time.
            with (
                exempt_from_prompt_timeout()
                if tool_name == COMPUTER_USE_TOOL
                else contextlib.nullcontext()
            ):
                approved = await asyncio.wait_for(future, timeout=timeout_seconds)
        except asyncio.TimeoutError:
            return "timeout"
        return "approved" if approved is True else "denied"
    finally:
        # Only remove our own registration (never a newer one).
        current = pending_tool_confirmations.get(request_id)
        if current is not None and current[1] is future:
            pending_tool_confirmations.pop(request_id, None)


# =====================================================================
# Dispatchers
# =====================================================================


async def _run_computer_use(
    args: dict[str, Any], cfg: dict[str, Any], client: Any, request_id: str,
) -> ToolOutcome:
    """Run computer_use through the injected launcher. It never reaches the plugin."""
    task = str(args.get("task", "") or "").strip()
    if not task:
        return _error_outcome("computer_use requires a non-empty 'task'")
    launcher = cfg.get("computer_use_launcher")
    if launcher is None:
        return _error_outcome(
            "The computer-use session engine is not available on this path; "
            "the computer was NOT operated."
        )
    try:
        outcome = await launcher(
            task=task, client=client, envelope_request_id=request_id,
            **({"scope": args["scope"]} if args.get("scope") is not None else {}),
            **({"save_progress": True} if args.get("save_progress") is True else {}),
            **({"resume_id": args["resume_id"]} if args.get("resume_id") is not None else {}),
        )
    except asyncio.CancelledError:
        raise
    except Exception as exc:
        logger.error("computer_use session failed (request %s): %s", request_id, exc)
        return _error_outcome(f"computer-use session failed: {exc}", executed=True)
    if not isinstance(outcome, dict):
        return _error_outcome(
            "computer-use session returned no outcome; treat the task as NOT completed.",
            executed=True,
        )
    ok = outcome.get("ok") is True
    output = str(outcome.get("output", ""))
    try:
        steps = int(outcome.get("steps", 0) or 0)
    except (TypeError, ValueError):
        steps = 0
    payload = {"ok": ok, "output": output, "actions_executed": steps}
    return ToolOutcome(
        ok=ok,
        content=json.dumps(payload, default=str),
        error="" if ok else (output or "computer-use session did not succeed"),
        executed=True,
    )


async def _run_async_plugin(
    name: str, args: dict[str, Any], cfg: dict[str, Any],
) -> ToolOutcome:
    """Dispatch an async context plugin with its per-request context."""
    plugin = (cfg.get("async_plugins") or {}).get(name)
    ctx = cfg.get(ASYNC_CONTEXT_KEYS[name])
    if plugin is None or ctx is None:
        return _error_outcome(f"Tool '{name}' is not available in this session")
    try:
        raw = await plugin.execute(dict(args), ctx=ctx)
    except asyncio.CancelledError:
        raise
    except Exception as exc:
        logger.exception("Async plugin %r raised", name)
        return _error_outcome(f"Tool execution failed: {exc}", executed=True)
    if isinstance(raw, tuple):  # read_screen returns (Result, image_bytes | None)
        raw = raw[0] if raw else None
    content = _serialise_result(raw)
    if isinstance(raw, Failure):
        message = str(getattr(raw.error, "message", raw.error))
        return ToolOutcome(ok=False, content=content, error=message, executed=True)
    return ToolOutcome(ok=True, content=content, executed=True)


async def _run_sync_tool(
    name: str,
    args: dict[str, Any],
    cfg: dict[str, Any],
    request_id: str,
    tool_call_id: str,
) -> ToolOutcome:
    """Execute through ToolExecutor, off the event loop, with the live path's timeout."""
    tool_executor = cfg.get("tool_executor")
    if tool_executor is None:
        return _error_outcome("Tool execution is unavailable (no tool executor configured)")

    exec_args = dict(args)
    exec_args["_request_id"] = request_id
    exec_args["_tool_call_id"] = tool_call_id
    timeout_seconds = float(cfg.get("tool_timeout_seconds") or 120.0)
    run_blocking = cfg.get("run_blocking")
    try:
        if run_blocking is not None:
            execution = await run_blocking(
                label="tool.execute",
                timeout_seconds=timeout_seconds,
                func=tool_executor.execute,
                args=(name, exec_args),
                request_id=request_id,
                method=str(cfg.get("method", "prompt")),
            )
        else:
            execution = await asyncio.wait_for(
                asyncio.to_thread(tool_executor.execute, name, exec_args),
                timeout=timeout_seconds,
            )
    except asyncio.CancelledError:
        raise
    except ToolExecutionError as exc:
        return _error_outcome(
            str(exc),
            error_type=getattr(exc, "error_type", "internal"),
            retryable=bool(getattr(exc, "retryable", False)),
        )
    except TimeoutError as exc:
        return _error_outcome(f"Tool execution timed out: {exc}")
    except Exception as exc:
        logger.exception("tool executor raised for %r (request %s)", name, request_id)
        return _error_outcome(f"Tool execution failed: {exc}")

    if not isinstance(execution, dict):
        return _error_outcome(f"Tool '{name}' returned an invalid result", executed=True)
    ok = execution.get("ok") is True
    output = execution.get("output", {})
    payload: dict[str, Any] = {"ok": ok, "output": output}
    if execution.get("idempotent_replay"):
        payload["idempotent_replay"] = True
    error = ""
    if not ok:
        error = str(output.get("error", "") if isinstance(output, dict) else "") or "failed"
    return ToolOutcome(
        ok=ok,
        content=json.dumps(payload, default=str),
        error=error,
        executed=True,
    )


# =====================================================================
# Entry point
# =====================================================================


async def execute_guarded_tool_call(
    *,
    name: str,
    args: dict[str, Any],
    call_id: str,
    call_index: int,
    state: Any,
    cfg: dict[str, Any],
) -> ToolOutcome:
    """Run one model-requested tool call through every safeguard (see module docstring)."""
    # The validated and approved request must not change across an approval await.
    import copy
    args = copy.deepcopy(args)
    ipc_bridge = cfg["ipc_bridge"]
    client = cfg["client"]
    request_id = state["request_id"]

    # 1. Only tools bound to the model are dispatchable.
    tools_by_name = cfg.get("tools_by_name") or {}
    if name not in tools_by_name:
        return _error_outcome(f"Unknown tool: {name}")

    # 2. Plan mode: restrict to the discovery and planning subset.
    if state.get("execution_mode") == ExecutionMode.PLAN:
        allowed = cfg.get("plan_mode_allowed_tools") or frozenset()
        if name not in allowed:
            return _error_outcome(
                f"Tool '{name}' is not allowed in Plan mode; it was NOT executed."
            )

    # 3. Schema validation, before anything runs.
    validator = cfg.get("validator")
    if validator is None:
        return _error_outcome("Tool call rejected: no schema validator configured")
    try:
        validator.validate_tool_call(name, args)
    except Exception as exc:
        logger.warning(
            "Schema validation rejected %s (request %s): %s", name, request_id, exc,
        )
        return _error_outcome(f"Tool call validation failed: {exc}")

    # 4. Destructive-op confirmation (same tool.confirm handshake as the live path).
    configured = frozenset(cfg.get("destructive_tool_names") or ())
    if confirmation_reasons(name, args, extra_destructive_tools=configured):
        pending = cfg.get("pending_tool_confirmations")
        timeout_seconds = cfg.get("confirmation_timeout_seconds")
        if pending is None or not timeout_seconds:
            return _error_outcome(
                f"Tool '{name}' requires user confirmation, which is unavailable; "
                "it was NOT executed."
            )
        decision = await await_tool_confirmation(
            ipc_bridge=ipc_bridge,
            client=client,
            request_id=request_id,
            tool_name=name,
            tool_args=args,
            pending_tool_confirmations=pending,
            timeout_seconds=float(timeout_seconds),
        )
        if decision == "timeout":
            return _error_outcome(
                "Tool execution confirmation timed out; the tool was NOT executed.",
                confirmation="timeout",
            )
        if decision != "approved":
            return _error_outcome(
                "Tool execution denied by user; the tool was NOT executed.",
                confirmation="denied",
            )

    # 5. Dispatch.
    if name == "apply_ops":
        await send_ipc(
            ipc_bridge, client, request_id,
            StatusUpdate.executing_plan(
                request_id, f"Executing plan: {args.get('plan_id', '')}",
            ).to_bytes(),
        )
    await send_ipc(
        ipc_bridge, client, request_id,
        ToolCallNotification.executing(request_id, name, args).to_bytes(),
    )

    if name == COMPUTER_USE_TOOL:
        return await _run_computer_use(args, cfg, client, request_id)
    if name in ASYNC_CONTEXT_KEYS:
        return await _run_async_plugin(name, args, cfg)
    chain_depth = int(state.get("chain_depth", 0) or 0)
    tool_call_id = f"{request_id}:{chain_depth}:{call_id or f'idx{call_index}'}:{name}"
    return await _run_sync_tool(name, args, cfg, request_id, tool_call_id)
