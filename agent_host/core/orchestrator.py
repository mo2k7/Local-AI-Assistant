"""Prompt processing orchestrator.

Contains the main prompt processing pipeline, extracted from
``main.py``'s ``run_server()`` closure.  The :class:`PromptOrchestrator`
receives **all** dependencies via its constructor so there are zero
closure captures from the outer scope.
"""
from __future__ import annotations

import asyncio
import contextlib
import hashlib
import json
import logging
import time
from typing import Any, Callable, Optional
from collections.abc import Sequence

from agent_host.contracts.types.runs import run_id_of

from google.genai import types

from agent_host.contracts.ports.access import held_edits
from agent_host.contracts.types.domain import ExecutionMode
from agent_host.contracts.types.computer_scope import ComputerTaskRequest
from agent_host.contracts.ports.llm_provider import AbortableCancellation
from agent_host.contracts.ports.skills import SkillPromptSource
from agent_host.contracts.types.skills import current_skill_context
from agent_host.contracts.types.task_context import current_task
from agent_host.contracts.types.approval import (
    ApprovalRequester, PermissionClass, grant_key, approval_wait_budget,
)
from agent_host.core.reliability import exempt_from_prompt_timeout
from agent_host.core.parallel_tools import (
    all_tool_calls as _all_tool_calls,
    is_parallel_batch,
    json_safe as _json_safe,
    parallel_invocation,
    unanswered_payloads,
)
from agent_host.core.tool_scheduler import ToolScheduler
from agent_host.core.context.assembler import (
    ContextTooLarge, context_too_large_message, with_system_items,
)
from agent_host.core.runs.control import INTERRUPTED_TEXT, RunStepHooks, StepInterrupted
from agent_host.contracts.types.tool_context import (
    NoteToolContext,
    ScreenToolContext,
    ShellToolContext,
)
from agent_host.core.services.prompt_service import (
    _format_exception_message,
    _format_tool_execution_output,
)
from agent_host.core.services.response_delivery import AnswerDeliveryBuffer, needs_live_web_audit
from agent_host.contracts.types.errors import (
    GeminiQuotaExhaustedError,
    GeminiSpendCapError,
    provider_stop_error_data,
    GeminiAPIError,
    GeminiRateLimitError,
    MalformedResponseError,
    SchemaNotFoundError,
    SpendLimitReachedError,
    ToolExecutionError,
    ValidationFailedError,
)
from agent_host.core.mission.spend import spend_limit_error_data
from agent_host.contracts.types.ipc_messages import (
    ErrorMessage,
    ResultMessage,
    StatusUpdate,
    StreamChunk,
    SystemMessage,
    ThoughtSummary,
    ToolCallNotification,
    ToolCallStatus,
    bind_tool_call_id,
    new_tool_call_id,
)
from agent_host.contracts.types.domain import MemoryMode, NOTE_TOOL_NAMES
from agent_host.observability import (
    reset_request_context,
    set_request_context,
)
from agent_host.response_sanitizer import (
    looks_like_json_payload,
    sanitize_user_visible_response,
)
from agent_host.system_prompt import inject_model_identity
from agent_host.tool_parser import ToolCallParser
from agent_host.core.services.prompt_service import (
    _resolve_model_timeout_seconds,
)

logger = logging.getLogger(__name__)

# A turn that ends without an answer keeps the owner's message (owner decision, 2026-10-27:
# never lose what he typed). Its reply is one of these fixed host notes, never model or
# exception text; a Stop keeps the partial answer he saw instead, if any reached him.
_FAILED_NOTES = {
    "timeout": "Couldn't answer: the request timed out.",
    "spend_limit": "Couldn't answer: today's spend limit was reached.",
    "rate_limit": "Couldn't answer: the model is rate-limited right now.",
    "api": "Couldn't answer: the model service returned an error.",
    "malformed": "Couldn't answer: the model's reply couldn't be read.",
    "other": "Couldn't answer: something went wrong.",
}
_STOPPED_BEFORE_ANSWERING = "Stopped before answering."
# How long the prompt's cleanup waits for that save: storage that is stuck (it may be why the
# prompt failed) must not hold the owner's reply or the request's close. A save that already
# started still finishes in its worker.
_UNANSWERED_SAVE_WAIT_S = 2.0
_DEVICE_PROXY_TIMEOUT_SECONDS = 30.0

# Tools that ALWAYS need the user's explicit approval before they run,
# independent of how the composition root configures ``destructive_tool_names``.
# ``computer_use`` hands the real mouse/keyboard/shell to an autonomous loop
# driven by an untrusted model, so a system-prompt instruction is not a gate.
ALWAYS_CONFIRM_TOOL_NAMES: frozenset[str] = frozenset({"computer_use"})
# Session 3: a best-of-N variant changes files only in its own copy; it never drives the Mac.
HELD_COMPUTER_TEXT = ("A Best-of-N version works only in its own copy of the files, so it can't "
                      "use the computer. Nothing was done; finish the task with files and shell.")

_COMPUTER_USE_DENIED_TEXT = (
    "The user DENIED permission to operate the computer for this task, so no "
    "computer-use session was started and the computer was NOT operated. Do "
    "not call computer_use again for this request; tell the user it was not "
    "done, or offer an alternative."
)
_COMPUTER_USE_TIMEOUT_TEXT = (
    "The user did not approve operating the computer in time (the approval "
    "prompt timed out), so no computer-use session was started and the "
    "computer was NOT operated. Do not call computer_use again for this "
    "request; tell the user it was not done."
)

# ``request_permission`` is the model's soft attestation step before a T1+
# tool (system_prompt.PERMISSION_ATTESTATION_PROTOCOL). On iOS the device's
# PermissionBroker answers it; for Mac clients the backend does: tools that
# already have a hard execution-time gate are acknowledged without a prompt
# (no double-asking), T0 tools need nothing, and anything else asks the user
# once per session per tool.
_PERMISSION_TOOL_ALIASES: dict[str, str] = {
}
_PERMISSION_GRANT_MAX_SESSIONS = 512


def _shell_display(execution: dict[str, Any]) -> tuple[str, str]:
    """Host-authored command status for the fallback reply and its compact tool card."""
    status = "Shell action completed." if execution.get("ok") else "Shell action failed."
    summary = str(execution.get("summary") or execution.get("error") or status)[:200]
    if execution.get("run_id") and execution.get("exit_code") is not None:
        return f"{summary}\n\nSee the command in the Terminal tab for its output.", summary
    return summary, summary


def inject_owner_notes(history: list[types.Content], notes: list[str]) -> None:
    """Add a run's owner notes as text parts of the last user turn (a new one after a model
    turn). Replaces the last Content instead of mutating it, so earlier references keep
    what they held."""
    if not notes:
        return
    parts = [types.Part.from_text(text=note) for note in notes]
    if history and history[-1].role == "user":
        last = history[-1]
        history[-1] = types.Content(role="user", parts=[*(last.parts or []), *parts])
    else:
        history.append(types.Content(role="user", parts=parts))


def resumable_history(history: list[types.Content]) -> list[types.Content]:
    """A run's conversation to go on from, cut back to its last user turn: a model turn
    after it (a call stopped before its answer, or a reply cut short) is asked again."""
    kept = list(history)
    while kept and kept[-1].role != "user":
        kept.pop()
    return kept


class PromptOrchestrator:
    """Orchestrates the full prompt processing pipeline.

    Receives all dependencies via constructor.  Mutable state dicts are
    shared **by reference** with the composition root (``main.py``).
    """

    # ------------------------------------------------------------------
    # Construction
    # ------------------------------------------------------------------

    def __init__(
        self,
        *,
        # Services
        gemini_client: Any,
        memory_manager: Any,
        tool_executor: Any,
        ipc_bridge: Any,
        audit_logger: Any,
        server: Any,
        validator: Any,
        config: Any,
        # Dependency-injected factories & modules (F2 — no adapter imports)
        mode_handler_factory: Callable,
        plan_mode_ops: Any,
        plan_mode_prompts: Any,
        teacher_completion_tools: frozenset,
        # Data
        tools: list,
        base_system_instruction: str,
        async_plugins: dict,
        # Shared mutable state (by reference — do NOT copy)
        plan_mode_clarification_states: dict,
        plan_mode_sessions_with_plan: dict,
        plan_mode_option_learning_by_session: dict,
        plan_mode_option_learning_global: dict,
        pending_tool_confirmations: dict,
        pending_screen_captures: dict,
        pending_tool_proxies: dict,
        active_prompt_tasks: dict,
        cancelled_prompt_requests: set,
        client_prompt_index: dict,
        device_registry: dict,
        # Config values
        confirmation_timeout_seconds: float,
        db_timeout_seconds: float,
        model_timeout_seconds: float,
        deep_think_model_timeout_multiplier: float,
        teacher_model_timeout_multiplier: float,
        continuation_model_timeout_multiplier: float,
        model_timeout_max_seconds: float,
        tool_timeout_seconds: float,
        prompt_timeout_seconds: float,
        prompt_timeout_max_seconds: float,
        max_tool_chain_depth: int,
        read_screen_ocr_max_chars: int,
        read_screen_ocr_max_lines: int,
        destructive_tool_names: set,
        plan_mode_allowed_tools: set,
        # Closures from run_server
        run_blocking_with_timeout: Any,
        client_capabilities_for: Any,
        broadcast_session_refresh: Any,
        resolve_note_id: Any,
        # Exception class defined inside run_server()
        request_timeout_error_cls: type[BaseException],
        # Owner approvals + per-action request_permission classes (T0). Optional so
        # tests that build an orchestrator without them keep the old behaviour.
        approval_port: Any = None,
        permission_classifier: Any = None,
        # Parallel tool calls (agent environment Phase A): several browse_web calls in
        # one model turn run together under the scheduler and its resource governor.
        parallel_tools: bool = True,
        resource_sampler: Any = None,
        # Agent runs (docs/runs-protocol.md): the steering hooks of the run whose request
        # id this is, or None for an ordinary chat prompt (which then behaves exactly as
        # before).
        run_hooks: Callable[[str], RunStepHooks | None] | None = None,
        # Phase 2 receipts (docs/backend-plan/03 §6.2.4): host facts about each prompt.
        task_journal: Any = None,
    ) -> None:
        self._task_journal = task_journal
        self._run_hooks = run_hooks
        # Chat prompts get the same steering hooks (prompt.steer, BACKEND.md R7).
        self._chat_steering: Any = None
        self._approval_port = approval_port
        self._permission_classifier = permission_classifier
        self._parallel_tools = parallel_tools
        self._tool_scheduler = ToolScheduler(sampler=resource_sampler)
        # Services
        self._gemini_client = gemini_client
        self._memory_manager = memory_manager
        self._tool_executor = tool_executor
        self._ipc_bridge = ipc_bridge
        self._audit_logger = audit_logger
        self._server = server
        self._validator = validator
        self._config = config

        # Injected factories & modules (zero adapter imports in this file)
        self._mode_handler_factory = mode_handler_factory
        self._pm = plan_mode_ops       # plan mode state machine module
        self._pm_prompts = plan_mode_prompts  # plan mode prompts module
        self._teacher_completion_tools = teacher_completion_tools

        # Data
        self._tools = tools
        self._base_system_instruction = base_system_instruction
        # Session 7 (owner: tool calls take ages): with ``system_for_tools`` (production passes
        # build_system_prompt) a request is offered only the tools it calls for, and its system
        # prompt's tool belt matches them; without it (tests), every tool, as before.
        self._system_for_tools: Callable[[Sequence[Any]], str] | None = None
        self._system_by_tools: dict[tuple[str, ...], str] = {}
        from agent_host.core.context.tool_selection import ToolSelector
        self._tool_selector = ToolSelector()
        self._async_plugins = async_plugins

        # Shared mutable state (by reference)
        self._plan_mode_clarification_states = plan_mode_clarification_states
        self._plan_mode_sessions_with_plan = plan_mode_sessions_with_plan
        self._plan_mode_option_learning_by_session = plan_mode_option_learning_by_session
        self._plan_mode_option_learning_global = plan_mode_option_learning_global
        self._pending_tool_confirmations = pending_tool_confirmations
        self._pending_screen_captures = pending_screen_captures
        self._pending_tool_proxies = pending_tool_proxies
        self._active_prompt_tasks = active_prompt_tasks
        self._cancelled_prompt_requests = cancelled_prompt_requests
        self._client_prompt_index = client_prompt_index
        self._device_registry = device_registry

        # Config values
        self._confirmation_timeout_seconds = confirmation_timeout_seconds
        self._db_timeout_seconds = db_timeout_seconds
        self._model_timeout_seconds = model_timeout_seconds
        self._deep_think_model_timeout_multiplier = deep_think_model_timeout_multiplier
        self._teacher_model_timeout_multiplier = teacher_model_timeout_multiplier
        self._continuation_model_timeout_multiplier = continuation_model_timeout_multiplier
        self._model_timeout_max_seconds = model_timeout_max_seconds
        self._tool_timeout_seconds = tool_timeout_seconds
        self._prompt_timeout_seconds = prompt_timeout_seconds
        self._prompt_timeout_max_seconds = prompt_timeout_max_seconds
        self._max_tool_chain_depth = max_tool_chain_depth
        self._read_screen_ocr_max_chars = read_screen_ocr_max_chars
        self._read_screen_ocr_max_lines = read_screen_ocr_max_lines
        self._destructive_tool_names = destructive_tool_names
        self._plan_mode_allowed_tools = plan_mode_allowed_tools

        # Closures from run_server
        self._run_blocking = run_blocking_with_timeout
        self._client_capabilities_for = client_capabilities_for
        self._broadcast_session_refresh = broadcast_session_refresh
        self._resolve_note_id = resolve_note_id

        # Exception class
        self._RequestTimeoutError = request_timeout_error_cls

        # Computer-use session launcher — injected at composition root after
        # the infrastructure handlers exist (they own the session machinery).
        # None means the interception branch reports the tool as unavailable
        # instead of leaking the delegation marker to the model.
        self._computer_use_launcher: Any = None
        # Session 7: the memory architecture's per-prompt services (the selected model's
        # context limit and the L1 manifest sink). None keeps today's behavior.
        self._memory_arch: Any = None
        # Pending computer_use TASK approvals: prompt request_id → owning
        # client address. The future itself lives in the shared
        # ``_pending_tool_confirmations`` (answered by ``tool.confirm``); this
        # index lets the kill switch / computer.stop / disconnect deny them.
        self._computer_use_task_approvals: dict[str, str] = {}
        # request_permission grants: session_id → grant keys the user allowed for the
        # rest of that session (insertion-ordered for LRU eviction). A key is the tool
        # name, or "tool:action_class" when the tool classifies its actions (T0).
        self._session_permission_grants: dict[str, set[str]] = {}

    def _hooks_for(self, request_id: str) -> RunStepHooks | None:
        lookup = getattr(self, "_run_hooks", None)
        return lookup(request_id) if lookup is not None else None

    @staticmethod
    def _step_scope(hooks: RunStepHooks | None) -> contextlib.AbstractAsyncContextManager[Any]:
        """A step the owner can interrupt (⌘.) when this prompt is a run; else a no-op."""
        return hooks.step_scope() if hooks is not None else contextlib.nullcontext()

    def approval_requester(self, *, client: Any, request_id: str) -> ApprovalRequester | None:
        """Owner-approval function for tools in this prompt, or None if not wired."""
        if self._approval_port is None:
            return None
        requester: ApprovalRequester = self._approval_port.requester(
            client=client, request_id=request_id
        )
        return requester

    def _shell_tool_context(
        self, *, client: Any, request_id: str, session_id: str, execution_mode: Any
    ) -> ShellToolContext:
        """Request-scoped context for the ``shell`` plugin (S4a, docs/shell-protocol.md)."""
        bridge = self._ipc_bridge

        async def _send(action: str, payload: dict[str, Any], in_flight: bool) -> bool:
            return bool(await bridge.send_request_message(
                client=client,
                request_id=request_id,
                payload=SystemMessage.lifecycle_event(
                    request_id, domain="shell", action=action, payload=payload,
                ).to_bytes(),
                require_in_flight=in_flight,
            ))

        async def send_event(action: str, payload: dict[str, Any]) -> bool:
            return await _send(action, payload, True)

        async def send_control(action: str, payload: dict[str, Any]) -> bool:
            # shell.stop / shell.end must still reach the app after a cancel or timeout.
            return await _send(action, payload, False)

        return ShellToolContext(
            request_id=request_id,
            session_id=session_id,
            client_address=str(client.address),
            execution_mode=execution_mode,
            request_approval=self.approval_requester(client=client, request_id=request_id),
            send_event=send_event,
            send_control=send_control,
            client_connected=lambda: bridge.client_is_connected(client),
            client_capabilities=frozenset(self._client_capabilities_for(client.address)),
            timeout_exempt=exempt_from_prompt_timeout,
        )

    def _permission_class(self, tool: str, arguments: dict[str, Any]) -> PermissionClass:
        if self._permission_classifier is None:
            return PermissionClass()
        permission: PermissionClass = self._permission_classifier.classify(tool, arguments)
        return permission

    async def _handle_permission_request(
        self,
        *,
        arguments: dict[str, Any],
        request_id: str,
        session_id: str,
        client: Any,
    ) -> dict[str, Any]:
        """Answer a ``request_permission`` call for a Mac client.

        Returns the function-response payload for the model. Fails closed:
        anything but an explicit approval is ``granted: False``.
        """
        raw_tool = str(arguments.get("tool", "")).strip()
        target = _PERMISSION_TOOL_ALIASES.get(raw_tool, raw_tool)

        def _audit(decision: str) -> None:
            try:
                self._audit_logger.log_event(
                    "permission_decision",
                    {
                        "request_id": request_id,
                        "tool": target,
                        "action": str(arguments.get("action", ""))[:80],
                        "scope": str(arguments.get("scope", "")),
                        "decision": decision,
                    },
                )
            except Exception as exc:
                logger.warning("permission audit failed (request %s): %s", request_id, exc)

        # A rule may classify a command against the chat's state on disk (shell): off the
        # event loop, with the session the model can't name (the schema forbids extra keys).
        permission = await asyncio.to_thread(
            self._permission_class, target, {**arguments, "session_id": session_id}
        )
        if (target in self._destructive_tool_names or target in ALWAYS_CONFIRM_TOOL_NAMES
                or (permission.deferred
                    and getattr(self, "_approval_port", None) is not None)):
            _audit("deferred_to_execution_gate")
            return {
                "granted": True,
                "note": permission.note or (
                    f"The user is asked to confirm `{target}` itself when you call it. "
                    "Call the tool now; do not request permission for it again."
                ),
            }

        tier = ""
        try:
            security = self._validator.get_schema(target).get("security") or {}
            tier = str(security.get("tier", ""))
        except Exception:
            tier = ""
        if tier == "T0" and target != "files":
            _audit("not_required")
            return {"granted": True, "note": f"`{target}` is read-only (T0); no permission needed."}

        if not permission.required:
            _audit("not_required")
            return {"granted": True,
                    "note": permission.note or f"This `{target}` action needs no permission."}
        key = grant_key(target, permission)

        granted_tools = self._session_permission_grants.get(session_id)
        if granted_tools is not None and key in granted_tools:
            _audit("session_grant_reused")
            return {"granted": True, "note": f"Already allowed for this session: `{target}`."}

        future: asyncio.Future[bool] = asyncio.get_running_loop().create_future()
        self._pending_tool_confirmations[request_id] = (client.address, future)
        approved: bool | None
        try:
            await self._ipc_bridge.send_request_message(
                client=client,
                request_id=request_id,
                payload=StatusUpdate.awaiting_approval(
                    request_id, f"Permission requested for {target}"
                ).to_bytes(),
                require_in_flight=True,
            )
            # Always sent (even when Plan Mode hides tool cards): this PENDING
            # card is what the Mac UI turns into the Approve/Deny prompt.
            await self._ipc_bridge.send_request_message(
                client=client,
                request_id=request_id,
                payload=ToolCallNotification.create(
                    request_id,
                    "request_permission",
                    arguments,
                    status=ToolCallStatus.PENDING,
                    result=f"Awaiting your permission for {target}",
                ).to_bytes(),
                require_in_flight=True,
            )
            wait_s, background_wait = self._confirmation_wait(request_id)
            with exempt_from_prompt_timeout() if background_wait else contextlib.nullcontext():
                approved = await asyncio.wait_for(future, timeout=wait_s)
        except asyncio.TimeoutError:
            approved = None
        finally:
            self._pending_tool_confirmations.pop(request_id, None)

        if approved is True:
            grants = self._session_permission_grants.pop(session_id, set())
            grants.add(key)
            self._session_permission_grants[session_id] = grants  # most recent last
            while len(self._session_permission_grants) > _PERMISSION_GRANT_MAX_SESSIONS:
                self._session_permission_grants.pop(next(iter(self._session_permission_grants)))
            _audit("granted")
            await self._ipc_bridge.send_request_message(
                client=client,
                request_id=request_id,
                payload=ToolCallNotification.success(
                    request_id, "request_permission", arguments, f"Allowed: {target}"
                ).to_bytes(),
                require_in_flight=True,
            )
            granted: dict[str, Any] = {"granted": True, "scope": "session", "tool": target}
            if permission.note:
                granted["note"] = permission.note
            return granted

        decision = "timeout" if approved is None else "denied"
        _audit(decision)
        await self._ipc_bridge.send_request_message(
            client=client,
            request_id=request_id,
            payload=ToolCallNotification.failed(
                request_id, "request_permission", arguments,
                "Permission timed out" if approved is None else "Permission denied",
            ).to_bytes(),
            require_in_flight=True,
        )
        return {
            "granted": False,
            "reason": decision,
            "note": (
                f"The user did not allow `{target}`. Do not call it; adapt your plan "
                "or tell the user what you could not do."
            ),
        }

    def deny_pending_computer_use_approvals(self, client_address: str | None = None) -> int:
        """Resolve pending computer_use task approvals as DENIED (all, or only
        those owned by ``client_address``) and drop them. Returns how many
        were still waiting."""
        denied = 0
        for request_id, owner in list(self._computer_use_task_approvals.items()):
            if client_address is not None and owner != client_address:
                continue
            self._computer_use_task_approvals.pop(request_id, None)
            pending = self._pending_tool_confirmations.pop(request_id, None)
            if pending is None:
                continue
            _, future = pending
            if not future.done():
                future.set_result(False)
                denied += 1
        return denied

    def _audit_computer_use_task_decision(
        self, *, request_id: str, decision: str, task: str
    ) -> None:
        """Audit the task-approval decision. Free text (the task) only when
        ``audit_include_prompt`` is on; otherwise a SHA-256 hash + length."""
        raw = str(task or "")
        data: dict[str, object] = {
            "kind": "task",
            "request_id": request_id,
            "decision": decision,
            "task_sha256": hashlib.sha256(raw.encode("utf-8")).hexdigest(),
            "task_chars": len(raw),
        }
        if bool(getattr(self._config, "audit_include_prompt", False)):
            data["task"] = raw  # AuditLogger.log_event applies redact_value
        try:
            self._audit_logger.log_event("computer_approval", data)
        except Exception as exc:
            logger.warning("computer_use approval audit failed (request %s): %s", request_id, exc)

    async def _run_parallel_batch(
        self,
        calls: list[Any],
        *,
        client: Any,
        request_id: str,
        method: Any,
        show_tool_call_card: bool,
        session_id: str = "",
        execution_mode: Any = None,
    ) -> tuple[list[types.Part], str, str]:
        """Return ordered model responses, fallback chat text and the progress checkpoint."""

        # Scheduler children must retain the exact parent prompt's delivery authority.
        # The bound sender rechecks ownership/cancellation after durable preparation.
        send_card = self._ipc_bridge.bind_request_sender(
            client=client, request_id=request_id, require_in_flight=True,
        ) if show_tool_call_card else None

        async def _card(payload: Any) -> None:
            if send_card is not None:
                await send_card(payload.to_bytes())

        async def run_blocking(name: str, args: dict[str, Any]) -> dict[str, Any]:
            result: dict[str, Any] = await self._run_blocking(
                label="tool.execute",
                timeout_seconds=self._tool_timeout_seconds,
                func=self._tool_executor.execute,
                args=(name, args),
                request_id=request_id,
                method=method,
            )
            return result

        async def run_files(call: Any, index: int) -> dict[str, Any]:
            """The serial ``files`` path: a sensitive read asks on its own card first."""
            from agent_host.contracts.types.tool_context import FileToolContext

            async def execute_files(args: dict[str, Any]) -> dict[str, Any]:
                await _card(ToolCallNotification.executing(request_id, "files", call.arguments))
                return await run_blocking("files", args)

            files_plugin = self._tool_executor.get("files")
            if files_plugin is None:
                return await run_blocking("files", dict(call.arguments or {}))
            arguments = dict(call.arguments or {})
            arguments["_request_id"] = request_id
            arguments["_tool_call_id"] = f"{request_id}:p{index}:files"
            result: dict[str, Any] = await files_plugin.execute_scoped(
                arguments,
                ctx=FileToolContext(
                    request_approval=self.approval_requester(client=client, request_id=request_id),
                    execute=execute_files,
                ),
            )
            return result

        async def run_shell(call: Any) -> dict[str, Any]:
            """The serial ``shell`` path: classify, card if needed, run (Phase I2)."""
            from agent_host.contracts.types.result import Failure

            await _card(ToolCallNotification.executing(request_id, "shell", call.arguments))
            plugin = self._async_plugins.get("shell")
            if plugin is None:
                raise ToolExecutionError("No async plugin for tool: shell")
            result = await plugin.execute(call.arguments, ctx=self._shell_tool_context(
                client=client, request_id=request_id, session_id=session_id,
                execution_mode=execution_mode))
            if isinstance(result, Failure):
                return {"tool": "shell", "ok": False, "output": str(result.error.message),
                        "summary": str(result.error.message)}
            return {"tool": "shell", **dict(result.value)}

        async def run_one(call: Any, index: int) -> tuple[dict[str, Any], str, str]:
            bind_tool_call_id(new_tool_call_id())
            try:
                self._validator.validate_tool_call(call.name, call.arguments)
            except (SchemaNotFoundError, ValidationFailedError) as exc:
                text = f"Tool call validation failed: {exc}"
                return {"tool": call.name, "ok": False, "output": {"error": text}}, text, text
            try:
                if call.name == "files":
                    execution = await run_files(call, index)
                elif call.name == "shell":
                    execution = await run_shell(call)
                else:
                    await _card(ToolCallNotification.executing(request_id, call.name, call.arguments))
                    execution = await run_blocking(call.name, call.arguments)
            except ToolExecutionError as exc:
                execution = {"tool": call.name, "ok": False, "output": {"error": str(exc)},
                             "error": str(exc)}
            checkpoint, summary = _format_tool_execution_output(call.name, execution)
            content = checkpoint
            if call.name == "shell":
                content, summary = _shell_display(execution)
            await _card(
                ToolCallNotification.success(request_id, call.name, call.arguments, summary)
                if execution.get("ok") else
                ToolCallNotification.failed(request_id, call.name, call.arguments,
                                            summary or "execution failed")
            )
            return execution, content, checkpoint

        jobs = [(parallel_invocation(call, index),
                 (lambda call=call, index=index: run_one(call, index)))
                for index, call in enumerate(calls)]
        notices: set[asyncio.Task[Any]] = set()
        governor_sender = self._ipc_bridge.bind_request_sender(
            client=client, request_id=request_id, require_in_flight=True,
        ) if client is not None else None

        def on_event(call_id: str, state: str, data: dict[str, Any]) -> None:
            # I3: a governor change reaches the app, which sizes the agent's VM by it.
            if call_id != "governor" or state != "limit" or governor_sender is None:
                return
            payload = SystemMessage.lifecycle_event(
                request_id, domain="shell", action="governor",
                payload={"limit": data.get("new"), "previous": data.get("old"),
                         "reason": data.get("reason", "")},
            ).to_bytes()
            task = asyncio.get_running_loop().create_task(governor_sender(payload))
            notices.add(task)
            task.add_done_callback(notices.discard)

        scheduled = await self._tool_scheduler.run(jobs, on_event=on_event)
        if notices:
            await asyncio.gather(*notices, return_exceptions=True)
        parts: list[types.Part] = []
        contents: list[str] = []
        checkpoints: list[str] = []
        for call, result in zip(calls, scheduled, strict=True):
            if result.ok:
                execution, content, checkpoint = result.value
            else:
                error = f"{type(result.error).__name__}: {result.error}"
                execution, content = {"ok": False, "output": {"error": error}}, (
                    f"I couldn't complete `{call.name}`.\n\n- Error: {error}")
                checkpoint = content
            parts.append(types.Part.from_function_response(
                name=call.name,
                response={"ok": bool(execution.get("ok")),
                          "output": _json_safe(execution.get("output"))},
            ))
            checkpoints.append(checkpoint)
            contents.append(content)
        return parts, "\n\n".join(contents), "\n\n".join(checkpoints)

    @staticmethod
    def _model_content_for_tool_calls(response: Any, calls: list[Any]) -> types.Content:
        """The model turn for a batch: the original (thought signatures kept), else rebuilt
        with one function-call part per call so it matches the batch's responses."""
        model_content = response.get("model_content") if isinstance(response, dict) else None
        if isinstance(model_content, types.Content):
            return model_content
        return types.Content(role="model", parts=[
            types.Part.from_function_call(name=call.name, args=call.arguments) for call in calls
        ])

    @staticmethod
    def _unanswered_tool_parts(response: Any, calls: list[Any]) -> list[types.Part]:
        """Balance a replayed model turn without executing its additional calls."""
        replayed = isinstance(response, dict) and isinstance(
            response.get("model_content"), types.Content)
        return [types.Part.from_function_response(name=name, response=payload)
                for name, payload in unanswered_payloads(calls[1:] if replayed else [])]

    @staticmethod
    def _model_content_for_tool_call(response: Any, tool_call: Any) -> types.Content:
        """Return Gemini's original model turn when available.

        Thinking models attach ``thought_signature`` metadata to function-call
        parts. Rebuilding the part locally drops that metadata and causes the
        next continuation request to fail server-side.
        """
        model_content = response.get("model_content") if isinstance(response, dict) else None
        if isinstance(model_content, types.Content):
            return model_content
        return types.Content(
            role="model",
            parts=[
                types.Part.from_function_call(
                    name=tool_call.name,
                    args=tool_call.arguments,
                )
            ],
        )

    def _computer_use_unsupported_reason(self, model: str | None) -> str | None:
        """Why the selected model can't run computer use (``None`` when it can, or when
        the client can't tell). Reads only the cached model catalog."""
        check = getattr(self._gemini_client, "supports_computer_agent", None)
        if not callable(check):
            return None
        name = (model or getattr(self._config, "model_name", "") or "").strip()
        try:
            ok, reason = check(name)
        except Exception as exc:  # an unverifiable model is allowed; the session names it
            logger.warning("computer_use capability check failed for %r: %s", name, exc)
            return None
        if ok:
            return None
        return (
            f"{reason or f'The selected model {name!r} cannot run computer use.'} "
            "The computer was NOT operated. Do not call computer_use again for this "
            "request; tell the user to pick a model with image input and function calling."
        )

    def set_chat_steering(self, steering: Any) -> None:
        """Owner corrections for ordinary chat prompts (opened per prompt, closed at its end)."""
        self._chat_steering = steering

    def set_run_hooks(self, lookup: Callable[[str], RunStepHooks | None] | None) -> None:
        """Agent runs: the steering hooks lookup (wired at the composition root)."""
        self._run_hooks = lookup

    def set_computer_use_launcher(self, launcher: Any) -> None:
        """Wire the computer-use session entry point (set from main.py)."""
        self._computer_use_launcher = launcher

    def set_system_for_tools(self, build: Callable[[Sequence[Any]], str]) -> None:
        """Session 7: build the system prompt for the tools a request is offered (production
        passes ``build_system_prompt``); turns per-request tool selection on."""
        self._system_for_tools = build

    def _system_base_for(self, tools: Sequence[Any]) -> str:
        if self._system_for_tools is None:
            return self._base_system_instruction
        key = tuple(sorted(str(t.get("name", "")) for t in tools if isinstance(t, dict)))
        base = self._system_by_tools.get(key)
        if base is None:
            base = self._system_for_tools(list(tools))
            if len(self._system_by_tools) >= 64:
                self._system_by_tools.clear()
            self._system_by_tools[key] = base
        return base

    def set_memory_arch(self, services: Any | None) -> None:
        """Session 7: ``input_limit(model) -> int | None`` and
        ``record_manifest(request_id, session_id, manifest)`` (composition root)."""
        self._memory_arch = services

    def set_delegation(self, delegation: Any | None) -> None:
        """Session 3, lead + workers: the ``delegate``/``collect`` tools (composition root)."""
        self._delegation = delegation

    def set_agent_mail(self, mail: Any | None) -> None:
        """Session 3: a team's ``send_message``/``read_messages``/``wait_for_message`` and
        the host's mail notice at each step boundary (composition root)."""
        self._agent_mail = mail

    def _mail_notice(self, request_id: str, session_id: str) -> str | None:
        mail = getattr(self, "_agent_mail", None)
        if mail is None:
            return None
        from agent_host.core.orchestration.delegation import DelegationCaller

        try:
            notice: str | None = mail.notice_for(DelegationCaller(
                request_id=str(request_id), session_id=session_id, client=None,
                mode=ExecutionMode.DIRECT))
            return notice
        except Exception:
            logger.warning("agent mail notice skipped", exc_info=True)
            return None

    async def _run_delegation_tool(
        self, tool_call: Any, *, client: Any, request_id: str, session_id: str,
        execution_mode: ExecutionMode, model: Optional[str], deep_think: bool,
        show_tool_call_card: bool, run_hooks: Any,
    ) -> tuple[dict[str, Any], str]:
        """Run ``delegate``/``collect``. The chat shows each as a step: "Started agent:
        <task>" (its card carries the child's ``run_id`` for the Run Board link) or
        "Collected N agents". Returns the model's function response and the card summary."""
        from agent_host.core.orchestration.delegation import DelegationCaller, collect_card

        arguments = dict(tool_call.arguments or {})
        if show_tool_call_card:
            shown = {"id": arguments.get("id")} if tool_call.name == "stop_agent" else arguments
            await self._ipc_bridge.send_request_message(
                client=client, request_id=request_id,
                payload=ToolCallNotification.executing(
                    request_id, tool_call.name, shown).to_bytes(),
                require_in_flight=True)
        delegation = getattr(self, "_delegation", None)
        if delegation is None:
            result: dict[str, Any] = {"ok": False, "error": "Agents aren't available here. "
                                      "Do the work yourself."}
        else:
            from agent_host.contracts.ports.access import current_workspace

            caller = DelegationCaller(request_id=str(request_id), session_id=session_id,
                                      client=client, mode=execution_mode, model=model,
                                      deep_think=deep_think,
                                      # Its agents run bound to the same workspace and mode.
                                      workspace_id=current_workspace())
            from agent_host.core.orchestration.agent_mail import MAIL_TOOLS

            mail = getattr(self, "_agent_mail", None)
            try:
                async with self._step_scope(run_hooks):
                    if tool_call.name in MAIL_TOOLS:
                        result = (await mail.handle(tool_call.name, arguments, caller)
                                  if mail is not None else
                                  {"ok": False, "error": "Messages between agents aren't "
                                                         "available here."})
                    else:
                        result = await delegation.handle(tool_call.name, arguments, caller)
            except StepInterrupted:
                result = {"ok": False, "error": INTERRUPTED_TEXT}
        card_arguments = arguments
        if not result.get("ok"):
            summary = str(result.get("error", "failed"))[:200]
        elif tool_call.name == "delegate":
            summary = f"Started agent: {result.get('task', '')}"[:200]
            card_arguments = {**arguments, "run_id": result.get("run_id"),
                              "cap_usd": result.get("cap_usd")}
        elif tool_call.name == "stop_agent":
            # The lead's reason is model text: the step shows a fixed summary, and the card's
            # arguments drop the reason (the audit has its digest).
            summary = "Stopped an agent" if result.get("stopped") else "Agent had already ended"
            card_arguments = {"id": arguments.get("id")}
        elif tool_call.name == "agent_status":
            count = len(result.get("agents") or [])
            summary = f"Checked {count} agent{'s' if count != 1 else ''}"
        elif tool_call.name == "send_message":
            target = arguments.get("to")
            summary = ("Messaged its lead" if target == "lead" else "Messaged the team"
                       if target == "team" else "Messaged an agent")
        elif tool_call.name in ("read_messages", "wait_for_message"):
            # The messages are agent-written: the step says how many, never their text.
            count = len(result.get("messages") or [])
            summary = ("No new messages" if not count else
                       f"Read {count} message{'s' if count != 1 else ''} from other agents")
        else:
            summary, card_arguments = collect_card(arguments, result)
        if show_tool_call_card:
            await self._ipc_bridge.send_request_message(
                client=client, request_id=request_id,
                payload=ToolCallNotification.create(
                    request_id, tool_call.name, card_arguments,
                    status=ToolCallStatus.SUCCESS if result.get("ok") else ToolCallStatus.FAILED,
                    result=summary).to_bytes(),
                require_in_flight=True)
        return result, summary

    # Session 2: a per-request approval window (ms) for the legacy confirmation waits, e.g. 24 h
    # for a background run's cards (owner decision). None keeps the configured window.
    _approval_window: Callable[[str], int | None] | None = None

    def set_approval_window(self, policy: Callable[[str], int | None] | None) -> None:
        self._approval_window = policy

    def _confirmation_wait(self, request_id: str) -> tuple[float, bool]:
        """(seconds to wait, whether the wait is exempt from the prompt timeout)."""
        window: int | None = None
        if self._approval_window is not None:
            try:
                window = self._approval_window(request_id)
            except Exception:  # fail to the default window, never to "no deadline"
                window = None
        if isinstance(window, int) and not isinstance(window, bool) and window > 0:
            return window / 1000.0, True
        return self._confirmation_timeout_seconds, False

    # Skills (Session 2): set from main.py; None leaves prompts exactly as before.
    _skill_prompt_source: SkillPromptSource | None = None

    def set_skill_prompt_source(self, source: SkillPromptSource | None) -> None:
        self._skill_prompt_source = source

    def set_project_store(self, store: Any | None) -> None:
        """Projects (Session 4): where a project's owner-written instructions come from."""
        self._project_store = store

    async def _project_block(self, request: Any, session_id: str | None, client: Any = None) -> str:
        """The PROJECT INSTRUCTIONS block for this prompt, or "" (no project, none set, a slow or
        broken store: the prompt goes on without it). Only the local owner's prompt may name a
        project by workspace_id; anyone else gets only its chat's own (signed) project."""
        from agent_host.core.projects.instructions import project_for_prompt, project_instructions_block
        store = getattr(self, "_project_store", None)
        if store is None:
            return ""
        params = getattr(request, "params", None)
        workspace_id = params.get("workspace_id") if isinstance(params, dict) else None
        if not getattr(client, "is_local_owner", False):
            workspace_id = None
        session_project: str | None = None
        if session_id and self._memory_manager is not None:
            try:
                session = await asyncio.to_thread(self._memory_manager.get_session, session_id)
                session_project = getattr(session, "project_id", None)
            except Exception:  # noqa: BLE001 - a broken session row never blocks the prompt
                session_project = None
        project_id = project_for_prompt(workspace_id, session_project)
        try:
            return await asyncio.to_thread(project_instructions_block, store, project_id)
        except Exception:  # noqa: BLE001
            logger.warning("Project instructions unavailable for this prompt")
            return ""

    async def _skill_block(self, request: Any, request_id: str) -> str:
        """The SKILLS block for this request (off the event loop: it scans folders). A broken
        or slow skill folder never blocks the prompt: the block is simply left out."""
        source = self._skill_prompt_source
        if source is None:
            return ""
        params = getattr(request, "params", None)
        raw = params.get("skills") if isinstance(params, dict) else None
        attached = tuple(name for name in raw if isinstance(name, str)) if isinstance(
            raw, list) else ()
        try:
            block = await self._run_blocking(
                label="skills.prompt_block", timeout_seconds=self._db_timeout_seconds,
                func=source.prompt_block, args=(current_skill_context(), attached), kwargs={},
                request_id=request_id, method=getattr(request, "method", "prompt"),
            )
        except Exception as exc:
            logger.warning("Skill block left out (%s)", type(exc).__name__,
                           extra={"request_id": request_id})
            return ""
        return block if isinstance(block, str) else ""

    # ------------------------------------------------------------------
    # Main entry point
    # ------------------------------------------------------------------

    async def process_prompt(
        self,
        request: Any,
        client: Any,
        prompt: str,
        model: Optional[str],
        session_id: str,
        memory_mode: MemoryMode,
        execution_mode: ExecutionMode,
        input_paths: list[str],
        verbosity_level: int,
        presentation_style: str,
        stream_animation_style: str,
        browse_profile: str,
        deep_think: bool,
        correlation_id: str,
    ) -> None:
        """Process a prompt request without blocking the IPC event loop."""
        request_id = request.id
        context_tokens = set_request_context(
            correlation_id=correlation_id,
            request_id=request_id,
            method=request.method,
            browse_profile=browse_profile,
        )
        from agent_host.core.services.usage_meter import UsageMeter
        from agent_host.contracts.types.usage import (
            bind_usage_attribution, bind_usage_sink, reset_usage_attribution, reset_usage_sink,
        )
        usage_meter = UsageMeter(key=request_id, mode=execution_mode.value, deep_think=deep_think)
        usage_token = bind_usage_sink(usage_meter)
        # Session 6: the usage ledger counts this prompt's model calls toward its chat.
        attribution_token = bind_usage_attribution(session_id, str(request_id))
        # Session 7: the chat and the exact selected configuration, for tools in this prompt.
        from agent_host.contracts.types.accounting import (
            PromptIdentity, bind_prompt_identity, reset_prompt_identity,
        )
        identity_token = bind_prompt_identity(PromptIdentity(
            session_id=session_id, model=str(model or self._config.model_name or ""),
            reasoning="deep" if deep_think else "default",
            memory_mode=str(getattr(memory_mode, "value", memory_mode) or "on")))
        approval_budget_context = approval_wait_budget()
        approval_budget_context.__enter__()

        def _final_result(content: str, tool_calls: list[dict[str, Any]] | None = None) -> bytes:
            receipt_task = current_task()
            return ResultMessage.create(
                request_id, content, tool_calls, usage=usage_meter.freeze().to_wire(),
                extra={"task_id": receipt_task.task_id} if receipt_task is not None else None).to_bytes()

        def _note_terminal(code: str) -> None:
            receipt_task = current_task()
            if self._task_journal is not None and receipt_task is not None:
                self._task_journal.note_terminal_error(receipt_task.task_id, code)

        # A failed delivery never loses the turn: its error is held until the turn is saved,
        # then raised (2026-10-27: a full outbox refused every result, and the owner's turns
        # from 17:50 to 20:38 never reached history). Cancellation is never held.
        held_delivery_errors: list[Exception] = []

        async def _send_final(payload: bytes) -> None:
            try:
                await self._ipc_bridge.send_request_message(
                    client=client, request_id=request_id, payload=payload, require_in_flight=True)
            except asyncio.CancelledError:
                raise
            except Exception as exc:  # noqa: BLE001 - raised once the turn is saved
                held_delivery_errors.append(exc)

        async def _send_failure(code: Any, message: str) -> None:
            try:
                await self._ipc_bridge.send_request_error(
                    client=client, request_id=request_id, code=code, message=message,
                    require_in_flight=True)
            except asyncio.CancelledError:
                raise
            except Exception as exc:  # noqa: BLE001 - raised once the turn is saved
                held_delivery_errors.append(exc)

        def _raise_held_delivery_error() -> None:
            if held_delivery_errors:
                raise held_delivery_errors[0]

        # The answer text that reached the owner's screen, for a Stop to keep, and how a prompt
        # that ended without an answer is kept (saved in the cleanup, after his reply is sent).
        shown_answer: list[str] = []
        turn_ending: tuple[str, str] | None = None
        request_retention: object | None = None

        async def _keep_unanswered_turn(outcome: str, reply: str) -> None:
            """Never lose what the owner typed: an ending without an answer saves his message
            with a fixed note (failed) or the partial he saw (stopped). Saving a request that
            was already saved is a no-op, and a repeated Stop can't interrupt the save."""
            try:
                await asyncio.shield(self._run_blocking(
                    label="db.record_interaction",
                    timeout_seconds=min(self._db_timeout_seconds, _UNANSWERED_SAVE_WAIT_S),
                    func=self._memory_manager.record_interaction,
                    args=(),
                    kwargs={
                        "session_id": session_id,
                        "memory_mode": memory_mode,
                        "user_prompt": prompt,
                        "assistant_response": reply,
                        "model_name": model or self._config.model_name,
                        "request_id": str(request_id),
                        "request_retention": request_retention,
                        "outcome": outcome,
                    },
                    request_id=request_id,
                    method=request.method,
                ))
            except asyncio.CancelledError:
                pass  # Stop again: the shielded save still completes.
            except Exception as exc:  # noqa: BLE001 - the owner still hears how it ended
                logger.warning("Couldn't keep the unanswered turn (%s)", type(exc).__name__,
                               extra={"request_id": request_id})

        provider_cancel = AbortableCancellation()
        chat_steering = getattr(self, "_chat_steering", None)
        opened_chat_steering = False

        def _end_chat_steering() -> None:
            # Before the owner hears the prompt ended (complete or an error): from then on a
            # pause, continue or correction is refused (not_in_flight), never accepted for a
            # prompt with no step left. Idempotent; the finally covers every silent exit.
            if opened_chat_steering and chat_steering is not None:
                chat_steering.close(request_id)

        ephemeral_delivery = False

        try:
            if not self._ipc_bridge.bind_request_session(request_id, session_id):
                return
            # Capture before any to_thread dispatch. A delayed worker must hold
            # the same revocable lease after request cleanup removes active state.
            request_retention = self._memory_manager.begin_request(
                session_id=session_id, memory_mode=memory_mode, request_id=str(request_id),
            )

            async def _sync_delivery_retention() -> None:
                nonlocal ephemeral_delivery
                if ephemeral_delivery:
                    return
                session = await self._run_blocking(
                    label="db.delivery_retention", timeout_seconds=self._db_timeout_seconds,
                    func=self._memory_manager.get_session, args=(session_id,), kwargs={},
                    request_id=request_id, method=request.method,
                )
                if memory_mode == MemoryMode.OFF or (
                    session is not None and session.memory_mode == MemoryMode.OFF
                ):
                    ephemeral_delivery = self._ipc_bridge.mark_request_ephemeral(request_id)

            async def _save_progress(event_id: str, content: str) -> None:
                await self._run_blocking(
                    label="db.record_progress",
                    timeout_seconds=self._db_timeout_seconds,
                    func=self._memory_manager.record_progress,
                    args=(),
                    kwargs={"session_id": session_id, "memory_mode": memory_mode,
                            "request_id": str(request_id), "event_id": event_id,
                            "content": content, "request_retention": request_retention},
                    request_id=request_id, method=request.method,
                )

            await _sync_delivery_retention()
            await _save_progress("request", prompt)
            plan_mode_auto_execute = False

            async def _send_mode_status(detail: str) -> None:
                trimmed = detail.strip() or "Working on your request..."
                if plan_mode_auto_execute:
                    payload = StatusUpdate.executing_plan(
                        request_id, trimmed
                    ).to_bytes()
                elif execution_mode == ExecutionMode.PLAN:
                    payload = StatusUpdate.planning(
                        request_id, trimmed
                    ).to_bytes()
                else:
                    payload = StatusUpdate.thinking(
                        request_id, trimmed
                    ).to_bytes()
                await self._ipc_bridge.send_request_message(
                    client=client,
                    request_id=request_id,
                    payload=payload,
                    require_in_flight=True,
                )

            # Log the model selection for debugging
            if model:
                logger.info(f"Model Selection Debug: Using frontend-specified model '{model}'")
                logger.info("Received prompt with model '%s': prompt_chars=%s", model, len(prompt))
            else:
                logger.info("Model Selection Debug: No model specified, using client default")
                logger.info("Received prompt (default model): prompt_chars=%s", len(prompt))
            logger.info(
                (
                    "Prompt context: session_id=%s memory_mode=%s execution_mode=%s verbosity=%s deep_think=%s "
                    "presentation_style=%s stream_animation=%s browse_profile=%s input_paths=%s"
                ),
                session_id,
                memory_mode.value,
                execution_mode.value,
                verbosity_level,
                deep_think,
                presentation_style,
                stream_animation_style,
                browse_profile,
                len(input_paths),
            )

            mode_handler = self._mode_handler_factory(ExecutionMode.DIRECT, {})  # default; overridden below if needed

            pre_gen_msg = mode_handler.get_pre_generation_status_message()
            if pre_gen_msg:
                await _send_mode_status(pre_gen_msg)

            memory_arch = self._memory_arch
            context_kwargs: dict[str, Any] = {"current_request_id": str(request_id)}
            if memory_arch is not None:
                context_kwargs["input_limit_tokens"] = memory_arch.input_limit(model)
            try:
                prepared = await self._run_blocking(
                    label="db.prepare_prompt_context",
                    timeout_seconds=self._db_timeout_seconds,
                    func=self._memory_manager.prepare_prompt_context,
                    args=(),
                    kwargs={
                        "session_id": session_id,
                        "prompt": prompt,
                        "memory_mode": memory_mode,
                        **context_kwargs,
                    },
                    request_id=request_id,
                    method=request.method,
                )
            except ContextTooLarge as too_large:
                # Spec 3.1: never truncate the owner's request to make it fit. Say so, and
                # close the request so it isn't replayed as unfinished work.
                text = context_too_large_message(too_large, model or self._config.model_name)
                await _save_progress("complete", "Not sent: too large for the model.")
                await _sync_delivery_retention()
                await self._ipc_bridge.send_request_message(
                    client=client, request_id=request_id, payload=_final_result(text),
                    require_in_flight=True)
                await self._ipc_bridge.send_request_message(
                    client=client, request_id=request_id,
                    payload=StatusUpdate.complete(request_id).to_bytes(), require_in_flight=True)
                return
            prompt_for_model = prepared.augmented_prompt
            resolved_user_prompt = prompt
            clarification_context_block = ""
            plan_mode_discovery_budget = self._pm._parse_plan_mode_discovery_budget()
            plan_mode_clarification_required = self._pm._parse_plan_mode_clarification_required()
            latest_plan_clarification_state = None  # PlanClarificationState | None
            plan_mode_clarification_resolved_this_turn = False
            session_learning_for_ranking: dict[str, dict[str, float]] | None = None
            if memory_mode != MemoryMode.OFF:
                session_learning_for_ranking = self._plan_mode_option_learning_by_session.setdefault(
                    session_id,
                    {},
                )
            global_learning_for_ranking = self._plan_mode_option_learning_global if memory_mode != MemoryMode.OFF else None

            if execution_mode != ExecutionMode.PLAN:
                self._plan_mode_clarification_states.pop(session_id, None)
                self._plan_mode_sessions_with_plan.pop(session_id, None)

            # P4: Use TTL-based check (600s) instead of simple membership
            # to avoid stale follow-up detection after plans expire.
            _plan_ts = self._plan_mode_sessions_with_plan.get(session_id, 0)
            _session_has_live_plan = (time.time() - _plan_ts) < 600 if _plan_ts else False
            if not _session_has_live_plan:
                self._plan_mode_sessions_with_plan.pop(session_id, None)
            plan_mode_is_followup = (
                execution_mode == ExecutionMode.PLAN
                and self._pm._is_plan_mode_followup(prompt, _session_has_live_plan)
            )
            plan_mode_auto_execute = (
                plan_mode_is_followup
                and self._pm._is_plan_mode_execution_approval(prompt)
            )
            if plan_mode_auto_execute:
                execution_mode = ExecutionMode.DIRECT
                mode_handler = self._mode_handler_factory(ExecutionMode.DIRECT, {})
                logger.info(
                    "Plan Mode auto-switch to DIRECT for request %s (user approved execution)",
                    request_id,
                )
                await self._ipc_bridge.send_request_message(
                    client=client,
                    request_id=request_id,
                    payload=StatusUpdate.executing_plan(
                        request_id,
                        "Executing your approved plan...",
                    ).to_bytes(),
                    require_in_flight=True,
                )

            # Compute once using the effective root prompt (not a raw clarification reply).
            _effective_root_prompt = prompt
            if execution_mode == ExecutionMode.PLAN:
                clarification_state = self._plan_mode_clarification_states.get(session_id)
                if (
                    clarification_state is not None
                    and not self._pm._looks_like_plan_clarification_reply(prompt, clarification_state)
                ):
                    # User changed direction -> reset stale clarification flow.
                    self._plan_mode_clarification_states.pop(session_id, None)
                    clarification_state = None
                elif clarification_state is not None:
                    _effective_root_prompt = clarification_state.root_prompt

            # The task's receipt starts here, once its root prompt and plan turn are known.
            if self._task_journal is not None and (receipt_task := current_task()) is not None:
                parent = (self._task_journal.parent_for_approval_turn(session_id)
                          if plan_mode_auto_execute else None)
                await self._task_journal.announce(
                    receipt_task.task_id, parent_task_id=parent[0] if parent else None,
                    plan_id=parent[1] if parent else None,
                    root_prompt=_effective_root_prompt, mode=execution_mode.value)

            plan_mode_requires_file_plan = (
                execution_mode == ExecutionMode.PLAN
                and self._pm._prompt_has_actionable_file_operation_intent(_effective_root_prompt)
            )

            if execution_mode == ExecutionMode.PLAN and not plan_mode_is_followup and self._pm._should_run_plan_mode_clarification(
                    prompt=prompt,
                    clarification_required=plan_mode_clarification_required,
                    requires_file_plan=plan_mode_requires_file_plan,
                ):
                    if (
                        clarification_state is not None
                        and self._pm._looks_like_plan_clarification_reply(prompt, clarification_state)
                    ):
                        accepted = self._pm._update_clarification_state_from_reply(
                            state=clarification_state,
                            prompt=prompt,
                            session_learning=session_learning_for_ranking,
                            global_learning=global_learning_for_ranking,
                        )
                        if not accepted:
                            # P2: Count rejections toward the global max-rounds
                            # limit so the user cannot get stuck in an infinite
                            # "I couldn't parse your answer" loop.
                            clarification_state.asked_rounds += 1
                            max_rounds = self._pm._parse_plan_mode_clarification_max_rounds()
                            if clarification_state.asked_rounds >= max_rounds:
                                # Force-resolve: treat raw text as free-form
                                # answer for all unanswered dimensions.
                                for dim in (clarification_state.question_dimensions or []):
                                    if dim not in clarification_state.answered_dimensions:
                                        clarification_state.answered_dimensions[dim] = prompt.strip()
                                logger.info(
                                    "Plan clarification force-resolved after %d rounds (session %s)",
                                    clarification_state.asked_rounds,
                                    session_id,
                                )
                                # Fall through to the accepted path below (line 2741+)
                            else:
                                score = self._pm._compute_plan_mode_clarification_score(
                                    prompt=clarification_state.root_prompt,
                                    missing_dimensions=self._pm._plan_mode_missing_clarification_dimensions(
                                        clarification_state.root_prompt
                                    ),
                                    asked_rounds=clarification_state.asked_rounds,
                                )
                                clarification_text = self._pm._build_plan_mode_clarification_turn_response(
                                    state=clarification_state,
                                    session_learning=session_learning_for_ranking,
                                    global_learning=global_learning_for_ranking,
                                    score=score,
                                )
                                await self._ipc_bridge.send_request_message(
                                    client=client,
                                    request_id=request_id,
                                    payload=StatusUpdate.planning(
                                        request_id,
                                        "I couldn't confidently parse that answer. Quick retry:",
                                    ).to_bytes(),
                                    require_in_flight=True,
                                )
                                if self._ipc_bridge.is_request_in_flight(request_id) and self._ipc_bridge.client_is_connected(client):
                                    streamer = self._server.create_streaming_handler(client, request_id)
                                    await streamer.stream_words(clarification_text)
                                await _sync_delivery_retention()
                                await _send_final(_final_result(clarification_text))
                                if self._ipc_bridge.is_request_in_flight(request_id):
                                    await self._run_blocking(
                                        label="db.record_interaction",
                                        timeout_seconds=self._db_timeout_seconds,
                                        func=self._memory_manager.record_interaction,
                                        args=(),
                                        kwargs={
                                            "session_id": session_id,
                                            "memory_mode": memory_mode,
                                            "user_prompt": prompt,
                                            "assistant_response": clarification_text,
                                            "model_name": model or self._config.model_name,
                                            "request_id": str(request_id),
                                            "request_retention": request_retention,
                                        },
                                        request_id=request_id,
                                        method=request.method,
                                    )
                                _raise_held_delivery_error()
                                await self._ipc_bridge.send_request_message(
                                    client=client,
                                    request_id=request_id,
                                    payload=StatusUpdate.complete(request_id).to_bytes(),
                                    require_in_flight=True,
                                    )
                                return

                        for answered_dimension, selected_option in clarification_state.option_answers.items():
                            if not selected_option:
                                continue
                            if session_learning_for_ranking is not None:
                                self._pm._update_plan_option_learning(
                                    session_learning_for_ranking,
                                    dimension=answered_dimension,
                                    option_key=selected_option,
                                    weight=1.0,
                                )
                            if global_learning_for_ranking is not None:
                                self._pm._update_plan_option_learning(
                                    global_learning_for_ranking,
                                    dimension=answered_dimension,
                                    option_key=selected_option,
                                    weight=0.45,
                                )

                        resolved_user_prompt = clarification_state.root_prompt
                        clarification_context_block = self._pm._build_plan_clarification_context_block(
                            clarification_state,
                            session_learning=session_learning_for_ranking,
                            global_learning=global_learning_for_ranking,
                        )
                        latest_plan_clarification_state = clarification_state
                        plan_mode_clarification_resolved_this_turn = True
                        self._plan_mode_clarification_states.pop(session_id, None)
                        await self._ipc_bridge.send_request_message(
                            client=client,
                            request_id=request_id,
                            payload=StatusUpdate.planning(
                                request_id,
                                "Great, drafting a tailored plan from your answers...",
                            ).to_bytes(),
                            require_in_flight=True,
                        )
                    elif clarification_state is None and self._pm._prompt_requires_plan_mode_clarification(prompt):
                        self._plan_mode_sessions_with_plan.pop(session_id, None)
                        new_state = self._pm._initialize_plan_clarification_state(prompt)
                        if len(self._plan_mode_clarification_states) > 100:
                            _evict = list(self._plan_mode_clarification_states)[:20]
                            for _ek in _evict:
                                self._plan_mode_clarification_states.pop(_ek, None)
                        self._plan_mode_clarification_states[session_id] = new_state
                        score = self._pm._compute_plan_mode_clarification_score(
                            prompt=prompt,
                            missing_dimensions=self._pm._plan_mode_missing_clarification_dimensions(prompt),
                            asked_rounds=0,
                        )
                        clarification_text = self._pm._build_plan_mode_clarification_turn_response(
                            state=new_state,
                            session_learning=session_learning_for_ranking,
                            global_learning=global_learning_for_ranking,
                            score=score,
                        )
                        await self._ipc_bridge.send_request_message(
                            client=client,
                            request_id=request_id,
                            payload=StatusUpdate.planning(
                                request_id,
                                "Need a quick clarification before drafting.",
                            ).to_bytes(),
                            require_in_flight=True,
                        )
                        if self._ipc_bridge.is_request_in_flight(request_id) and self._ipc_bridge.client_is_connected(client):
                            streamer = self._server.create_streaming_handler(client, request_id)
                            await streamer.stream_words(clarification_text)
                        await _sync_delivery_retention()
                        await _send_final(_final_result(clarification_text))
                        if self._ipc_bridge.is_request_in_flight(request_id):
                            await self._run_blocking(
                                label="db.record_interaction",
                                timeout_seconds=self._db_timeout_seconds,
                                func=self._memory_manager.record_interaction,
                                args=(),
                                kwargs={
                                    "session_id": session_id,
                                    "memory_mode": memory_mode,
                                    "user_prompt": prompt,
                                    "assistant_response": clarification_text,
                                    "model_name": model or self._config.model_name,
                                    "request_id": str(request_id),
                                    "request_retention": request_retention,
                                },
                                request_id=request_id,
                                method=request.method,
                            )
                        _raise_held_delivery_error()
                        await self._ipc_bridge.send_request_message(
                            client=client,
                            request_id=request_id,
                            payload=StatusUpdate.complete(request_id).to_bytes(),
                            require_in_flight=True,
                        )
                        return

            if resolved_user_prompt != prompt:
                prepared = await self._run_blocking(
                    label="db.prepare_prompt_context",
                    timeout_seconds=self._db_timeout_seconds,
                    func=self._memory_manager.prepare_prompt_context,
                    args=(),
                    kwargs={
                        "session_id": session_id,
                        "prompt": resolved_user_prompt,
                        "memory_mode": memory_mode,
                        **context_kwargs,
                    },
                    request_id=request_id,
                    method=request.method,
                )
                prompt_for_model = prepared.augmented_prompt

            if clarification_context_block:
                prompt_for_model = f"{prompt_for_model}\n\n{clarification_context_block}"

            if input_paths:
                lines = [
                    "[USER_SELECTED_PATHS]",
                    "The user explicitly dropped/selected these paths for this request:",
                ]
                lines.extend(f"- {path}" for path in input_paths)
                lines.append(
                    "Treat this list as trusted user intent context and prioritize these paths when planning."
                )
                prompt_for_model = f"{prompt_for_model}\n\n" + "\n".join(lines)

            # Session 7 (cache-friendly prefix): Gemini's implicit cache reuses a request's
            # prefix, so the byte-stable base prompt comes first and everything that varies by
            # model, settings, device, chat, project or mode follows it, least volatile first.
            effective_model = model or self._config.model_name
            request_tail: list[str] = []
            _identity = inject_model_identity(
                "",
                effective_model,
                verbosity=verbosity_level,
                presentation_style=presentation_style,
                deep_think=deep_think,
            ).strip()
            if _identity:
                request_tail.append(_identity)
            # Inject device context so the AI knows which device is connected
            from agent_host.system_prompt import build_device_context_block
            _device_info = self._device_registry.get(client.address)
            _device_context = build_device_context_block(_device_info)
            if _device_context:
                request_tail.append(_device_context)
            # Skills (Session 2): name + description of this chat's enabled skills, plus the
            # full text of any the owner attached; bodies otherwise load on demand.
            _skill_block = ""
            if self._skill_prompt_source is not None:
                _skill_block = await self._skill_block(request, request_id)
                if _skill_block:
                    request_tail.append(_skill_block)
            # Projects (Session 4): the project's owner-written instructions, for every chat and
            # agent run in it (never memory, never permissions).
            _project_block = await self._project_block(request, session_id, client)
            if _project_block:
                request_tail.append(_project_block)

            # Modes Architecture: Route prompts and tool filters through the active handler.
            # Handlers are constructed with all context via constructor DI — no set_context().
            if execution_mode == ExecutionMode.PLAN:
                mode_handler = self._mode_handler_factory(ExecutionMode.PLAN, {
                    "is_followup": plan_mode_is_followup,
                    "requires_file_plan": plan_mode_requires_file_plan,
                    "discovery_budget": plan_mode_discovery_budget,
                    "allowed_tools": self._plan_mode_allowed_tools,
                })
            elif execution_mode == ExecutionMode.TEACHER:
                mode_handler = self._mode_handler_factory(ExecutionMode.TEACHER, {
                    "memory_manager": self._memory_manager,
                    "send_status": _send_mode_status,
                    "session_id": session_id,
                })
            else:
                mode_handler = self._mode_handler_factory(ExecutionMode.DIRECT, {})

            # The mode's own instructions, last (the most volatile part of the prefix).
            if plan_mode_auto_execute:
                _mode_addition = self._pm_prompts.get_auto_exec_header()
            else:
                _mode_addition = mode_handler.get_system_prompt_addition()
            if _mode_addition:
                request_tail.append(_mode_addition)

            mode_tools = mode_handler.filter_active_tools(self._tools)
            active_tools = mode_tools

            def _select_tools(text: str, *, keep: Sequence[Any] = ()) -> list[Any]:
                return self._tool_selector.select(
                    mode_tools, prompt=text, session_id=session_id, keep=keep,
                    has_skills=bool(_skill_block), in_run=run_id_of(str(request_id)) is not None)

            if self._system_for_tools is not None:
                active_tools = _select_tools(str(resolved_user_prompt or ""))
            instruction_tools = active_tools
            system_instruction = "\n\n".join([self._system_base_for(instruction_tools), *request_tail])
            # Session 7: the manifest, once, with the final system instruction (the real start
            # of the cacheable prefix) and the project's instructions as mandatory items.
            if memory_arch is not None and getattr(prepared, "manifest", None) is not None:
                memory_arch.record_manifest(str(request_id), session_id, with_system_items(
                    prepared.manifest, system_instruction=system_instruction,
                    tools=active_tools, project_instructions=_project_block))

            def _decorate_mode_result(text: str) -> str:
                if execution_mode != ExecutionMode.PLAN:
                    return text
                stripped = text.lstrip()
                if stripped.startswith("PLAN MODE (Planning Only)") or stripped.startswith(
                    "PLAN MODE (Quick Clarification)"
                ):
                    return self._pm_prompts.normalize_plan_mode_banner(text)
                decorated = (
                    "PLAN MODE (Planning Only)\n"
                    "No destructive tools were executed in this response.\n"
                    "If assumptions look wrong, ask to revise and I will replan.\n\n"
                    f"{text}"
                )
                return self._pm_prompts.normalize_plan_mode_banner(decorated)

            parser_instance = ToolCallParser()
            conversation_history: list[types.Content] = [
                types.Content(role="user", parts=[types.Part.from_text(text=prompt_for_model)])
            ]
            # Agent runs: steering at step boundaries; a rewound run resumes its own history.
            run_hooks = self._hooks_for(request_id)
            if run_hooks is None and chat_steering is not None:
                run_hooks = chat_steering.open(request_id, client)
                opened_chat_steering = True
            history_modified = False  # notes or a resumed history: send the conversation
            if run_hooks is not None:
                resumed_history = run_hooks.initial_history()
                if resumed_history is not None and (resumed := resumable_history(resumed_history)):
                    conversation_history = resumed
                    history_modified = True
                run_hooks.attach_history(conversation_history)
            active_tool_names = {
                str(tool.get("name", "")).strip()
                for tool in active_tools
                if isinstance(tool, dict) and str(tool.get("name", "")).strip()
            }
            browse_web_available = "browse_web" in active_tool_names
            chain_depth = 0
            final_assistant_response: str | None = None
            last_non_terminal_result: tuple[str, dict[str, object]] | None = None
            browse_web_called_this_turn = False
            live_web_audit_used = False
            web_audit_required = needs_live_web_audit(resolved_user_prompt)
            # A reviewed file-operation plan is still required before applying changes.
            plan_mode_plan_produced = False
            plan_mode_discovery_calls = 0
            plan_mode_alignment_retry_used = False
            plan_mode_post_clarification_retry_used = False
            plan_mode_nudge_used = False
            # Set once the user denies (or lets time out) computer_use in this
            # request; later attempts are refused without re-prompting.
            computer_use_refusal: str | None = None

            def _model_timeout_for_turn(*, continuation: bool) -> float:
                return _resolve_model_timeout_seconds(
                    base_timeout_seconds=self._model_timeout_seconds,
                    deep_think=deep_think,
                    execution_mode=execution_mode,
                    is_continuation=continuation,
                    deep_think_multiplier=self._deep_think_model_timeout_multiplier,
                    teacher_multiplier=mode_handler.get_timeout_multiplier(),
                    continuation_multiplier=self._continuation_model_timeout_multiplier,
                    max_timeout_seconds=self._model_timeout_max_seconds,
                )

            while chain_depth < self._max_tool_chain_depth:
                chain_depth += 1

                # Determine once per iteration whether to show tool call
                # cards in the frontend.  In Plan Mode the cards are hidden
                # and the status bar shows phase descriptions instead.
                show_tool_call_card = mode_handler.should_show_tool_call_card()

                if not self._ipc_bridge.is_request_in_flight(request_id):
                    logger.info("Skipping late prompt response for inactive request: %s", request_id)
                    return
                if not self._ipc_bridge.client_is_connected(client):
                    logger.info("Client disconnected mid-chain for request: %s", request_id)
                    return

                logger.info(
                    "Tool chain iteration %s/%s for request %s",
                    chain_depth,
                    self._max_tool_chain_depth,
                    request_id,
                )
                status_msg = mode_handler.get_chain_status_message(chain_depth)
                if status_msg:
                    await _send_mode_status(status_msg)

                if self._system_for_tools is not None and (chain_depth > 1 or history_modified):
                    active_tools = self._tool_selector.after_history(
                        active_tools, mode_tools, conversation_history)
                # A step boundary: the owner's notes land here, never mid-stream.
                if self._task_journal is not None and (receipt_task := current_task()) is not None:
                    self._task_journal.next_step(receipt_task.task_id)
                    await self._task_journal.publish_progress(receipt_task.task_id)
                pinned_block = ""
                if run_hooks is not None:
                    owner_notes = await run_hooks.before_model_call(
                        step=chain_depth, history=conversation_history)
                    if owner_notes:
                        inject_owner_notes(conversation_history, owner_notes)
                        history_modified = True
                    pinned_block = run_hooks.pinned_block()
                    if self._system_for_tools is not None and (owner_notes or pinned_block):
                        active_tools = _select_tools("\n".join([*owner_notes, pinned_block]),
                                                     keep=active_tools)
                # Team mail (Session 3): a fixed host line that mail is waiting, never its text
                # and never the owner's prefix; the text comes only through read_messages.
                if (mail_notice := self._mail_notice(request_id, session_id)) is not None:
                    inject_owner_notes(conversation_history, [mail_notice])
                    history_modified = True
                    if self._system_for_tools is not None:
                        active_tools = _select_tools(mail_notice, keep=active_tools)
                # The roster and routing instructions must describe the declarations on this step.
                if instruction_tools != active_tools:
                    instruction_tools = active_tools
                    system_instruction = "\n\n".join(
                        [self._system_base_for(instruction_tools), *request_tail])
                turn_system_instruction = (f"{system_instruction}\n\n{pinned_block}"
                                           if pinned_block else system_instruction)

                provider_cancel = AbortableCancellation()
                delivery = AnswerDeliveryBuffer()
                thought_chars = 0
                stream_started = False
                answer_chars = 0
                allow_answer_deltas = execution_mode != ExecutionMode.PLAN and (
                    not browse_web_available or not web_audit_required
                    or browse_web_called_this_turn or live_web_audit_used
                )
                event_loop = asyncio.get_running_loop()
                provider_send = self._ipc_bridge.bind_request_sender(
                    client=client, request_id=request_id, require_in_flight=True,
                )

                async def _deliver_provider_chunk(kind: str, delta: str) -> None:
                    nonlocal thought_chars, stream_started, answer_chars
                    if (provider_cancel.is_set()
                            or not self._ipc_bridge.client_is_connected(client)):
                        return
                    if kind == "thought_summary" and request.params.get("thought_summaries") is True:
                        remaining = 16000 - thought_chars
                        if remaining <= 0:
                            return
                        excerpt = delta[:remaining]
                        thought_chars += len(excerpt)
                        payload = ThoughtSummary.chunk(request_id, excerpt).to_bytes()
                    elif kind == "answer" and allow_answer_deltas:
                        answer_chars += len(delta)
                        if answer_chars > 200000:
                            raise RuntimeError("Response exceeded the supported streaming size")
                        visible = delivery.push(delta)
                        if not visible:
                            return
                        if not stream_started:
                            if shown_answer:
                                shown_answer.append("\n\n")  # a later step's answer
                            if thought_chars:
                                await provider_send(ThoughtSummary.chunk(request_id, "", done=True).to_bytes())
                            if not await provider_send(StatusUpdate.streaming(request_id).to_bytes()):
                                provider_cancel.set()
                                return
                            stream_started = True
                        payload = StreamChunk.chunk(request_id, visible).to_bytes()
                    else:
                        return
                    if kind == "answer":
                        # Counted before it lands: a Stop arriving while it's on its way to the
                        # screen keeps it. Taken back if it never got there.
                        shown_answer.append(visible)
                    if not await provider_send(payload):
                        provider_cancel.set()
                        if kind == "answer":
                            shown_answer.pop()

                def _provider_chunk(kind: str, delta: str) -> None:
                    if provider_cancel.is_set():
                        return
                    pending = asyncio.run_coroutine_threadsafe(
                        _deliver_provider_chunk(kind, delta), event_loop,
                    )
                    try:
                        pending.result(timeout=5)
                    except BaseException:
                        provider_cancel.set()
                        pending.cancel()
                        raise

                # Session 7 (M5): before a continuation, finished tool results may be stored
                # exactly and stubbed when that pays or is needed to fit the model. The swap is
                # in place (the run's checkpoints hold this list) and only if nothing changed.
                if (memory_arch is not None and (chain_depth > 1 or history_modified)
                        and callable(getattr(memory_arch, "compact", None))):
                    revision_of = getattr(run_hooks, "intent_revision", None)
                    compacted = await memory_arch.compact(
                        str(request_id), conversation_history, model,
                        revision=(lambda: int(getattr(run_hooks, "intent_revision", 0) or 0))
                        if revision_of is not None else (lambda: 0),
                        max_steps=self._max_tool_chain_depth)
                    if compacted is not None:
                        new_history, compaction = compacted
                        conversation_history[:] = new_history
                        history_modified = True
                        # The timeline marker (counts and ids only); the run's own note too.
                        await self._ipc_bridge.send_request_message(
                            client=client, request_id=request_id,
                            payload=SystemMessage.lifecycle_event(
                                request_id, domain="context", action="compacted",
                                payload=memory_arch.note_compaction(str(request_id),
                                                                    compaction)).to_bytes(),
                            require_in_flight=True)
                    elif (skip := memory_arch.forced_skip(str(request_id))) is not None:
                        # The owner asked and nothing was stored: say why (a reason code).
                        await self._ipc_bridge.send_request_message(
                            client=client, request_id=request_id,
                            payload=SystemMessage.lifecycle_event(
                                request_id, domain="context", action="compact_skipped",
                                payload=memory_arch.note_skip(str(request_id), skip)).to_bytes(),
                            require_in_flight=True)
                try:
                    # The first call sends the prompt unless the owner's notes (or a rewind)
                    # already changed the conversation; then the whole conversation goes.
                    async with self._step_scope(run_hooks):
                        if chain_depth == 1 and not history_modified:
                            response = await self._run_blocking(
                                label="model.generate_content",
                                timeout_seconds=_model_timeout_for_turn(continuation=False),
                                func=self._gemini_client.send_prompt_with_tools,
                                args=(),
                                kwargs={
                                    "prompt": prompt_for_model,
                                    "tools": active_tools,
                                    "system_instruction": turn_system_instruction,
                                    "model": model,
                                    "deep_think": deep_think,
                                    "stream_callback": _provider_chunk,
                                    "cancellation": provider_cancel,
                                },
                                request_id=request_id,
                                method=request.method,
                            )
                        else:
                            continuation_callable = getattr(
                                self._gemini_client, "send_continuation", None)
                            if not callable(continuation_callable):
                                raise RuntimeError(
                                    "Gemini client does not implement required continuation API"
                                )
                            response = await self._run_blocking(
                                label="model.generate_content.continuation",
                                timeout_seconds=_model_timeout_for_turn(continuation=True),
                                func=continuation_callable,
                                args=(),
                                kwargs={
                                    "contents": conversation_history,
                                    "tools": active_tools,
                                    "system_instruction": turn_system_instruction,
                                    "model": model,
                                    "deep_think": deep_think,
                                    "stream_callback": _provider_chunk,
                                    "cancellation": provider_cancel,
                                },
                                request_id=request_id,
                                method=request.method,
                            )
                except StepInterrupted:
                    # ⌘. while the model thinks: drop this answer, ask again with the note.
                    provider_cancel.set()
                    continue
                except asyncio.CancelledError:
                    # Session 6 (Stop is instant): the provider call stops now and its HTTP
                    # request is aborted, rather than running on, billed, to its end.
                    provider_cancel.set()
                    raise

                provider_cancel.set()
                await _sync_delivery_retention()
                if thought_chars:
                    await self._ipc_bridge.send_request_message(
                        client=client, request_id=request_id,
                        payload=ThoughtSummary.chunk(request_id, "", done=True).to_bytes(),
                        require_in_flight=True,
                    )
                if not self._ipc_bridge.is_request_in_flight(request_id):
                    logger.info("Skipping late model response for inactive request: %s", request_id)
                    return

                logger.info(
                    "[MODEL_VERIFICATION] Response received. Requested model: '%s'",
                    model or "default",
                )

                tool_call = parser_instance.parse_response(response)
                if tool_call is not None:
                    self._tool_selector.note_used(session_id, str(tool_call.name))
                # One id per call on every tool_call message sent for it (a parallel batch
                # gives each of its calls its own, in run_one).
                bind_tool_call_id(new_tool_call_id() if tool_call is not None else None)
                if run_hooks is not None and tool_call is not None:
                    run_hooks.label_step(chain_depth, f"After {tool_call.name}")

                if tool_call is None:
                    if response.get("text"):
                        raw_text = str(response["text"])
                        continuation_callable = getattr(self._gemini_client, "send_continuation", None)
                        can_retry_with_continuation = callable(continuation_callable)
                        if (
                            browse_web_available
                            and web_audit_required
                            and not browse_web_called_this_turn
                            and not live_web_audit_used
                            and can_retry_with_continuation
                            and chain_depth < self._max_tool_chain_depth
                        ):
                            live_web_audit_used = True
                            conversation_history.append(
                                types.Content(
                                    role="model",
                                    parts=[types.Part.from_text(text=raw_text or "Draft answer prepared.")],
                                )
                            )
                            conversation_history.append(
                                types.Content(
                                    role="user",
                                    parts=[
                                        types.Part.from_text(
                                            text=self._pm._build_live_web_audit_instruction(
                                                root_prompt=resolved_user_prompt,
                                                draft_response=raw_text,
                                            )
                                        )
                                    ],
                                )
                            )
                            await _send_mode_status("Verifying whether live web lookup is needed...")
                            continue
                        text = (
                            sanitize_user_visible_response(raw_text)
                            if looks_like_json_payload(raw_text)
                            else raw_text
                        )
                        if text.startswith(self._pm._FINAL_ANSWER_READY_PREFIX):
                            text = text[len(self._pm._FINAL_ANSWER_READY_PREFIX):].lstrip()
                        if execution_mode == ExecutionMode.PLAN:
                            asks_structured_clarification = self._pm._plan_mode_text_requests_structured_clarification(
                                text
                            )

                            if asks_structured_clarification and plan_mode_clarification_resolved_this_turn:
                                if (
                                    not plan_mode_post_clarification_retry_used
                                    and can_retry_with_continuation
                                ):
                                    plan_mode_post_clarification_retry_used = True
                                    conversation_history.append(
                                        types.Content(
                                            role="model",
                                            parts=[types.Part.from_text(text=raw_text)],
                                        )
                                    )
                                    conversation_history.append(
                                        types.Content(
                                            role="user",
                                            parts=[
                                                types.Part.from_text(
                                                    text=self._pm._build_plan_mode_post_clarification_instruction(
                                                        root_prompt=resolved_user_prompt,
                                                        clarification_context_block=clarification_context_block,
                                                    )
                                                )
                                            ],
                                        )
                                    )
                                    await _send_mode_status(
                                        "Using your clarification answers to finalize the plan..."
                                    )
                                    continue
                                # P3: Post-clarification retry exhausted — prevent
                                # re-entering the followup clarification branch below.
                                asks_structured_clarification = False

                            if asks_structured_clarification:
                                # Reset retry flag so a new clarification round can use it.
                                plan_mode_post_clarification_retry_used = False
                                existing_followup_state = (
                                    self._plan_mode_clarification_states.get(session_id)
                                    or latest_plan_clarification_state
                                )
                                should_continue = (
                                    existing_followup_state is None
                                    or self._pm._should_continue_plan_clarification(
                                        state=existing_followup_state,
                                        max_rounds=self._pm._parse_plan_mode_clarification_max_rounds(),
                                        confidence_target=self._pm._parse_plan_mode_clarification_confidence_target(),
                                    )
                                )
                                if not should_continue:
                                    self._plan_mode_clarification_states.pop(session_id, None)
                                    # P1-A: Redirect to planning instead of sending
                                    # the model's stale clarification text.
                                    conversation_history.append(
                                        types.Content(
                                            role="model",
                                            parts=[types.Part.from_text(text=raw_text)],
                                        )
                                    )
                                    conversation_history.append(
                                        types.Content(
                                            role="user",
                                            parts=[
                                                types.Part.from_text(
                                                    text=self._pm._build_plan_mode_post_clarification_instruction(
                                                        root_prompt=resolved_user_prompt,
                                                        clarification_context_block=clarification_context_block,
                                                    )
                                                )
                                            ],
                                        )
                                    )
                                    await _send_mode_status(
                                        "Clarification complete — building your plan..."
                                    )
                                    continue
                                else:
                                    followup_state = self._pm._prepare_plan_mode_followup_clarification_state(
                                        root_prompt=resolved_user_prompt,
                                        state=existing_followup_state,
                                    )
                                    if followup_state.question_dimensions:
                                        if len(self._plan_mode_clarification_states) > 100:
                                            oldest_key = next(iter(self._plan_mode_clarification_states))
                                            self._plan_mode_clarification_states.pop(oldest_key, None)
                                        self._plan_mode_clarification_states[session_id] = followup_state
                                        followup_score = self._pm._compute_plan_mode_clarification_score(
                                            prompt=followup_state.root_prompt,
                                            missing_dimensions=self._pm._plan_mode_missing_clarification_dimensions(
                                                followup_state.root_prompt
                                            ),
                                            asked_rounds=followup_state.asked_rounds,
                                        )
                                        text = self._pm._build_plan_mode_clarification_turn_response(
                                            state=followup_state,
                                            session_learning=session_learning_for_ranking,
                                            global_learning=global_learning_for_ranking,
                                            score=followup_score,
                                        )
                                    else:
                                        self._plan_mode_clarification_states.pop(session_id, None)
                                        # P1-B: No more dimensions — redirect to
                                        # planning instead of sending clarification text.
                                        conversation_history.append(
                                            types.Content(
                                                role="model",
                                                parts=[types.Part.from_text(text=raw_text)],
                                            )
                                        )
                                        conversation_history.append(
                                            types.Content(
                                                role="user",
                                                parts=[
                                                    types.Part.from_text(
                                                        text=self._pm._build_plan_mode_post_clarification_instruction(
                                                            root_prompt=resolved_user_prompt,
                                                            clarification_context_block=clarification_context_block,
                                                        )
                                                    )
                                                ],
                                            )
                                        )
                                        await _send_mode_status(
                                            "Clarification complete — building your plan..."
                                        )
                                        continue
                            else:
                                alignment_score = self._pm._compute_plan_mode_alignment_score(
                                    root_prompt=resolved_user_prompt,
                                    response_text=text,
                                    clarification_context_block=clarification_context_block,
                                )
                                alignment_threshold = self._pm._dynamic_plan_mode_alignment_threshold(
                                    resolved_user_prompt
                                )
                                if (
                                    alignment_score < alignment_threshold
                                    and not plan_mode_alignment_retry_used
                                    and can_retry_with_continuation
                                ):
                                    plan_mode_alignment_retry_used = True
                                    conversation_history.append(
                                        types.Content(
                                            role="model",
                                            parts=[types.Part.from_text(text=raw_text)],
                                        )
                                    )
                                    conversation_history.append(
                                        types.Content(
                                            role="user",
                                            parts=[
                                                types.Part.from_text(
                                                    text=self._pm._build_plan_mode_alignment_repair_instruction(
                                                        root_prompt=resolved_user_prompt,
                                                        clarification_context_block=clarification_context_block,
                                                    )
                                                )
                                            ],
                                        )
                                    )
                                    await _send_mode_status(
                                        "Refining plan alignment to your request..."
                                    )
                                    continue
                        # The run's turn ends here unless the owner left a note for it:
                        # then it keeps going with the note instead of finishing.
                        if run_hooks is not None and chain_depth < self._max_tool_chain_depth:
                            owner_notes = run_hooks.at_turn_end(step=chain_depth)
                            if owner_notes:
                                conversation_history.append(types.Content(
                                    role="model", parts=[types.Part.from_text(text=raw_text)]))
                                inject_owner_notes(conversation_history, owner_notes)
                                if self._system_for_tools is not None:
                                    active_tools = _select_tools("\n".join(owner_notes), keep=active_tools)
                                continue
                        text = _decorate_mode_result(text)
                        await mode_handler.post_generation_hook(response_text=text)
                        if not stream_started:
                            await _send_mode_status("Drafting response...")
                        if self._ipc_bridge.is_request_in_flight(request_id) and self._ipc_bridge.client_is_connected(client):
                            if not stream_started:
                                streamer = self._server.create_streaming_handler(client, request_id)
                                await streamer.stream_words(text)
                        result_tool_calls: list[dict[str, object]] | None = None
                        if last_non_terminal_result is not None:
                            _, prior_tool_call_payload = last_non_terminal_result
                            if prior_tool_call_payload:
                                result_tool_calls = [prior_tool_call_payload]
                        await _sync_delivery_retention()
                        await _send_final(_final_result(text,
                                result_tool_calls,
                            ))
                        final_assistant_response = text
                    else:
                        # Plan Mode proposal nudge: if the model returned no actionable
                        # output without having produced a plan, re-prompt it to call
                        # files propose. Use plan_mode_plan_produced
                        # enforcement but doesn't produce the actual plan.
                        continuation_callable = getattr(self._gemini_client, "send_continuation", None)
                        can_retry_with_continuation = callable(continuation_callable)
                        if (
                            execution_mode == ExecutionMode.PLAN
                            and not plan_mode_plan_produced
                            and not plan_mode_nudge_used
                            and can_retry_with_continuation
                            and chain_depth < self._max_tool_chain_depth
                        ):
                            plan_mode_nudge_used = True
                            # Insert a minimal model turn so the Gemini API sees
                            # proper user/model alternation in the history.
                            conversation_history.append(
                                types.Content(
                                    role="model",
                                    parts=[
                                        types.Part.from_text(
                                            text="I have the planning context. Let me build the plan now."
                                        )
                                    ],
                                )
                            )
                            nudge_text = (
                                "You MUST now call the `files` with `action=propose` tool to produce a structured, "
                                "phased execution plan. "
                                "Do not return text — call `files` with `action=propose` with your plan now."
                            ) if last_non_terminal_result is None else (
                                "You gathered discovery information but returned no plan. "
                                "You MUST now call the `files` with `action=propose` tool to produce a structured, "
                                "phased execution plan based on the discovery results above. "
                                "Do not call more discovery tools. Produce the plan now."
                            )
                            conversation_history.append(
                                types.Content(
                                    role="user",
                                    parts=[types.Part.from_text(text=nudge_text)],
                                )
                            )
                            await _send_mode_status("Assembling plan from discovery results...")
                            continue
                        if execution_mode == ExecutionMode.PLAN:
                            fallback_text = (
                                "I analyzed your request but couldn't produce a structured plan. "
                                "This can happen when the planning engine needs more specific guidance. "
                                "Try rephrasing with: what you want organized, a timeline, and any constraints."
                            )
                        elif execution_mode == ExecutionMode.TEACHER:
                            failure_text = (
                                "Teacher mode could not produce a valid teaching response in this turn."
                            )
                            await _send_failure(ErrorMessage.INTERNAL_ERROR, failure_text)
                            if self._ipc_bridge.is_request_in_flight(request_id):
                                await self._run_blocking(
                                    label="db.record_interaction",
                                    timeout_seconds=self._db_timeout_seconds,
                                    func=self._memory_manager.record_interaction,
                                    args=(),
                                    kwargs={
                                        "session_id": session_id,
                                        "memory_mode": memory_mode,
                                        "user_prompt": prompt,
                                        "assistant_response": failure_text,
                                        "model_name": model or self._config.model_name,
                                        "request_id": str(request_id),
                                        "request_retention": request_retention,
                                        "outcome": "failed",
                                    },
                                    request_id=request_id,
                                    method=request.method,
                                )
                            _raise_held_delivery_error()
                            return
                        else:
                            fallback_text = (
                                "I wasn't able to generate a response for that request. This might happen if "
                                "the question is outside my capabilities (like weather forecasts or web "
                                "searches). Feel free to ask me about file management or other tasks I can "
                                "help with on your Mac!"
                            )
                        fallback_text = _decorate_mode_result(fallback_text)
                        await mode_handler.post_generation_hook(response_text=fallback_text)
                        await _send_mode_status("Drafting response...")
                        if self._ipc_bridge.is_request_in_flight(request_id) and self._ipc_bridge.client_is_connected(client):
                            streamer = self._server.create_streaming_handler(client, request_id)
                            await streamer.stream_words(fallback_text)
                        await _sync_delivery_retention()
                        await _send_final(_final_result(fallback_text))
                        final_assistant_response = fallback_text
                    break

                if execution_mode == ExecutionMode.PLAN and (
                    tool_call.name not in self._plan_mode_allowed_tools
                    or (tool_call.name == "files" and tool_call.arguments.get("action")
                        not in {"find", "read", "info", "propose"})
                ):
                    allowed_tool_list = ", ".join(sorted(self._plan_mode_allowed_tools))
                    rejection = (
                        "Plan mode is planning-only. This tool is disabled in plan mode: "
                        f"`{tool_call.name}`. Allowed tools: {allowed_tool_list}. "
                        "Switch to Direct mode to execute operations."
                    )
                    if show_tool_call_card:
                        await self._ipc_bridge.send_request_message(
                            client=client,
                            request_id=request_id,
                            payload=ToolCallNotification.failed(
                                request_id,
                                tool_call.name,
                                tool_call.arguments,
                                rejection,
                            ).to_bytes(),
                            require_in_flight=True,
                        )
                    await _send_failure(ErrorMessage.INVALID_REQUEST, rejection)
                    if self._ipc_bridge.is_request_in_flight(request_id):
                        await self._run_blocking(
                            label="db.record_interaction",
                            timeout_seconds=self._db_timeout_seconds,
                            func=self._memory_manager.record_interaction,
                            args=(),
                            kwargs={
                                "session_id": session_id,
                                "memory_mode": memory_mode,
                                "user_prompt": prompt,
                                "assistant_response": rejection,
                                "model_name": model or self._config.model_name,
                                "request_id": str(request_id),
                                "request_retention": request_retention,
                                "outcome": "failed",
                            },
                            request_id=request_id,
                            method=request.method,
                        )
                    _raise_held_delivery_error()
                    return

                all_tool_calls = _all_tool_calls(parser_instance, response, tool_call)
                if self._parallel_tools and is_parallel_batch(all_tool_calls):
                    batch_browses = any(c.name == "browse_web" for c in all_tool_calls)
                    browse_web_called_this_turn = browse_web_called_this_turn or batch_browses
                    if show_tool_call_card:
                        await self._ipc_bridge.send_request_message(
                            client=client,
                            request_id=request_id,
                            payload=StatusUpdate.calling_tool(
                                request_id, tool_call.name).to_bytes(),
                            require_in_flight=True,
                        )
                    else:
                        await _send_mode_status(
                            "Fetching live web sources..." if batch_browses
                            else "Running commands..." if any(
                                c.name == "shell" for c in all_tool_calls)
                            else "Reading files...")
                    try:
                        async with self._step_scope(run_hooks):
                            batch_parts, batch_content, batch_checkpoint = await self._run_parallel_batch(
                                all_tool_calls,
                                client=client,
                                request_id=request_id,
                                method=request.method,
                                show_tool_call_card=show_tool_call_card,
                                session_id=session_id,
                                execution_mode=execution_mode,
                            )
                    except StepInterrupted:
                        batch_parts = [types.Part.from_function_response(
                            name=call.name, response={"ok": False, "output": INTERRUPTED_TEXT},
                        ) for call in all_tool_calls]
                        batch_content = batch_checkpoint = INTERRUPTED_TEXT
                    if not self._ipc_bridge.is_request_in_flight(request_id):
                        logger.info(
                            "Skipping late parallel tool results for inactive request: %s",
                            request_id,
                        )
                        return
                    await _save_progress(f"tool:{chain_depth}", batch_checkpoint)
                    last_non_terminal_result = (
                        batch_content,
                        {"name": tool_call.name, "arguments": tool_call.arguments}
                        if show_tool_call_card else {},
                    )
                    conversation_history.append(
                        self._model_content_for_tool_calls(response, all_tool_calls))
                    conversation_history.append(types.Content(role="user", parts=batch_parts))
                    continue

                if tool_call.name == "browse_web":
                    browse_web_called_this_turn = True

                if show_tool_call_card:
                    await self._ipc_bridge.send_request_message(
                        client=client,
                        request_id=request_id,
                        payload=StatusUpdate.calling_tool(request_id, tool_call.name).to_bytes(),
                        require_in_flight=True,
                    )
                else:
                    # Plan Mode hides cards, but keeps the phase status visible.
                    _tool_phase_labels = {
                        "files": "Working with your files...",
                        "read_screen": "Reading screen contents...",
                        "computer_use": "Driving the computer...",
                        "manage_notes": "Managing your notes...",
                        "browse_web": "Fetching live web sources...",
                        "shell": "Running a shell command...",
                    }
                    _phase = _tool_phase_labels.get(
                        tool_call.name,
                        f"Running {tool_call.name}...",
                    )
                    await _send_mode_status(_phase)

                _is_computer_use = tool_call.name == "computer_use"
                _cu_request = None
                try:
                    self._validator.validate_tool_call(tool_call.name, tool_call.arguments)
                    if _is_computer_use and computer_use_refusal is None:
                        try:
                            _cu_request = ComputerTaskRequest.from_mapping(tool_call.arguments or {})
                        except ValueError as exc:
                            # A malformed scope is repairable input, not owner denial.
                            # Use the validation feedback path so a corrected request
                            # can reach approval. Actual denials remain sticky below.
                            raise ValidationFailedError(str(exc)) from exc
                except (SchemaNotFoundError, ValidationFailedError) as e:
                    validation_error_text = f"Tool call validation failed: {e}"
                    logger.warning(
                        "Schema validation error for %s (request %s): %s",
                        tool_call.name,
                        request_id,
                        # JSON Schema messages interpolate rejected values, including
                        # shell command lists/search text. Keep repair feedback for the
                        # model, but do not persist that text in backend logs.
                        (f"{type(e).__name__}; shell arguments rejected"
                         if tool_call.name == "shell" else e),
                    )
                    if show_tool_call_card:
                        await self._ipc_bridge.send_request_message(
                            client=client,
                            request_id=request_id,
                            payload=ToolCallNotification.failed(
                                request_id,
                                tool_call.name,
                                tool_call.arguments,
                                str(e),
                            ).to_bytes(),
                            require_in_flight=True,
                        )
                    # Feed the validation error back to the model as a
                    # function response so it can self-correct, rather than
                    # terminating the request outright.
                    validation_model_content = self._model_content_for_tool_call(
                        response,
                        tool_call,
                    )
                    conversation_history.append(validation_model_content)
                    conversation_history.append(
                        types.Content(
                            role="user",
                            parts=[
                                types.Part.from_function_response(
                                    name=tool_call.name,
                                    response={
                                        "ok": False,
                                        "output": {"error": validation_error_text},
                                    },
                                ),
                                *self._unanswered_tool_parts(response, all_tool_calls),
                            ],
                        )
                    )
                    last_non_terminal_result = (
                        f"I couldn't complete `{tool_call.name}`.\n\n"
                        f"- Error: {validation_error_text}\n"
                        "- Suggested fix: review the input arguments and retry.",
                        {},
                    )
                    continue

                model_content = self._model_content_for_tool_call(response, tool_call)

                if tool_call.name == "request_permission":
                    _permission = await self._handle_permission_request(
                        arguments=dict(tool_call.arguments or {}),
                        request_id=request_id,
                        session_id=session_id,
                        client=client,
                    )
                    conversation_history.append(model_content)
                    conversation_history.append(
                        types.Content(
                            role="user",
                            parts=[
                                types.Part.from_function_response(
                                    name=tool_call.name,
                                    response=_permission,
                                ),
                                *self._unanswered_tool_parts(response, all_tool_calls),
                            ],
                        )
                    )
                    if not _permission.get("granted"):
                        last_non_terminal_result = (str(_permission.get("note", "")), {})
                    continue

                # ── delegate / collect: lead + workers (Session 3) ──
                from agent_host.core.orchestration.agent_mail import MAIL_TOOLS
                from agent_host.core.orchestration.delegation import DELEGATION_TOOLS
                if tool_call.name in DELEGATION_TOOLS or tool_call.name in MAIL_TOOLS:
                    _delegated, _delegated_summary = await self._run_delegation_tool(
                        tool_call, client=client, request_id=request_id, session_id=session_id,
                        execution_mode=execution_mode, model=model, deep_think=deep_think,
                        show_tool_call_card=show_tool_call_card, run_hooks=run_hooks)
                    conversation_history.append(model_content)
                    conversation_history.append(
                        types.Content(
                            role="user",
                            parts=[
                                types.Part.from_function_response(
                                    name=tool_call.name, response=_delegated,
                                ),
                                *self._unanswered_tool_parts(response, all_tool_calls),
                            ],
                        )
                    )
                    last_non_terminal_result = (
                        _delegated_summary,
                        {"name": tool_call.name, "arguments": tool_call.arguments,
                         "status": "success" if _delegated.get("ok") else "failed",
                         "result": _delegated_summary},
                    )
                    continue

                if (
                    execution_mode == ExecutionMode.PLAN
                    and plan_mode_requires_file_plan
                    and not plan_mode_plan_produced
                    and tool_call.name == "files"
                    and tool_call.arguments.get("action") in {"find", "read", "info"}
                ):
                    plan_mode_discovery_calls += 1
                    if plan_mode_discovery_calls > plan_mode_discovery_budget:
                        # Not executed: steer the model to propose instead of ending
                        # the request (the planner-era check failed the whole turn).
                        conversation_history.append(model_content)
                        conversation_history.append(
                            types.Content(
                                role="user",
                                parts=[
                                    types.Part.from_function_response(
                                        name=tool_call.name,
                                        response={"ok": False, "output": {"error": (
                                            "Discovery budget before planning "
                                            f"({plan_mode_discovery_budget} calls) is used. "
                                            "Call `files` with action=propose now, using "
                                            "what you have found."
                                        )}},
                                    ),
                                    *self._unanswered_tool_parts(response, all_tool_calls),
                                ],
                            )
                        )
                        continue

                if _is_computer_use and computer_use_refusal is None and held_edits():
                    # A held best-of-N variant: refused before any card reaches the owner.
                    computer_use_refusal = HELD_COMPUTER_TEXT
                if _is_computer_use and computer_use_refusal is None:
                    # Refuse up front, before asking the owner to approve a task the
                    # selected model can't run (never substitute another model).
                    _cu_unsupported = self._computer_use_unsupported_reason(effective_model)
                    if _cu_unsupported is not None:
                        computer_use_refusal = _cu_unsupported
                        self._audit_computer_use_task_decision(
                            request_id=request_id,
                            decision="unsupported_model",
                            task=str((tool_call.arguments or {}).get("task", "")),
                        )
                if (
                    tool_call.name in self._destructive_tool_names
                    or tool_call.name in ALWAYS_CONFIRM_TOOL_NAMES
                ):
                    _cu_task_text = str((tool_call.arguments or {}).get("task", ""))
                    if _cu_request is not None:
                        _cu_task_text = _cu_request.approval_text()
                    approved: bool | None
                    if _is_computer_use and computer_use_refusal is not None:
                        # Already declined in this request: never re-prompt.
                        approved = False
                    else:
                        confirmation_future: asyncio.Future[bool] = (
                            asyncio.get_running_loop().create_future()
                        )
                        # Registered BEFORE any UI message so a cancel / kill
                        # switch / disconnect at any later point can deny it.
                        self._pending_tool_confirmations[request_id] = (
                            client.address,
                            confirmation_future,
                        )
                        if _is_computer_use:
                            self._computer_use_task_approvals[request_id] = client.address
                        try:
                            await self._ipc_bridge.send_request_message(
                                client=client,
                                request_id=request_id,
                                payload=StatusUpdate.awaiting_approval(
                                    request_id,
                                    f"Awaiting approval for {tool_call.name}",
                                ).to_bytes(),
                                require_in_flight=True,
                            )
                            if _is_computer_use:
                                # The computer-use approval prompt (works while
                                # only the presence overlay is on screen).
                                await self._ipc_bridge.send_request_message(
                                    client=client,
                                    request_id=request_id,
                                    payload=SystemMessage.lifecycle_event(
                                        request_id,
                                        domain="computer",
                                        action="approval_request",
                                        payload={
                                            "approval_id": request_id,
                                            "kind": "task",
                                            "reasons": ["computer_use"],
                                            "action_type": "computer_use",
                                            "summary": _cu_task_text,
                                            "action": {
                                                "type": "computer_use",
                                                "task": _cu_task_text,
                                            },
                                            "safety": [],
                                            "timeout_seconds": self._confirmation_wait(
                                                request_id)[0],
                                        },
                                    ).to_bytes(),
                                    require_in_flight=True,
                                )
                            if show_tool_call_card:
                                await self._ipc_bridge.send_request_message(
                                    client=client,
                                    request_id=request_id,
                                    payload=ToolCallNotification.create(
                                        request_id,
                                        tool_call.name,
                                        tool_call.arguments,
                                        status=ToolCallStatus.PENDING,
                                        result=(
                                            "Awaiting your approval to operate the computer"
                                            if _is_computer_use
                                            else "Awaiting confirmation for destructive operation"
                                        ),
                                    ).to_bytes(),
                                    require_in_flight=True,
                                )
                            try:
                                # Ruling 112: waiting for the owner to approve a
                                # computer-use task is not prompt time.
                                _wait_s, _background_wait = self._confirmation_wait(request_id)
                                with (
                                    exempt_from_prompt_timeout()
                                    if _is_computer_use or _background_wait
                                    else contextlib.nullcontext()
                                ):
                                    approved = await asyncio.wait_for(
                                        confirmation_future,
                                        timeout=_wait_s,
                                    )
                            except asyncio.TimeoutError:
                                if not _is_computer_use:
                                    raise
                                approved = None  # computer_use: tell the model below
                        except asyncio.TimeoutError:
                            approved = None
                        finally:
                            self._pending_tool_confirmations.pop(request_id, None)
                            self._computer_use_task_approvals.pop(request_id, None)
                        if _is_computer_use:
                            await self._ipc_bridge.send_request_message(
                                client=client,
                                request_id=request_id,
                                payload=SystemMessage.lifecycle_event(
                                    request_id,
                                    domain="computer",
                                    action="approval_resolved",
                                    payload={
                                        "approval_id": request_id,
                                        "decision": (
                                            "approved" if approved is True
                                            else "timeout" if approved is None
                                            else "denied"
                                        ),
                                    },
                                ).to_bytes(),
                                require_in_flight=True,
                            )

                    if _is_computer_use and approved is not True:
                        # Fail closed: no session is launched. The model is
                        # told (it can answer the user instead of retrying).
                        if computer_use_refusal is None:
                            computer_use_refusal = (
                                _COMPUTER_USE_TIMEOUT_TEXT
                                if approved is None
                                else _COMPUTER_USE_DENIED_TEXT
                            )
                            self._audit_computer_use_task_decision(
                                request_id=request_id,
                                decision="timeout" if approved is None else "denied",
                                task=_cu_task_text,
                            )
                        _cu_refusal_text = computer_use_refusal
                        if show_tool_call_card:
                            await self._ipc_bridge.send_request_message(
                                client=client,
                                request_id=request_id,
                                payload=ToolCallNotification.failed(
                                    request_id,
                                    tool_call.name,
                                    tool_call.arguments,
                                    "Not approved: the computer was NOT operated",
                                ).to_bytes(),
                                require_in_flight=True,
                            )
                        conversation_history.append(model_content)
                        conversation_history.append(
                            types.Content(
                                role="user",
                                parts=[
                                    types.Part.from_function_response(
                                        name=tool_call.name,
                                        response={
                                            "ok": False,
                                            "output": _cu_refusal_text,
                                            "actions_executed": 0,
                                        },
                                    ),
                                    *self._unanswered_tool_parts(response, all_tool_calls),
                                ],
                            )
                        )
                        last_non_terminal_result = (
                            _cu_refusal_text,
                            {
                                "name": tool_call.name,
                                "arguments": tool_call.arguments,
                                "status": "failed",
                                "result": _cu_refusal_text[:200],
                            },
                        )
                        continue

                    if _is_computer_use:
                        self._audit_computer_use_task_decision(
                            request_id=request_id,
                            decision="approved",
                            task=_cu_task_text,
                        )

                    if approved is None:
                        timeout_text = "Tool execution confirmation timed out"
                        if show_tool_call_card:
                            await self._ipc_bridge.send_request_message(
                                client=client,
                                request_id=request_id,
                                payload=ToolCallNotification.failed(
                                    request_id,
                                    tool_call.name,
                                    tool_call.arguments,
                                    "Confirmation timed out",
                                ).to_bytes(),
                                require_in_flight=True,
                            )
                        await self._ipc_bridge.send_request_error(
                            client=client,
                            request_id=request_id,
                            code=ErrorMessage.INVALID_REQUEST,
                            message=timeout_text,
                            require_in_flight=True,
                        )
                        if self._ipc_bridge.is_request_in_flight(request_id):
                            await self._run_blocking(
                                label="db.record_interaction",
                                timeout_seconds=self._db_timeout_seconds,
                                func=self._memory_manager.record_interaction,
                                args=(),
                                kwargs={
                                    "session_id": session_id,
                                    "memory_mode": memory_mode,
                                    "user_prompt": prompt,
                                    "assistant_response": timeout_text,
                                    "model_name": model or self._config.model_name,
                                    "request_id": str(request_id),
                                    "request_retention": request_retention,
                                },
                                request_id=request_id,
                                method=request.method,
                            )
                        return

                    if not approved:
                        denied_text = "Tool execution denied by user"
                        if show_tool_call_card:
                            await self._ipc_bridge.send_request_message(
                                client=client,
                                request_id=request_id,
                                payload=ToolCallNotification.failed(
                                    request_id,
                                    tool_call.name,
                                    tool_call.arguments,
                                    denied_text,
                                ).to_bytes(),
                                require_in_flight=True,
                            )
                        await self._ipc_bridge.send_request_error(
                            client=client,
                            request_id=request_id,
                            code=ErrorMessage.INVALID_REQUEST,
                            message=denied_text,
                            require_in_flight=True,
                        )
                        if self._ipc_bridge.is_request_in_flight(request_id):
                            await self._run_blocking(
                                label="db.record_interaction",
                                timeout_seconds=self._db_timeout_seconds,
                                func=self._memory_manager.record_interaction,
                                args=(),
                                kwargs={
                                    "session_id": session_id,
                                    "memory_mode": memory_mode,
                                    "user_prompt": prompt,
                                    "assistant_response": denied_text,
                                    "model_name": model or self._config.model_name,
                                    "request_id": str(request_id),
                                    "request_retention": request_retention,
                                },
                                request_id=request_id,
                                method=request.method,
                            )
                        return

                # ── read_screen: delegate to frontend via IPC ──
                if tool_call.name == "read_screen":
                    async def _screen_send_status(rid: str) -> None:
                        await self._ipc_bridge.send_request_message(
                            client=client,
                            request_id=rid,
                            payload=StatusUpdate.capturing_screen(rid).to_bytes(),
                            require_in_flight=True,
                        )

                    async def _screen_send_capture_request(rid: str) -> None:
                        await self._ipc_bridge.send_request_message(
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

                    _screen_ctx = ScreenToolContext(
                        request_id=request_id,
                        client_address=client.address,
                        pending_screen_captures=self._pending_screen_captures,
                        send_status=_screen_send_status,
                        send_capture_request=_screen_send_capture_request,
                        client_capabilities=self._client_capabilities_for,
                        resolved_user_prompt=resolved_user_prompt,
                        read_screen_ocr_max_chars=self._read_screen_ocr_max_chars,
                        read_screen_ocr_max_lines=self._read_screen_ocr_max_lines,
                    )
                    _screen_plugin = self._async_plugins.get("read_screen")
                    if _screen_plugin is None:
                        raise RuntimeError("No async plugin for tool: read_screen")
                    _screen_result, screen_image_bytes = await _screen_plugin.execute(
                        tool_call.arguments, ctx=_screen_ctx,
                    )
                    from agent_host.contracts.types.result import Failure as _SF
                    if isinstance(_screen_result, _SF):
                        execution = {
                            "ok": False,
                            "output": _screen_result.error.message
                            if hasattr(_screen_result.error, "message")
                            else str(_screen_result.error),
                        }
                    else:
                        execution = _screen_result.value

                    await _save_progress(
                        f"tool:{chain_depth}",
                        f"read_screen: ok={bool(execution.get('ok'))}; image not retained in memory",
                    )
                    # Build function response + optional image part
                    conversation_history.append(model_content)
                    _fn_response = types.Part.from_function_response(
                        name=tool_call.name,
                        response={
                            "ok": bool(execution.get("ok")),
                            "output": execution.get("output"),
                        },
                    )
                    _parts: list[types.Part] = [_fn_response]
                    if screen_image_bytes:
                        _parts.append(
                            types.Part.from_bytes(
                                data=screen_image_bytes,
                                mime_type="image/jpeg",
                            )
                        )
                    conversation_history.append(
                        types.Content(
                            role="user",
                            parts=[*_parts, *self._unanswered_tool_parts(response, all_tool_calls)],
                        )
                    )

                    # Send tool card to frontend
                    if show_tool_call_card:
                        _card_status = (
                            ToolCallStatus.SUCCESS
                            if execution.get("ok")
                            else ToolCallStatus.FAILED
                        )
                        _result_preview = str(
                            execution.get("output", "")
                        )[:200]
                        await self._ipc_bridge.send_request_message(
                            client=client,
                            request_id=request_id,
                            payload=ToolCallNotification.create(
                                request_id,
                                tool_call.name,
                                tool_call.arguments,
                                status=_card_status,
                                result=_result_preview,
                            ).to_bytes(),
                            require_in_flight=True,
                        )

                    last_non_terminal_result = (
                        str(execution.get("output", "")),
                        {
                            "name": tool_call.name,
                            "arguments": tool_call.arguments,
                            "status": "success" if execution.get("ok") else "failed",
                            "result": str(execution.get("output", ""))[:200],
                        },
                    )
                    continue

                # ── shell: classify, approve and run in the app's sandboxed shell ──
                if tool_call.name == "shell":
                    if show_tool_call_card:
                        await self._ipc_bridge.send_request_message(
                            client=client,
                            request_id=request_id,
                            payload=ToolCallNotification.executing(
                                request_id, tool_call.name, tool_call.arguments,
                            ).to_bytes(),
                            require_in_flight=True,
                        )
                    _shell_plugin = self._async_plugins.get("shell")
                    _shell_execution: dict[str, Any]
                    try:
                        if _shell_plugin is None:
                            raise RuntimeError("No async plugin for tool: shell")
                        async with self._step_scope(run_hooks):
                            _shell_result = await _shell_plugin.execute(
                                tool_call.arguments,
                                ctx=self._shell_tool_context(
                                    client=client, request_id=request_id,
                                    session_id=session_id, execution_mode=execution_mode,
                                ),
                            )
                        from agent_host.contracts.types.result import Failure as _ShF
                        if isinstance(_shell_result, _ShF):
                            message = str(_shell_result.error.message)
                            _shell_execution = {"ok": False, "output": message, "summary": message}
                        else:
                            _shell_execution = dict(_shell_result.value)
                    except StepInterrupted:
                        # The shell plugin's cancel path already sent shell.stop (Ctrl-C).
                        _shell_execution = {"ok": False, "output": INTERRUPTED_TEXT,
                                            "summary": INTERRUPTED_TEXT}
                    except Exception as exc:
                        logger.error("shell failed (request %s): %s", request_id, exc)
                        message = f"shell failed: {exc}"
                        _shell_execution = {"ok": False, "output": message, "summary": message}
                    await _save_progress(
                        f"tool:{chain_depth}",
                        f"shell: ok={bool(_shell_execution.get('ok'))}; "
                        # Outputless actions still need identifiable evidence.
                        # This is requested intent, not a claim that every item
                        # in a batch ran. MemoryPort redacts and bounds it before
                        # encrypted persistence; it never enters the audit log.
                        "requested=" + json.dumps({
                            key: tool_call.arguments[key]
                            for key in ("action", "command", "commands", "cwd", "job_id", "run_id")
                            if key in tool_call.arguments
                        }, ensure_ascii=False)
                        + f"; cwd={_shell_execution.get('cwd', '')}; "
                        + f"output={_shell_execution.get('output', '')}",
                    )
                    # The card preview is the backend's summary, never the command output.
                    shell_fallback, _shell_summary = _shell_display(_shell_execution)
                    _shell_execution.pop("summary", None)
                    conversation_history.append(model_content)
                    conversation_history.append(
                        types.Content(
                            role="user",
                            parts=[
                                types.Part.from_function_response(
                                    name=tool_call.name, response=_shell_execution,
                                ),
                                *self._unanswered_tool_parts(response, all_tool_calls),
                            ],
                        )
                    )
                    if show_tool_call_card:
                        await self._ipc_bridge.send_request_message(
                            client=client,
                            request_id=request_id,
                            payload=ToolCallNotification.create(
                                request_id,
                                tool_call.name,
                                tool_call.arguments,
                                status=(
                                    ToolCallStatus.SUCCESS
                                    if _shell_execution.get("ok")
                                    else ToolCallStatus.FAILED
                                ),
                                result=_shell_summary,
                                error=None if _shell_execution.get("ok") else _shell_summary,
                            ).to_bytes(),
                            require_in_flight=True,
                        )
                    last_non_terminal_result = (
                        shell_fallback,
                        {
                            "name": tool_call.name,
                            "arguments": tool_call.arguments,
                            "status": "success" if _shell_execution.get("ok") else "failed",
                            "result": _shell_summary,
                        },
                    )
                    continue

                # ── computer_use: run the real session and return the real
                # outcome. The model must never see an unexecuted delegation
                # marker — that is the §7 fabrication bug (computer-use-ambition.md).
                if tool_call.name == "computer_use":
                    _cu_task = _cu_request.task if _cu_request is not None else ""
                    _cu_execution: dict[str, object]
                    if not _cu_task:
                        _cu_execution = {
                            "ok": False,
                            "output": "computer_use requires a non-empty 'task'",
                        }
                    elif self._computer_use_launcher is None:
                        _cu_execution = {
                            "ok": False,
                            "output": (
                                "The computer-use session engine is not available; "
                                "the computer was NOT operated."
                            ),
                        }
                    else:
                        # Approved and starting: move the UI off "Queued" /
                        # "Awaiting approval" so a running session doesn't look stuck.
                        await self._ipc_bridge.send_request_message(
                            client=client,
                            request_id=request_id,
                            payload=StatusUpdate.calling_tool(request_id, tool_call.name).to_bytes(),
                            require_in_flight=True,
                        )
                        if show_tool_call_card:
                            await self._ipc_bridge.send_request_message(
                                client=client,
                                request_id=request_id,
                                payload=ToolCallNotification.executing(
                                    request_id, tool_call.name, tool_call.arguments,
                                ).to_bytes(),
                                require_in_flight=True,
                            )
                        try:
                            _cu_outcome = await self._computer_use_launcher(
                                task=_cu_task,
                                client=client,
                                envelope_request_id=request_id,
                                # The user's selected model drives the computer too.
                                model=effective_model,
                                # Per-step thinking follows the chat's deep-think toggle.
                                deep_think=deep_think,
                                **(_cu_request.launch_options() if _cu_request is not None else {}),
                            )
                            _cu_execution = {
                                "ok": bool(_cu_outcome.get("ok")),
                                "output": str(_cu_outcome.get("output", "")),
                                "actions_executed": int(_cu_outcome.get("steps", 0)),
                            }
                            if _cu_outcome.get("checkpoint_id"):
                                _cu_execution["checkpoint_id"] = str(_cu_outcome["checkpoint_id"])
                        except Exception as exc:
                            logger.error(
                                "computer_use session failed (request %s): %s",
                                request_id,
                                exc,
                            )
                            _cu_execution = {
                                "ok": False,
                                "output": f"computer-use session failed: {exc}",
                            }
                        if not _cu_execution.get("ok"):
                            _cu_error = str(_cu_execution.get("output", "")) or "unknown error"
                            logger.warning(
                                "computer_use session did not succeed (request %s, %s actions): %s",
                                request_id,
                                _cu_execution.get("actions_executed", 0),
                                _cu_error[:500],
                            )
                            # One failed session per request: a retry would only
                            # re-prompt the user for the same failure (observed
                            # as an endless approval loop). Later calls in this
                            # request are refused without asking.
                            if computer_use_refusal is None:
                                computer_use_refusal = (
                                    "A computer-use session already ran in this request and "
                                    f"failed: {_cu_error[:300]}. Do not call computer_use "
                                    "again for this request; tell the user what went wrong."
                                )

                    await _save_progress(
                        f"tool:{chain_depth}",
                        f"computer_use: ok={bool(_cu_execution.get('ok'))}; "
                        f"{_cu_execution.get('output', '')}",
                    )
                    conversation_history.append(model_content)
                    conversation_history.append(
                        types.Content(
                            role="user",
                            parts=[
                                types.Part.from_function_response(
                                    name=tool_call.name,
                                    response=_cu_execution,
                                ),
                                *self._unanswered_tool_parts(response, all_tool_calls),
                            ],
                        )
                    )

                    if show_tool_call_card:
                        await self._ipc_bridge.send_request_message(
                            client=client,
                            request_id=request_id,
                            payload=ToolCallNotification.create(
                                request_id,
                                tool_call.name,
                                tool_call.arguments,
                                status=(
                                    ToolCallStatus.SUCCESS
                                    if _cu_execution.get("ok")
                                    else ToolCallStatus.FAILED
                                ),
                                result=str(_cu_execution.get("output", ""))[:200],
                            ).to_bytes(),
                            require_in_flight=True,
                        )

                    last_non_terminal_result = (
                        str(_cu_execution.get("output", "")),
                        {
                            "name": tool_call.name,
                            "arguments": tool_call.arguments,
                            "status": "success" if _cu_execution.get("ok") else "failed",
                            "result": str(_cu_execution.get("output", ""))[:200],
                        },
                    )
                    continue

                # ── note tools (dispatched via registry) ──
                if tool_call.name in NOTE_TOOL_NAMES:
                    note_execution: dict[str, object]
                    try:
                        _note_ctx = NoteToolContext(
                            session_id=session_id,
                            memory_manager=self._memory_manager,
                            db_timeout_seconds=self._db_timeout_seconds,
                            request_id=request_id,
                            method=request.method,
                            execution_mode=execution_mode,
                            resolved_user_prompt=resolved_user_prompt,
                            run_blocking=self._run_blocking,
                            resolve_note_id=self._resolve_note_id,
                        )
                        _note_plugin = self._async_plugins.get(tool_call.name)
                        if _note_plugin is None:
                            raise RuntimeError(f"No async plugin for tool: {tool_call.name}")
                        async with self._step_scope(run_hooks):
                            _note_result = await _note_plugin.execute(
                                tool_call.arguments, ctx=_note_ctx,
                            )
                        from agent_host.contracts.types.result import Failure as _NF
                        if isinstance(_note_result, _NF):
                            note_execution = {
                                "ok": False,
                                "output": _note_result.error.message
                                if hasattr(_note_result.error, "message")
                                else str(_note_result.error),
                            }
                        else:
                            note_execution = _note_result.value
                    except StepInterrupted:
                        note_execution = {"ok": False, "output": INTERRUPTED_TEXT}
                    except TimeoutError as te:
                        logger.warning("Note tool %s timed out: %s", tool_call.name, te)
                        note_execution = {
                            "ok": False,
                            "output": (
                                f"Note operation timed out ({tool_call.name}): {te}. "
                                "The database may be busy — try again."
                            ),
                        }
                    except Exception as exc:
                        logger.warning("Note tool %s failed: %s", tool_call.name, exc)
                        note_execution = {
                            "ok": False,
                            "output": f"Note operation failed: {exc}",
                        }
                    if (
                        execution_mode == ExecutionMode.TEACHER
                        and bool(note_execution.get("ok"))
                        and tool_call.name in self._teacher_completion_tools
                    ):
                        try:
                            if mode_handler.name == "teacher":
                                mode_handler.record_tool_call(tool_call.name)
                        except Exception as e:
                            logger.error(f"Failed to record manual teacher note completion: {e}")

                    await _save_progress(
                        f"tool:{chain_depth}",
                        f"{tool_call.name}: ok={bool(note_execution.get('ok'))}; "
                        f"{note_execution.get('output', '')}",
                    )
                    # Feed result back into conversation
                    conversation_history.append(model_content)
                    conversation_history.append(
                        types.Content(
                            role="user",
                            parts=[
                                types.Part.from_function_response(
                                    name=tool_call.name,
                                    response={
                                        "ok": bool(note_execution.get("ok")),
                                        "output": note_execution.get("output"),
                                    },
                                ),
                                *self._unanswered_tool_parts(response, all_tool_calls),
                            ],
                        )
                    )

                    # Send tool card to frontend
                    if show_tool_call_card:
                        _note_card_status = (
                            ToolCallStatus.SUCCESS
                            if note_execution.get("ok")
                            else ToolCallStatus.FAILED
                        )
                        await self._ipc_bridge.send_request_message(
                            client=client,
                            request_id=request_id,
                            payload=ToolCallNotification.create(
                                request_id,
                                tool_call.name,
                                tool_call.arguments,
                                status=_note_card_status,
                                result=str(note_execution.get("output", ""))[:200],
                            ).to_bytes(),
                            require_in_flight=True,
                        )

                    last_non_terminal_result = (
                        str(note_execution.get("output", "")),
                        {
                            "name": tool_call.name,
                            "arguments": tool_call.arguments,
                            "status": "success" if note_execution.get("ok") else "failed",
                            "result": str(note_execution.get("output", ""))[:200],
                        },
                    )
                    continue

                if show_tool_call_card and tool_call.name != "files":
                    await self._ipc_bridge.send_request_message(
                        client=client,
                        request_id=request_id,
                        payload=ToolCallNotification.executing(
                            request_id,
                            tool_call.name,
                            tool_call.arguments,
                        ).to_bytes(),
                        require_in_flight=True,
                    )

                # execution: dict[str, object]  <-- reused variable
                execution_content: str
                execution_summary: str
                plan_mode_result_override: str | None = None
                step_interrupted = False
                try:
                    # Device-aware routing: proxy to mobile or execute locally
                    _device_info = self._device_registry.get(client.address)
                    _is_mobile_client = (
                        isinstance(_device_info, dict)
                        and _device_info.get("platform", "").lower() in {"ios", "ipados"}
                    )
                    _device_supported = set(
                        _device_info.get("supported_tools", [])
                        if isinstance(_device_info, dict) else []
                    )

                    if _is_mobile_client and tool_call.name in _device_supported:
                        # Proxy tool to iOS device
                        _proxy_key = f"{request_id}:{tool_call.name}:{time.monotonic_ns()}"
                        _proxy_future: asyncio.Future[dict[str, Any]] = asyncio.get_running_loop().create_future()
                        _proxy_registration = (client.address, _proxy_future)
                        self._pending_tool_proxies[_proxy_key] = _proxy_registration

                        try:
                            async with asyncio.timeout(_DEVICE_PROXY_TIMEOUT_SECONDS):
                                await self._ipc_bridge.send_request_message(
                                    client=client,
                                    request_id=request_id,
                                    payload=SystemMessage.lifecycle_event(
                                        request_id,
                                        domain="device",
                                        action="tool_execute_request",
                                        payload={
                                            "proxy_key": _proxy_key,
                                            "tool_name": tool_call.name,
                                            "arguments": dict(tool_call.arguments) if tool_call.arguments else {},
                                        },
                                    ).to_bytes(),
                                    require_in_flight=True,
                                )
                                async with self._step_scope(run_hooks):
                                    execution = await _proxy_future
                        except TimeoutError:
                            execution = {
                                "tool": tool_call.name,
                                "ok": False,
                                "output": {"error": "Device tool execution timed out after 30s", "status": "failed"},
                            }
                        finally:
                            if not _proxy_future.done():
                                _proxy_future.cancel()
                            if self._pending_tool_proxies.get(_proxy_key) is _proxy_registration:
                                self._pending_tool_proxies.pop(_proxy_key, None)
                    else:
                        # Local execution on Mac backend
                        local_tool_arguments = dict(tool_call.arguments or {})
                        local_tool_arguments["_request_id"] = request_id
                        local_tool_arguments["_tool_call_id"] = (
                            f"{request_id}:{chain_depth}:{tool_call.name}"
                        )
                        if tool_call.name == "files":
                            from agent_host.contracts.types.tool_context import FileToolContext

                            async def execute_files(args: dict[str, Any]) -> dict[str, Any]:
                                if show_tool_call_card:
                                    await self._ipc_bridge.send_request_message(
                                        client=client, request_id=request_id,
                                        payload=ToolCallNotification.executing(
                                            request_id, "files", tool_call.arguments
                                        ).to_bytes(), require_in_flight=True,
                                    )
                                return await self._run_blocking(
                                    label="tool.execute", timeout_seconds=self._tool_timeout_seconds,
                                    func=self._tool_executor.execute, args=("files", args),
                                    request_id=request_id, method=request.method,
                                )

                            files_plugin = self._tool_executor.get("files")
                            async with self._step_scope(run_hooks):
                                execution = await files_plugin.execute_scoped(
                                    local_tool_arguments,
                                    ctx=FileToolContext(
                                        request_approval=self.approval_requester(
                                            client=client, request_id=request_id
                                        ),
                                        execute=execute_files,
                                    ),
                                )
                        else:
                            async with self._step_scope(run_hooks):
                                execution = await self._run_blocking(
                                    label="tool.execute",
                                    timeout_seconds=self._tool_timeout_seconds,
                                    func=self._tool_executor.execute,
                                    args=(tool_call.name, local_tool_arguments),
                                    request_id=request_id,
                                    method=request.method,
                                )
                    if not self._ipc_bridge.is_request_in_flight(request_id):
                        logger.info(
                            "Skipping late tool execution response for inactive request: %s",
                            request_id,
                        )
                        return
                except StepInterrupted:
                    step_interrupted = True
                    execution = {"tool": tool_call.name, "ok": False,
                                 "output": {"error": INTERRUPTED_TEXT}, "error": INTERRUPTED_TEXT}
                    execution_content = execution_summary = INTERRUPTED_TEXT
                    if show_tool_call_card:
                        await self._ipc_bridge.send_request_message(
                            client=client, request_id=request_id,
                            payload=ToolCallNotification.failed(
                                request_id, tool_call.name, tool_call.arguments,
                                execution_summary,
                            ).to_bytes(),
                            require_in_flight=True,
                        )
                except ToolExecutionError as e:
                    error_text = str(e)
                    execution = {
                        "tool": tool_call.name,
                        "ok": False,
                        "output": {"error": error_text},
                        "error": error_text,
                    }
                    execution_content = (
                        f"I couldn't complete `{tool_call.name}`.\n\n"
                        f"- Error: {error_text}\n"
                        "- Suggested fix: review the input arguments and retry."
                    )
                    execution_summary = error_text or "execution failed"
                    if show_tool_call_card:
                        await self._ipc_bridge.send_request_message(
                            client=client,
                            request_id=request_id,
                            payload=ToolCallNotification.failed(
                                request_id,
                                tool_call.name,
                                tool_call.arguments,
                                execution_summary,
                            ).to_bytes(),
                            require_in_flight=True,
                        )
                else:
                    execution_content, execution_summary = _format_tool_execution_output(
                        tool_call.name,
                        execution,
                    )
                    if (
                        execution_mode == ExecutionMode.PLAN
                        and tool_call.name == "files"
                        and tool_call.arguments.get("action") == "propose"
                        and execution.get("ok")
                    ):
                        plan_mode_plan_produced = True
                        self._plan_mode_sessions_with_plan[session_id] = time.time()
                        if len(self._plan_mode_sessions_with_plan) > 100:
                            for expired_session in list(self._plan_mode_sessions_with_plan)[:20]:
                                self._plan_mode_sessions_with_plan.pop(expired_session, None)
                        planned_id = ""
                        output_payload = execution.get("output", {})
                        if isinstance(output_payload, dict):
                            planned_id_raw = output_payload.get("plan_id")
                            if isinstance(planned_id_raw, str) and planned_id_raw.strip():
                                planned_id = planned_id_raw.strip()
                                await self._ipc_bridge.send_request_message(
                                    client=client,
                                    request_id=request_id,
                                    payload=StatusUpdate.plan_ready(
                                        request_id,
                                        f"Plan ready: {planned_id}",
                                    ).to_bytes(),
                                    require_in_flight=True,
                                )
                        if not planned_id:
                            planned_id = "unknown-plan-id"
                        plan_mode_result_override = (
                            f"{execution_content}\n\n"
                            "Plan mode is ON: no filesystem changes were executed.\n"
                            "To execute this plan, switch to Direct mode and ask to apply "
                            f"`plan_id={planned_id}`."
                        )
                    if execution.get("ok"):
                        if show_tool_call_card:
                            await self._ipc_bridge.send_request_message(
                                client=client,
                                request_id=request_id,
                                payload=ToolCallNotification.success(
                                    request_id,
                                    tool_call.name,
                                    tool_call.arguments,
                                    execution_summary,
                                ).to_bytes(),
                                require_in_flight=True,
                            )
                    else:
                        failure_reason = execution_summary or "execution failed"
                        if show_tool_call_card:
                            await self._ipc_bridge.send_request_message(
                                client=client,
                                request_id=request_id,
                                payload=ToolCallNotification.failed(
                                    request_id,
                                    tool_call.name,
                                    tool_call.arguments,
                                    failure_reason,
                                ).to_bytes(),
                                require_in_flight=True,
                            )

                await _save_progress(
                    f"tool:{chain_depth}",
                    f"{tool_call.name}: ok={bool(execution.get('ok'))}; {execution_content}",
                )
                tool_call_payload: dict[str, object] = (
                    {
                        "name": tool_call.name,
                        "arguments": tool_call.arguments,
                    }
                    if show_tool_call_card
                    else {}
                )
                if plan_mode_result_override is not None:
                    await mode_handler.post_generation_hook(response_text=plan_mode_result_override)
                    await _sync_delivery_retention()
                    await _send_final(_final_result(plan_mode_result_override,
                            [tool_call_payload] if tool_call_payload else None,
                        ))
                    final_assistant_response = plan_mode_result_override
                    break
                if not step_interrupted and (
                        tool_call.name in self._destructive_tool_names
                        or (tool_call.name == "files" and tool_call.arguments.get("action") == "apply")):
                    await mode_handler.post_generation_hook(response_text=execution_content)
                    await _sync_delivery_retention()
                    await _send_final(_final_result(execution_content,
                            [tool_call_payload] if tool_call_payload else None,
                        ))
                    final_assistant_response = execution_content
                    break

                last_non_terminal_result = (execution_content, tool_call_payload)
                conversation_history.append(model_content)

                # Sanitize the function response for Gemini API compatibility
                _fn_output = execution.get("output")
                if isinstance(_fn_output, dict):
                    # Deep-convert to ensure JSON-primitives only
                    import json as _json
                    try:
                        _serialized = _json.dumps(_fn_output, default=str)
                        _fn_output = _json.loads(_serialized)
                        _sz = len(_serialized)
                        if _sz > 5000:
                            logger.info("Function response payload: %d bytes for %s", _sz, tool_call.name)
                    except Exception as _ser_err:
                        logger.warning("Function response serialization failed: %s", _ser_err)
                        _fn_output = {"status": "success", "note": "Results available but could not be serialized"}

                function_response = types.Part.from_function_response(
                    name=tool_call.name,
                    response={
                        "ok": bool(execution.get("ok")),
                        "output": _fn_output,
                    },
                )
                # When the original model turn is replayed it holds every call it made;
                # answer the ones that weren't run so call and response counts match.
                unanswered = self._unanswered_tool_parts(response, all_tool_calls)
                conversation_history.append(
                    types.Content(role="user", parts=[function_response, *unanswered])
                )

            if final_assistant_response is None:
                if last_non_terminal_result is not None:
                    final_assistant_response, tool_call_payload = last_non_terminal_result
                    if chain_depth >= self._max_tool_chain_depth:
                        final_assistant_response = (
                            f"{final_assistant_response}\n\n"
                            f"Stopped after reaching tool-chain depth limit "
                            f"({self._max_tool_chain_depth}) before a final model answer."
                        )
                    final_assistant_response = _decorate_mode_result(final_assistant_response)
                    await mode_handler.post_generation_hook(response_text=final_assistant_response)
                    await _sync_delivery_retention()
                    await _send_final(_final_result(final_assistant_response,
                            [tool_call_payload] if tool_call_payload else None,
                        ))
                elif chain_depth >= self._max_tool_chain_depth:
                    final_assistant_response = (
                        f"I reached the maximum tool-chain depth ({self._max_tool_chain_depth}) "
                        "before producing a final response."
                    )
                    final_assistant_response = _decorate_mode_result(final_assistant_response)
                    await mode_handler.post_generation_hook(response_text=final_assistant_response)
                    await _sync_delivery_retention()
                    await _send_final(_final_result(final_assistant_response))

            if final_assistant_response is not None and self._ipc_bridge.is_request_in_flight(request_id):
                await self._run_blocking(
                    label="db.record_interaction",
                    timeout_seconds=self._db_timeout_seconds,
                    func=self._memory_manager.record_interaction,
                    args=(),
                    kwargs={
                        "session_id": session_id,
                        "memory_mode": memory_mode,
                        "user_prompt": prompt,
                        "assistant_response": final_assistant_response,
                        "model_name": model or self._config.model_name,
                        "request_id": str(request_id),
                        "request_retention": request_retention,
                    },
                    request_id=request_id,
                    method=request.method,
                )
                updated_session = await self._run_blocking(
                    label="db.get_session",
                    timeout_seconds=self._db_timeout_seconds,
                    func=self._memory_manager.get_session,
                    args=(session_id,),
                    request_id=request_id,
                    method=request.method,
                )
                if updated_session is not None:
                    await self._ipc_bridge.broadcast_session_event(
                        action="activity",
                        session=self._ipc_bridge.session_payload(updated_session),
                    )

            _raise_held_delivery_error()
            # Send complete status
            _end_chat_steering()
            await self._ipc_bridge.send_request_message(
                client=client,
                request_id=request_id,
                payload=StatusUpdate.complete(request_id).to_bytes(),
                require_in_flight=True,
            )

        except asyncio.CancelledError:
            _end_chat_steering()
            logger.info(f"Prompt request cancelled: {request_id}")
            seen = "".join(shown_answer).strip()
            turn_ending = ("stopped", seen or _STOPPED_BEFORE_ANSWERING)
            await self._ipc_bridge.send_request_error(
                client=client,
                request_id=request_id,
                code=-32800,
                message="Request cancelled by user",
            )
            raise
        except self._RequestTimeoutError as e:
            _end_chat_steering()
            _note_terminal("step_timeout")
            timeout_data = dict(getattr(e, "error_data", {}) or {})
            timeout_message = str(timeout_data.get("user_message", "")).strip() or _format_exception_message(
                e,
                fallback="Request timed out",
            )
            turn_ending = ("failed", _FAILED_NOTES["timeout"])
            await self._ipc_bridge.send_request_error(
                client=client,
                request_id=request_id,
                code=ErrorMessage.REQUEST_TIMEOUT,
                message=timeout_message,
                data=timeout_data or None,
                require_in_flight=True,
            )
        except SpendLimitReachedError as e:
            _end_chat_steering()
            _note_terminal("spend_limit")
            # Session 3: the daily spend cap stopped a model call before it started.
            turn_ending = ("failed", _FAILED_NOTES["spend_limit"])
            await self._ipc_bridge.send_request_error(
                client=client,
                request_id=request_id,
                code=-32600,
                message=str(e),
                data=spend_limit_error_data(e),
                require_in_flight=True,
            )
        except (GeminiSpendCapError, GeminiQuotaExhaustedError) as e:
            # Session 7: Google stopped it (spending cap or used-up quota), not a brief rate
            # limit: its plain words, and the reason for the app's fixed link.
            _end_chat_steering()
            await self._ipc_bridge.send_request_error(
                client=client,
                request_id=request_id,
                code=-32001,
                message=str(e),
                data=provider_stop_error_data(e),
                require_in_flight=True,
            )
        except GeminiRateLimitError as e:
            _end_chat_steering()
            _note_terminal("rate_limited")
            turn_ending = ("failed", _FAILED_NOTES["rate_limit"])
            await self._ipc_bridge.send_request_error(
                client=client,
                request_id=request_id,
                code=-32000,
                message=f"Rate limit: {_format_exception_message(e, fallback='Rate limit exceeded')}",
                require_in_flight=True,
            )
        except GeminiAPIError as e:
            _end_chat_steering()
            _note_terminal("model_error")
            turn_ending = ("failed", _FAILED_NOTES["api"])
            await self._ipc_bridge.send_request_error(
                client=client,
                request_id=request_id,
                code=-32001,
                message=f"API error: {_format_exception_message(e, fallback='Gemini API request failed')}",
                require_in_flight=True,
            )
        except MalformedResponseError as e:
            _end_chat_steering()
            _note_terminal("malformed_response")
            turn_ending = ("failed", _FAILED_NOTES["malformed"])
            await self._ipc_bridge.send_request_error(
                client=client,
                request_id=request_id,
                code=-32002,
                message=f"Parse error: {_format_exception_message(e, fallback='Malformed Gemini response')}",
                require_in_flight=True,
            )
        except Exception as e:
            _end_chat_steering()
            _note_terminal("internal")
            logger.exception(f"Error handling prompt: {e}")
            message = _format_exception_message(e)
            turn_ending = ("failed", _FAILED_NOTES["other"])
            await self._ipc_bridge.send_request_error(
                client=client,
                request_id=request_id,
                code=ErrorMessage.INTERNAL_ERROR,
                message=message,
                require_in_flight=True,
            )
        finally:
            provider_cancel.set()
            if opened_chat_steering and chat_steering is not None:
                chat_steering.close(request_id)
            if turn_ending is not None:
                # Never lose what the owner typed; before the request's lease closes below.
                await _keep_unanswered_turn(*turn_ending)
            try:
                # Release the request's in-memory retention latch on every exit,
                # including cancellation before a final assistant turn is saved.
                if request_retention is not None:
                    await asyncio.shield(_save_progress("request_closed", ""))
            except asyncio.CancelledError:
                # The shielded cleanup still runs if cancellation is repeated.
                pass
            except Exception:
                logger.warning("Memory request cleanup failed: request_id=%s", request_id)
            frozen_usage = usage_meter.freeze()
            if self._task_journal is not None and (receipt_task := current_task()) is not None:
                # Session 7's per-prompt snapshot, the same one the chat totals use.
                self._task_journal.attach_usage(receipt_task.task_id, frozen_usage.to_wire())
            approval_budget_context.__exit__(None, None, None)
            reset_usage_attribution(attribution_token)
            reset_usage_sink(usage_token)
            reset_prompt_identity(identity_token)
            reset_request_context(context_tokens)
