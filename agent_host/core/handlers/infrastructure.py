"""Infrastructure IPC handlers (prompt, cancel, confirm, etc.).

Thin handler methods that delegate to RuntimeServices,
PromptOrchestrator, and other services.
"""

from __future__ import annotations

import asyncio
import hashlib
import json
import logging
import math
import os
import re
import time
from collections.abc import Mapping
from typing import Any

from agent_host.core.services.prompt_service import (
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
    _VERBOSITY_LEVEL_BY_NAME,
)
from agent_host.contracts.types.domain import ExecutionMode, MemoryMode
from agent_host.contracts.types.audit import audit_digest
from agent_host.contracts.types.computer_scope import TaskScope
from agent_host.contracts.types.computer_shell import ComputerShellContext
from agent_host.contracts.ports.access import (
    AccessModes, bind_held_edits, bind_workspace, current_workspace, held_edits,
)
from agent_host.contracts.types.agent_environment import AccessMode
from agent_host.contracts.types.ipc_errors import reason_error
from agent_host.contracts.types.runs import MAX_SKILLS, run_id_of
from agent_host.contracts.types.skills import (
    DEFAULT_SKILL_WORKSPACE, SkillContext, SkillMode, bind_skill_context, is_skill_name,
)
from agent_host.contracts.types.task_context import bind_task, reset_task
from agent_host.contracts.ports.computer_checkpoints import ComputerCheckpoints
from agent_host.contracts.ports.spend import SpendGatePort
from agent_host.contracts.ports.owner_auth import (
    OwnerAuthClaim,
    OwnerAuthVerifier,
    verify_asserted_claim,
)
from agent_host.core.services.chat_admission import ChatAdmission
from agent_host.core.services.runtime_services import MODEL_LANE_CAPACITY
from agent_host.core.reliability import (
    TimeoutBudget,
    exempt_from_prompt_timeout,
    run_with_prompt_timeout,
)
from agent_host.observability import (
    reset_request_context,
    set_request_context,
)
from agent_host.redaction import redact_value

logger = logging.getLogger(__name__)

# Tools the app cannot work without. Startup diagnostics fail (and the app refuses
# to start) when one is missing, so every name must match a registered plugin
# (tests/unit/test_core_tools_registered.py checks the real composition).
CORE_TOOLS: tuple[str, ...] = ("files", "browse_web")

# Same rule as RunSpec.workspace_id (contracts/types/runs.py).
_WORKSPACE_ID = re.compile(r"^[A-Za-z0-9][A-Za-z0-9._-]{0,63}$")


def _parse_skill_params(params: Mapping[str, Any]) -> tuple[SkillContext, str | None]:
    """Prompt params ``skill_mode``, ``skills`` and ``workspace_id`` (all optional, strict)."""
    raw_mode = params.get("skill_mode", SkillMode.ASSISTANT.value)
    try:
        mode = SkillMode(raw_mode)
    except ValueError:
        return SkillContext(), (f"Invalid skill_mode: {raw_mode} "
                                "(expected: code, research, assistant)")
    workspace = params.get("workspace_id", DEFAULT_SKILL_WORKSPACE)
    if not isinstance(workspace, str) or not _WORKSPACE_ID.fullmatch(workspace):
        return SkillContext(), "Invalid workspace_id"
    skills = params.get("skills", [])
    if (not isinstance(skills, list) or len(skills) > MAX_SKILLS
            or len(set(map(str, skills))) != len(skills)
            or not all(is_skill_name(name) for name in skills)):
        return SkillContext(), f"Invalid skills: expected up to {MAX_SKILLS} distinct skill names"
    return SkillContext(mode=mode, workspace_id=workspace), None


def _audit_text_fields(
    prefix: str,
    text: object,
    *,
    include_text: bool,
    max_chars: int | None = None,
) -> dict[str, Any]:
    """Audit-safe view of a free-text field (task, output, approval detail).

    With ``audit_include_prompt`` off (the secure default) only a SHA-256 hash
    and the length are recorded; with it on, the (truncated) text is passed
    through the redaction pipeline as well.
    """
    raw = "" if text is None else str(text)
    fields: dict[str, Any] = {
        f"{prefix}_sha256": audit_digest(raw.encode("utf-8", errors="surrogatepass")),
        f"{prefix}_chars": len(raw),
    }
    if include_text:
        fields[prefix] = redact_value(raw if max_chars is None else raw[:max_chars])
    return fields


_LIVE_FREE_TEXT_NEVER_STORED = frozenset({"text"})


def _live_audit_record(record: dict[str, Any], *, include_text: bool) -> tuple[str, dict[str, Any]]:
    """Audit-safe form of a live-session record: ``(event type, data)``.

    Every value under the record's ``"text"`` mapping is free text (typed text,
    commands, intents, screen labels, guard card text, summaries) and is reduced to a
    SHA-256 hash and length unless ``audit_include_prompt`` is on. Typed text itself
    (the ``text`` key) is never stored, even then: it can be a password.
    """
    event = str(record.get("type") or "computer_event")
    data: dict[str, Any] = {k: v for k, v in record.items() if k not in ("type", "text")}
    free = record.get("text")
    if isinstance(free, dict) and free:
        hashed: dict[str, Any] = {}
        for key, value in free.items():
            keep = include_text and key not in _LIVE_FREE_TEXT_NEVER_STORED
            hashed.update(_audit_text_fields(str(key), value, include_text=keep))
        data["text"] = hashed
    return event, data


class InfrastructureHandlers:
    """Infrastructure IPC handlers (prompt, cancel, confirm, etc.).

    Thin handler methods that delegate to RuntimeServices,
    PromptOrchestrator, and other services.
    """

    def __init__(
        self,
        *,
        runtime: Any,               # RuntimeServices
        orchestrator: Any,           # PromptOrchestrator
        tool_executor: Any,          # ToolExecutor
        gemini_client: Any,          # GeminiClient
        audit_logger: Any,           # AuditLogger
        config: Any,                 # Config
        server: Any,                 # IPCServer
        ipc_bridge: Any,             # IPCBridge
        memory_manager: Any,         # MemoryManager
        tools: list,                 # tool schemas
        base_system_instruction: str,
        # Shared mutable state
        active_prompt_tasks: dict,
        cancelled_prompt_requests: set,
        client_prompt_index: dict,
        pending_tool_confirmations: dict,
        pending_screen_captures: dict,
        pending_tool_proxies: dict,
        device_registry: dict,
        # Config values needed by handlers
        db_timeout_seconds: float,
        confirmation_timeout_seconds: float,
        tool_timeout_seconds: float,
        model_timeout_seconds: float,
        deep_think_model_timeout_multiplier: float,
        teacher_model_timeout_multiplier: float,
        continuation_model_timeout_multiplier: float,
        model_timeout_max_seconds: float,
        prompt_timeout_seconds: float,
        prompt_timeout_max_seconds: float,
        # Plan mode state — mutable dict shared by reference
        plan_mode_nlp_state: dict,  # {"ready": bool, "error": str|None}
        # Injected path normalizer (avoids core→adapter import)
        normalize_path_fn: Any = None,
        computer_checkpoints: ComputerCheckpoints | None = None,
        # Owner-approval answers (T0), shared by reference with IPCApprovalPort.
        approval_responses: dict[str, tuple[str, bool]] | None = None,
        owner_auth: OwnerAuthVerifier | None = None,
        # Session 3: the daily spend cap (None: no cap).
        spend_gate: SpendGatePort | None = None,
        # Phase 2 receipts: every prompt is a task with a sealed receipt (None: not wired).
        task_journal: Any = None,
        # The background preload task — set after construction
    ):
        self._task_journal = task_journal
        self._spend_gate = spend_gate
        self._approval_responses = approval_responses
        self._owner_auth = owner_auth
        self._runtime = runtime
        self._orchestrator = orchestrator
        self._tool_executor = tool_executor
        self._gemini_client = gemini_client
        self._audit_logger = audit_logger
        self._config = config
        self._server = server
        self._ipc_bridge = ipc_bridge
        self._memory_manager = memory_manager
        self._computer_checkpoints = computer_checkpoints
        self._tools = tools
        self._base_system_instruction = base_system_instruction

        # Shared mutable state (by reference)
        self._active_prompt_tasks = active_prompt_tasks
        # A task cancelled before its coroutine enters cannot run the
        # orchestrator's cancellation handler. The host owns that terminal reply.
        self._started_prompt_tasks: set[asyncio.Task[Any]] = set()
        self._prompt_admissions: dict[str, int] = {}
        # Parallel chats: one prompt per chat, the owner's chats on the runs' governor.
        self._chat_admission = ChatAdmission()
        self._preparing_prompts: dict[str, tuple[str, asyncio.Task[Any]]] = {}
        self._cancelled_prompt_requests = cancelled_prompt_requests
        self._client_prompt_index = client_prompt_index
        self._pending_tool_confirmations = pending_tool_confirmations
        self._pending_screen_captures = pending_screen_captures
        self._pending_tool_proxies = pending_tool_proxies
        self._device_registry = device_registry

        # Config values
        self._db_timeout_seconds = db_timeout_seconds
        self._confirmation_timeout_seconds = confirmation_timeout_seconds
        self._tool_timeout_seconds = tool_timeout_seconds
        self._model_timeout_seconds = model_timeout_seconds
        self._deep_think_model_timeout_multiplier = deep_think_model_timeout_multiplier
        self._teacher_model_timeout_multiplier = teacher_model_timeout_multiplier
        self._continuation_model_timeout_multiplier = continuation_model_timeout_multiplier
        self._model_timeout_max_seconds = model_timeout_max_seconds
        self._prompt_timeout_seconds = prompt_timeout_seconds
        self._prompt_timeout_max_seconds = prompt_timeout_max_seconds

        # Plan mode state
        self._plan_mode_nlp_state = plan_mode_nlp_state
        # Injected path normalizer (avoids core→adapter import)
        self._normalize_path = normalize_path_fn
        # Will be set after construction via set_nlp_preload_task()
        self._plan_mode_nlp_preload_task: asyncio.Task[None] | None = None

        # Live computer-use session state. Only one session may drive the machine
        # at a time — there is exactly one mouse.
        self._computer_session_active: bool = False
        self._computer_live: Any = None          # LiveSession while one runs
        self._computer_pending: Any = None       # its PendingOps (op_id → reply)
        self._computer_live_policy: Any = None   # SessionPolicy override (tests)
        self._computer_guard_timeout_s: float | None = None  # guard timer override (tests)
        # S7: the chat shell's sandbox + model-text redactor for computer use's run_shell
        # (set by the composition root once the shell tool is wired; None: run_shell is
        # refused by the app and any output is withheld from the model).
        self._computer_shell: ComputerShellContext | None = None
        self._computer_access: AccessModes | None = None
        # Guard-card ids (in _pending_tool_confirmations) owned by the running
        # session, so stop/disconnect can deny them immediately, and the scope each
        # tool.confirm answered with.
        self._computer_approval_ids: set[str] = set()
        self._computer_guard_scopes: dict[str, str] = {}
        # Set when the ACTIVE session is stopped (kill switch / computer.stop /
        # disconnect); closes the race with an approval about to register.
        self._computer_stop_requested: bool = False
        self._computer_client_address: str | None = None
        # Background computer.start sessions → owning client address.
        self._computer_start_tasks: dict[asyncio.Task[Any], str] = {}

    # Every prompt in flight, chats and runs: what the model lane can stream at once.
    MAX_ACTIVE_PROMPTS = MODEL_LANE_CAPACITY

    @property
    def chat_admission(self) -> ChatAdmission:
        return self._chat_admission

    # A follow-up sent right after an answer waits for the previous prompt to finish up
    # (saving its turn, closing its request), however long that takes on a busy Mac: once its
    # answer went out it can't answer again, so the wait is never a race. Only a tail still
    # running after this long is treated as wedged and the follow-up refused.
    CHAT_HANDOFF_DEADLINE_S = 120.0
    CHAT_STILL_ANSWERING = "This chat is still answering. Wait for it, stop it, or correct it."
    CHAT_STILL_SAVING = "This chat is still saving its last answer. Try again in a moment."

    async def _await_chat_handoff(self, session_id: str, request_id: str) -> str | None:
        """None once the chat's previous prompt let go and this one holds the chat; else the
        refusal's words. Only a previous prompt still answering refuses at once. One that sent
        its answer, or whose task already ended, only finishes up and releases the chat (from
        its task's done-callback): wait for that release. Stop on this follow-up (a preparing
        prompt) cancels only this wait."""
        holder = self._chat_admission.holder(session_id)
        if holder is None or holder == request_id:
            claimed = self._chat_admission.claim_session(session_id, request_id)
            return None if claimed else self.CHAT_STILL_ANSWERING
        if self._holder_still_answering(session_id, holder):
            return self.CHAT_STILL_ANSWERING  # two prompts racing in one chat: refuse at once
        released = await self._chat_admission.wait_released(
            session_id, holder, self.CHAT_HANDOFF_DEADLINE_S)
        if self._chat_admission.claim_session(session_id, request_id):
            return None
        return self.CHAT_STILL_ANSWERING if released else self.CHAT_STILL_SAVING

    def _holder_still_answering(self, session_id: str, holder: str) -> bool:
        """The chat's prompt has sent no answer and is still preparing (no task bound yet) or
        running. Once its task ends only its done-callbacks remain, one of which lets go."""
        if self._ipc_bridge_finished(holder):
            return False
        task = self._chat_admission.holder_task(session_id)
        return task is None or not task.done()

    def _ipc_bridge_finished(self, request_id: str) -> bool:
        """The request already sent its answer (result or error) and only finishes up."""
        finished = getattr(self._ipc_bridge, "terminal_sent", None)
        return bool(finished(request_id)) if callable(finished) else False

    def _release_prompt_admission(self, address: str, *, owner: bool = False,
                                  session: tuple[str, str] | None = None) -> None:
        remaining = self._prompt_admissions.get(address, 0) - 1
        if remaining > 0:
            self._prompt_admissions[address] = remaining
        else:
            self._prompt_admissions.pop(address, None)
        if session is not None:
            self._chat_admission.release_session(*session)
        if owner:
            self._chat_admission.release_owner()

    def set_nlp_preload_task(self, task: asyncio.Task[None] | None) -> None:
        """Set the NLP preload task reference (created after handler construction)."""
        self._plan_mode_nlp_preload_task = task

    def set_computer_shell(self, context: ComputerShellContext | None) -> None:
        """S7: the chat shell's sandbox and model-text redactor, for computer use's
        ``run_shell`` (set by the composition root once the shell tool is wired)."""
        self._computer_shell = context

    def set_computer_access(self, modes: AccessModes | None) -> None:
        """Agent environment E2: the owner's access modes, so a computer-use session follows
        the mode of the workspace its chat is bound to (set by the composition root)."""
        self._computer_access = modes

    def _computer_access_mode(self) -> Any:
        """The mode lookup for this session: the chat's workspace, read again before every
        act (a tightened mode applies at once). Unbound or unchosen: None, today's rules."""
        workspace = current_workspace()
        access = self._computer_access

        def mode() -> AccessMode | None:
            if access is None or workspace is None:
                return None
            try:
                return access.mode_for(workspace)
            except Exception:  # noqa: BLE001 - an unreadable mode store is the strictest
                return AccessMode.READ_ONLY
        return mode

    # ------------------------------------------------------------------
    # handle_prompt
    # ------------------------------------------------------------------

    async def handle_prompt(self, request: Any, client: Any) -> None:
        """Handle prompt requests from the SwiftUI frontend."""
        from agent_host.contracts.types.ipc_messages import ErrorMessage

        correlation_id = self._runtime.extract_correlation_id(request)
        request_id = request.id
        context_tokens = set_request_context(
            correlation_id=correlation_id,
            request_id=request_id,
            method=request.method,
        )
        admitted = False
        transferred = False
        claimed_session: tuple[str, str] | None = None
        preparing_task = asyncio.current_task()
        try:
            if (request_id in self._preparing_prompts
                    or (request_id in self._active_prompt_tasks
                        and not self._active_prompt_tasks[request_id].done())):
                await client.send(ErrorMessage.invalid_request(
                    request_id, "A request with this id is already in progress").to_bytes())
                return
            # Agent runs (core/runs) are admitted by the RunManager's governor: they count
            # toward the global cap but never against the owner's own chat prompts.
            run_admitted = getattr(client, "run_admitted", False) is True
            # Host-only (a RunClient property from the run's spec): never from params.
            held_run = run_admitted and getattr(client, "held_edits", False) is True
            # Session 3's daily cap refuses the owner's new chat prompts here; a run instead
            # waits on the owner through the run manager's spend gate ("Daily limit reached").
            spend = (self._spend_gate.check()
                     if self._spend_gate is not None and not run_admitted else None)
            if spend is not None and not spend.allowed:
                limit = spend.status.limit_usd or 0.0
                await client.send(reason_error(
                    request_id, "spend_limit_reached",
                    f"Today's spend limit (${limit:.2f}) is reached. Raise it to continue.",
                    extra={"spent_usd": round(spend.status.spent_usd, 6),
                           "limit_usd": round(limit, 6)}).to_bytes())
                return
            admission_key = f"{client.address}#runs" if run_admitted else client.address
            count = self._prompt_admissions.get(admission_key, 0)
            # The owner's chats are admitted on the runs' governor (owner reserve included).
            if (sum(self._prompt_admissions.values()) >= self.MAX_ACTIVE_PROMPTS
                    or (not run_admitted and not self._chat_admission.admit_owner())):
                await client.send(reason_error(request_id, "busy",
                                               "Too many active prompts; retry later.").to_bytes())
                return
            # Claim before the first await, including preparation and DB work.
            self._prompt_admissions[admission_key] = count + 1
            admitted = True
            if preparing_task is not None:
                self._preparing_prompts[request_id] = (client.address, preparing_task)
            prompt_raw = request.params.get("prompt")
            model = request.params.get("model")
            raw_session_id = request.params.get("session_id")
            session_id_provided = "session_id" in request.params
            memory_mode_provided = "memory_mode" in request.params
            execution_mode_provided = "execution_mode" in request.params
            verbosity_provided = "verbosity" in request.params
            presentation_style_provided = "presentation_style" in request.params
            stream_animation_style_provided = "stream_animation" in request.params
            deep_think_provided = "deep_think" in request.params
            browse_profile_provided = "browse_profile" in request.params
            input_paths_raw = request.params.get("input_paths")

            if not isinstance(prompt_raw, str) or not prompt_raw.strip():
                error = ErrorMessage.invalid_request(
                    request_id,
                    "Missing 'prompt' parameter (must be a non-empty string)",
                )
                await client.send(error.to_bytes())
                return
            prompt = prompt_raw

            if session_id_provided:
                if not isinstance(raw_session_id, str) or not raw_session_id.strip():
                    await client.send(
                        ErrorMessage.invalid_request(request_id, "Invalid session_id").to_bytes()
                    )
                    return
                session_id = _normalize_session_id(raw_session_id, fallback="")
                if not session_id:
                    await client.send(
                        ErrorMessage.invalid_request(request_id, "Invalid session_id").to_bytes()
                    )
                    return
                # One prompt per chat at a time, claimed before the first await. A prompt
                # sent right after the last answer waits for that prompt to finish saving its
                # turn (so its context includes it); a chat still answering refuses.
                if not self._chat_admission.claim_session(session_id, str(request_id)):
                    busy_words = await self._await_chat_handoff(session_id, str(request_id))
                    if busy_words is not None:
                        await client.send(reason_error(request_id, "chat_busy", busy_words).to_bytes())
                        return
                claimed_session = (session_id, str(request_id))
                existing_session = await self._runtime.run_blocking_with_timeout(
                    label="db.get_session",
                    timeout_seconds=self._db_timeout_seconds,
                    func=self._memory_manager.get_session,
                    args=(session_id,),
                    request_id=request_id,
                    method=request.method,
                )
                if existing_session is None:
                    await client.send(
                        ErrorMessage.invalid_request(
                            request_id,
                            f"Unknown session_id: {session_id}",
                        ).to_bytes()
                    )
                    return
            else:
                logger.warning(
                    "Prompt request missing session_id from client %s (request_id=%s)",
                    client.address,
                    request_id,
                )
                await client.send(
                    ErrorMessage.invalid_request(
                        request_id,
                        "Missing required 'session_id' parameter. "
                        "Create a session via 'session.create' first.",
                    ).to_bytes()
                )
                return

            if memory_mode_provided:
                parsed_mode = _parse_memory_mode_strict(request.params.get("memory_mode"))
                if parsed_mode is None:
                    await client.send(
                        ErrorMessage.invalid_request(
                            request_id,
                            f"Invalid memory_mode: {request.params.get('memory_mode')}",
                        ).to_bytes()
                    )
                    return
                memory_mode = parsed_mode
            elif existing_session is not None:
                # Respect persisted session mode unless request explicitly overrides it.
                memory_mode = existing_session.memory_mode
            else:
                memory_mode = MemoryMode.ON

            if verbosity_provided:
                verbosity_level = _parse_verbosity_level_strict(request.params.get("verbosity"))
                if verbosity_level is None:
                    await client.send(
                        ErrorMessage.invalid_request(
                            request_id,
                            (
                                f"Invalid verbosity: {request.params.get('verbosity')} "
                                "(expected: low, medium, high, extra_high)"
                            ),
                        ).to_bytes()
                    )
                    return
            else:
                verbosity_level = _VERBOSITY_LEVEL_BY_NAME["medium"]

            if execution_mode_provided:
                execution_mode = _parse_execution_mode_strict(request.params.get("execution_mode"))
                if execution_mode is None:
                    await client.send(
                        ErrorMessage.invalid_request(
                            request_id,
                            (
                                f"Invalid execution_mode: {request.params.get('execution_mode')} "
                                "(expected: direct, plan, teacher)"
                            ),
                        ).to_bytes()
                    )
                    return
            else:
                execution_mode = ExecutionMode.DIRECT

            plan_mode_nlp_ready = self._plan_mode_nlp_state.get("ready", False)
            plan_mode_nlp_error = self._plan_mode_nlp_state.get("error")
            plan_mode_nlp_preload_task = self._plan_mode_nlp_preload_task

            if execution_mode == ExecutionMode.PLAN and not plan_mode_nlp_ready:
                if plan_mode_nlp_preload_task is not None and not plan_mode_nlp_preload_task.done():
                    try:
                        await asyncio.wait_for(
                            asyncio.shield(plan_mode_nlp_preload_task),
                            timeout=8.0,
                        )
                    except asyncio.TimeoutError:
                        await client.send(
                            ErrorMessage.invalid_request(
                                request_id,
                                "Plan mode is unavailable: NLP classifier is still initializing.",
                            ).to_bytes()
                        )
                        return
                # Re-read after potential wait
                plan_mode_nlp_ready = self._plan_mode_nlp_state.get("ready", False)
                plan_mode_nlp_error = self._plan_mode_nlp_state.get("error")
                if not plan_mode_nlp_ready:
                    reason = plan_mode_nlp_error or "plan clarification classifier failed to initialize"
                    await client.send(
                        ErrorMessage.invalid_request(
                            request_id,
                            (
                                "Plan mode is unavailable because NLP classifier startup failed: "
                                f"{reason}"
                            ),
                        ).to_bytes()
                    )
                    return

            if presentation_style_provided:
                presentation_style = _parse_presentation_style_strict(
                    request.params.get("presentation_style")
                )
                if presentation_style is None:
                    await client.send(
                        ErrorMessage.invalid_request(
                            request_id,
                            (
                                f"Invalid presentation_style: {request.params.get('presentation_style')} "
                                "(expected: readable_pro, glass_editorial, dense_technical)"
                            ),
                        ).to_bytes()
                    )
                    return
            else:
                presentation_style = "readable_pro"

            if stream_animation_style_provided:
                stream_animation_style = _parse_stream_animation_style_strict(
                    request.params.get("stream_animation")
                )
                if stream_animation_style is None:
                    await client.send(
                        ErrorMessage.invalid_request(
                            request_id,
                            (
                                f"Invalid stream_animation: {request.params.get('stream_animation')} "
                                "(expected: wave_reveal, typewriter_luxe, minimal_motion)"
                            ),
                        ).to_bytes()
                    )
                    return
            else:
                stream_animation_style = "wave_reveal"

            if deep_think_provided:
                deep_think = _parse_deep_think_flag_strict(request.params.get("deep_think"))
                if deep_think is None:
                    await client.send(
                        ErrorMessage.invalid_request(
                            request_id,
                            "Invalid deep_think: expected boolean true or false",
                        ).to_bytes()
                    )
                    return
            else:
                deep_think = False

            # Skills (Session 2): the chat's skill mode pill, attached skills, workspace.
            skill_context, skill_error = _parse_skill_params(request.params)
            if skill_error is not None:
                await client.send(ErrorMessage.invalid_request(request_id, skill_error).to_bytes())
                return
            # Access modes (Session 5, E2): a prompt or run that names its workspace runs bound
            # to it, so the owner's mode there applies; one that names none stays unbound.
            access_workspace = (skill_context.workspace_id
                                if "workspace_id" in request.params else None)

            if browse_profile_provided:
                browse_profile = _parse_browse_profile_strict(request.params.get("browse_profile"))
                if browse_profile is None:
                    await client.send(
                        ErrorMessage.invalid_request(
                            request_id,
                            (
                                f"Invalid browse_profile: {request.params.get('browse_profile')} "
                                "(expected: strict, standard, flexible)"
                            ),
                        ).to_bytes()
                    )
                    return
            else:
                browse_profile = "standard"

            if deep_think:
                requested_model = model if isinstance(model, str) and model.strip() else self._config.model_name
                if not _model_supports_native_deep_think(requested_model):
                    await client.send(
                        ErrorMessage.invalid_request(
                            request_id,
                            (
                                "Deep-think mode requires a reasoning-enabled model with native "
                                f"thinking controls (got '{requested_model}'). "
                                "Use Gemini 3 or Gemini 2.5."
                            ),
                        ).to_bytes()
                    )
                    return

            input_paths: list[str] = []
            if input_paths_raw is not None:
                if not isinstance(input_paths_raw, list):
                    await client.send(
                        ErrorMessage.invalid_request(
                            request_id,
                            "Invalid input_paths: expected array of path strings",
                        ).to_bytes()
                    )
                    return
                if len(input_paths_raw) > 100:
                    await client.send(
                        ErrorMessage.invalid_request(
                            request_id,
                            "Too many input_paths: maximum is 100",
                        ).to_bytes()
                    )
                    return
                seen_paths: set[str] = set()
                for idx, raw_path in enumerate(input_paths_raw):
                    if not isinstance(raw_path, str) or not raw_path.strip():
                        await client.send(
                            ErrorMessage.invalid_request(
                                request_id,
                                f"Invalid input_paths[{idx}] (must be non-empty string)",
                            ).to_bytes()
                        )
                        return
                    _path_result = self._normalize_path(
                        raw_path,
                        allowed_roots=list(self._config.allowed_roots),
                        must_exist=True,
                    )
                    if not _path_result.is_ok:
                        err = _path_result.error
                        refusal = ErrorMessage.invalid_request(
                            request_id, f"Invalid input_paths[{idx}]: {err.message}",
                        )
                        if err.context.get("reason") == "blocked_path":
                            refusal = reason_error(
                                request_id, "blocked_path", refusal.error["message"],
                                extra={"index": idx, "blocked": err.context["blocked"]},
                            )
                        await client.send(refusal.to_bytes())
                        return
                    normalized = _path_result.unwrap()
                    normalized_str = str(normalized)
                    if normalized_str in seen_paths:
                        continue
                    seen_paths.add(normalized_str)
                    input_paths.append(normalized_str)

            effective_model_timeout = _resolve_model_timeout_seconds(
                base_timeout_seconds=self._model_timeout_seconds,
                deep_think=deep_think,
                execution_mode=execution_mode,
                is_continuation=True,
                deep_think_multiplier=self._deep_think_model_timeout_multiplier,
                teacher_multiplier=self._teacher_model_timeout_multiplier,
                continuation_multiplier=self._continuation_model_timeout_multiplier,
                max_timeout_seconds=self._model_timeout_max_seconds,
            )
            effective_prompt_timeout_seconds = _resolve_prompt_timeout_seconds(
                base_timeout_seconds=self._prompt_timeout_seconds,
                model_timeout_seconds=effective_model_timeout,
                tool_timeout_seconds=self._tool_timeout_seconds,
                deep_think=deep_think,
                execution_mode=execution_mode,
                max_timeout_seconds=self._prompt_timeout_max_seconds,
            )
            timeout_budget = TimeoutBudget(
                request_id=request_id,
                prompt_timeout_seconds=effective_prompt_timeout_seconds,
                model_timeout_seconds=effective_model_timeout,
                tool_timeout_seconds=self._tool_timeout_seconds,
                db_timeout_seconds=self._db_timeout_seconds,
                confirmation_timeout_seconds=self._confirmation_timeout_seconds,
            )

            # Reject duplicate in-flight request ids to avoid ambiguous cancellation/routing.
            if request_id in self._active_prompt_tasks and not self._active_prompt_tasks[request_id].done():
                await client.send(
                    ErrorMessage.invalid_request(
                        request_id, "A request with this id is already in progress"
                    ).to_bytes()
                )
                return

            # Stop/disconnect can win during DB/NLP preparation. Even a
            # dependency that suppressed cancellation cannot start tools later.
            if (preparing_task is None or preparing_task.cancelling()
                    or self._preparing_prompts.get(request_id) != (client.address, preparing_task)):
                return
            task_start_gate = asyncio.Event()
            orchestrator = self._orchestrator
            ipc_bridge = self._ipc_bridge

            async def _run_prompt_with_timeout() -> None:
                # Prevent a startup race where the task runs before it is indexed
                # as in-flight for request-scoped status/result routing.
                await task_start_gate.wait()
                task_ctx: Any = None
                task_token: Any = None
                task_ending: Any = "completed"
                running = asyncio.current_task()
                if running is not None:
                    self._started_prompt_tasks.add(running)
                try:
                    registration = getattr(self._runtime, "wait_prompt_registration", None)
                    if callable(registration):
                        try:
                            await registration(request_id)
                        except Exception as exc:
                            logger.warning("Prompt registration failed (%s)", type(exc).__name__,
                                           extra={"request_id": request_id})
                            await ipc_bridge.send_request_error(
                                client=client, request_id=request_id,
                                code=ErrorMessage.INTERNAL_ERROR,
                                message="The request could not start. Please try again.",
                                data={"reason": "request_setup_failed", "phase": "registration"},
                            )
                            return
                    # Ruling 112: a computer-use session inside this prompt is exempt.
                    bind_skill_context(skill_context)  # this prompt task's own context
                    if access_workspace is not None:
                        bind_workspace(access_workspace)  # likewise, for the access mode
                    if held_run:
                        bind_held_edits()  # a best-of-N variant edits only its own copy
                    journal = self._task_journal
                    if journal is not None:
                        # Synchronous: nothing between here and the try below can be interrupted.
                        task_ctx = journal.begin(
                            request_id=request_id, session_id=session_id, client=client,
                            prompt=prompt, mode=execution_mode.value, deep_think=deep_think)
                        task_token = bind_task(task_ctx)
                    await run_with_prompt_timeout(
                        orchestrator.process_prompt(
                            request,
                            client,
                            prompt,
                            model,
                            session_id,
                            memory_mode,
                            execution_mode,
                            input_paths,
                            verbosity_level,
                            presentation_style,
                            stream_animation_style,
                            browse_profile,
                            deep_think,
                            correlation_id,
                        ),
                        timeout_budget.prompt_timeout_seconds,
                    )
                except asyncio.TimeoutError:
                    task_ending = "timed_out"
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
                    if self._task_journal is not None and task_ctx is not None:
                        task_ending = self._task_journal.stop_reason(task_ctx.task_id)
                    raise
                finally:
                    if task_token is not None:
                        reset_task(task_token)
                    if self._task_journal is not None and task_ctx is not None:
                        # The receipt's end is saved even when this prompt was cancelled.
                        await asyncio.shield(self._task_journal.finish(task_ctx.task_id, ending=task_ending))
                    # Retire counters only after the orchestrator (including its
                    # cancellation terminal sends) and host timeout error finish.
                    # Alternate bridge implementations may omit this extension.
                    release = getattr(ipc_bridge, "release_request_state", None)
                    if callable(release):
                        await release(request_id)

            task = asyncio.create_task(_run_prompt_with_timeout())
            if claimed_session is not None:
                self._chat_admission.bind_task(*claimed_session, task)
            self._runtime.track_prompt_task(
                request_id,
                client,
                task,
                session_id=session_id,
                method=request.method,
                prompt_hash=("" if memory_mode == MemoryMode.OFF
                             else hashlib.sha256(prompt.encode("utf-8")).hexdigest()),
                correlation_id=correlation_id,
            )
            task.add_done_callback(self._started_prompt_tasks.discard)
            # A pre-entry cancelled task never executes its coroutine finally.
            # The done callback owns admission through actual final cleanup.
            owner_slot, session_claim = not run_admitted, claimed_session
            task.add_done_callback(lambda _: self._release_prompt_admission(
                admission_key, owner=owner_slot, session=session_claim))
            transferred = True
            self._preparing_prompts.pop(request_id, None)
            task_start_gate.set()
        finally:
            if self._preparing_prompts.get(request_id) == (client.address, preparing_task):
                self._preparing_prompts.pop(request_id, None)
            if admitted and not transferred:
                self._release_prompt_admission(admission_key, owner=not run_admitted,
                                               session=claimed_session)
            reset_request_context(context_tokens)

    # ------------------------------------------------------------------
    # handle_cancel
    # ------------------------------------------------------------------

    async def handle_cancel(self, request: Any, client: Any) -> None:
        """Handle cancel requests from the SwiftUI frontend."""
        from agent_host.contracts.types.ipc_messages import ErrorMessage, StatusUpdate, ResultMessage

        target_request_id = request.params.get("request_id")
        cancelled_request_ids: list[str] = []
        unstarted_request_ids: list[str] = []

        preparations = getattr(self, "_preparing_prompts", {})

        def _cancel_request(request_id: str) -> None:
            preparation = preparations.get(request_id)
            if preparation is not None and preparation[0] == client.address:
                # Keep the ID reserved until preparation finishes, including a
                # dependency suppressing cancellation. Task cancellation marks the
                # first Stop synchronously, preventing duplicate terminal replies.
                task = preparation[1]
                if not task.done() and not task.cancelling():
                    task.cancel()
                    cancelled_request_ids.append(request_id)
                    unstarted_request_ids.append(request_id)
                return
            task = self._active_prompt_tasks.get(request_id)
            if task and not task.done():
                if self._task_journal is not None:
                    self._task_journal.note_stop_requested(request_id, "owner")
                self._runtime._mark_cancelled(request_id)
                pending_confirmation = self._pending_tool_confirmations.pop(request_id, None)
                if pending_confirmation is not None:
                    _, pending_future = pending_confirmation
                    if not pending_future.done():
                        pending_future.set_result(False)
                pending_capture = self._pending_screen_captures.pop(request_id, None)
                if pending_capture is not None:
                    _, capture_future = pending_capture
                    if not capture_future.done():
                        capture_future.set_result(None)
                if task not in self._started_prompt_tasks:
                    unstarted_request_ids.append(request_id)
                task.cancel()
                cancelled_request_ids.append(request_id)

        owned_requests = set(self._client_prompt_index.get(client.address, set()))
        owned_requests.update(request_id for request_id, (owner, _) in preparations.items()
                              if owner == client.address)
        if isinstance(target_request_id, str) and target_request_id:
            if target_request_id not in owned_requests:
                await client.send(
                    ErrorMessage.invalid_request(
                        request.id,
                        "Request is not active for this client",
                    ).to_bytes()
                )
                await client.send(StatusUpdate.complete(request.id).to_bytes())
                return
            _cancel_request(target_request_id)
        else:
            # "Cancel everything" is the chat's Stop: agent runs stop only through run.stop.
            for request_id in owned_requests:
                if run_id_of(request_id) is None:
                    _cancel_request(request_id)

        if not cancelled_request_ids:
            await client.send(
                ErrorMessage.invalid_request(request.id, "No active request to cancel").to_bytes()
            )
            await client.send(StatusUpdate.complete(request.id).to_bytes())
            return

        # No task body/finally block runs when cancellation wins before startup.
        # These ids were checked against this client's owned request index above;
        # the handler sends the existing terminal triplet on their behalf. Started
        # prompts continue to report cancellation from the orchestrator, once only.
        for request_id in unstarted_request_ids:
            await self._ipc_bridge.send_request_error(
                client=client, request_id=request_id, code=-32800,
                message="Request cancelled by user",
            )
            release = getattr(self._ipc_bridge, "release_request_state", None)
            if callable(release):
                await release(request_id)

        result = ResultMessage.create(
            request.id,
            f"Cancellation requested for {len(cancelled_request_ids)} active request(s).",
        )
        await client.send(result.to_bytes())
        await client.send(StatusUpdate.complete(request.id).to_bytes())

    # ------------------------------------------------------------------
    # handle_tool_confirm
    # ------------------------------------------------------------------

    def _verify_owner_auth(self, method: str, params: Mapping[str, object],
                           connection_id: str) -> bool:
        claim = OwnerAuthClaim.from_params(connection_id, params)
        verifier = self.__dict__.get("_owner_auth")
        if verifier is None:
            # Legacy __new__ test fixtures retain T0 semantics; main always injects.
            return verify_asserted_claim(claim.asserted).verified
        try:
            return verifier.verify(method, params, claim).verified is True
        except Exception:
            # Exception text/trace may carry a claim or signature. Never log it.
            logger.warning("Owner auth verifier failed for %s", method)
            return False

    async def handle_tool_confirm(self, request: Any, client: Any) -> None:
        """Handle explicit confirmation/denial for pending destructive tool execution."""
        from agent_host.contracts.types.ipc_messages import ErrorMessage, StatusUpdate, ResultMessage

        target_request_id = request.params.get("request_id")
        approved_value = request.params.get("approved")
        if not isinstance(target_request_id, str) or not target_request_id:
            await client.send(
                ErrorMessage.invalid_request(request.id, "Missing request_id").to_bytes()
            )
            await client.send(StatusUpdate.complete(request.id).to_bytes())
            return
        if not isinstance(approved_value, bool):
            await client.send(
                ErrorMessage.invalid_request(request.id, "Missing approved boolean").to_bytes()
            )
            await client.send(StatusUpdate.complete(request.id).to_bytes())
            return

        pending = self._pending_tool_confirmations.get(target_request_id)
        if (target_request_id.startswith("approval-")
                and (pending is None or (pending[0] == client.address and pending[1].done()))):
            await client.send(ErrorMessage.create(
                request.id, -32010, "Approval has expired", data={"reason": "expired"},
            ).to_bytes())
            await client.send(StatusUpdate.complete(request.id).to_bytes())
            return
        if pending is None:
            await client.send(
                ErrorMessage.invalid_request(
                    request.id,
                    f"No pending confirmation for request: {target_request_id}",
                ).to_bytes()
            )
            await client.send(StatusUpdate.complete(request.id).to_bytes())
            return

        owner_client_id, pending_future = pending
        if owner_client_id != client.address:
            await client.send(
                ErrorMessage.invalid_request(
                    request.id,
                    "Confirmation must be sent by the same client that initiated the request",
                ).to_bytes()
            )
            await client.send(StatusUpdate.complete(request.id).to_bytes())
            return
        if (target_request_id.startswith("approval-")
                and getattr(pending_future, "approval_expired", False) is True):
            await client.send(ErrorMessage.create(
                request.id, -32010, "Approval has expired", data={"reason": "expired"},
            ).to_bytes())
            await client.send(StatusUpdate.complete(request.id).to_bytes())
            return
        guard_scopes: dict[str, str] = getattr(self, "_computer_guard_scopes", {})
        if target_request_id in guard_scopes:
            # A guard card (protocol C9): scope "once" (default) or "task".
            scope = request.params.get("scope", "once")
            if scope not in ("once", "task"):
                await client.send(
                    ErrorMessage.invalid_request(
                        request.id, "scope must be 'once' or 'task'"
                    ).to_bytes()
                )
                await client.send(StatusUpdate.complete(request.id).to_bytes())
                return

        approval_responses: dict[str, tuple[str, bool]] | None = getattr(
            self, "_approval_responses", None
        )
        if approval_responses is not None and target_request_id.startswith("approval-"):
            # Owner approval (T0): the richer answer travels beside the yes/no.
            decision = request.params.get("decision", "once" if approved_value else "deny")
            owner_authenticated = self._verify_owner_auth(
                "tool.confirm", request.params, str(client.address),
            )
            if (target_request_id.startswith("approval-")
                    and getattr(pending_future, "approval_expired", False) is True):
                await client.send(ErrorMessage.create(
                    request.id, -32010, "Approval has expired", data={"reason": "expired"},
                ).to_bytes())
                await client.send(StatusUpdate.complete(request.id).to_bytes())
                return
            if decision not in ("once", "always", "deny"):
                await client.send(
                    ErrorMessage.invalid_request(
                        request.id, "decision must be 'once', 'always' or 'deny'"
                    ).to_bytes()
                )
                await client.send(StatusUpdate.complete(request.id).to_bytes())
                return
            if not pending_future.done():
                approval_responses[target_request_id] = (str(decision), owner_authenticated)

        if not pending_future.done():
            if target_request_id in guard_scopes:
                guard_scopes[target_request_id] = str(
                    request.params.get("scope", "once")
                )
            pending_future.set_result(approved_value)

        acknowledgement = ResultMessage.create(
            request.id,
            (
                f"Confirmation {'approved' if approved_value else 'denied'} "
                f"for request {target_request_id}."
            ),
        )
        await client.send(acknowledgement.to_bytes())
        await client.send(StatusUpdate.complete(request.id).to_bytes())

    # ------------------------------------------------------------------
    # handle_screen_capture
    # ------------------------------------------------------------------

    async def handle_screen_capture(self, request: Any, client: Any) -> None:
        """Handle screen capture response from the frontend."""
        from agent_host.contracts.types.ipc_messages import ErrorMessage, StatusUpdate, ResultMessage

        target_request_id = request.params.get("request_id")
        if not isinstance(target_request_id, str) or not target_request_id:
            await client.send(
                ErrorMessage.invalid_request(request.id, "Missing request_id").to_bytes()
            )
            await client.send(StatusUpdate.complete(request.id).to_bytes())
            return

        pending = self._pending_screen_captures.get(target_request_id)
        if pending is None:
            await client.send(
                ErrorMessage.invalid_request(
                    request.id,
                    f"No pending screen capture for request: {target_request_id}",
                ).to_bytes()
            )
            await client.send(StatusUpdate.complete(request.id).to_bytes())
            return

        owner_client_id, capture_future = pending
        if owner_client_id != client.address:
            await client.send(
                ErrorMessage.invalid_request(
                    request.id,
                    "Capture response must come from the requesting client",
                ).to_bytes()
            )
            await client.send(StatusUpdate.complete(request.id).to_bytes())
            return

        if not capture_future.done():
            capture_future.set_result({
                "image_data": request.params.get("image_data") or "",
                "ocr_text": request.params.get("ocr_text") or "",
                "width": request.params.get("width") or 0,
                "height": request.params.get("height") or 0,
                "error": request.params.get("error") or "",
            })

        acknowledgement = ResultMessage.create(
            request.id, "Screen capture received."
        )
        await client.send(acknowledgement.to_bytes())
        await client.send(StatusUpdate.complete(request.id).to_bytes())

    # ------------------------------------------------------------------
    # computer.* handlers — the live computer-use session (docs/computer-use-live-protocol.md)
    # ------------------------------------------------------------------

    # request senders (lifecycle events to the app)
    async def _computer_send(
        self,
        client,
        action: str,
        request_id: str,
        payload: dict,
        *,
        require_in_flight: bool = True,
    ) -> bool:
        """Send a ``computer``-domain lifecycle event; return whether the IPC
        bridge delivered it.

        ``request_id`` must be an id the IPC bridge knows (the in-flight prompt
        request, or an RPC id with ``require_in_flight=False``). Per-operation
        correlation ids ride in ``payload["op_id"]``. Using the per-op id as the
        envelope id would silently drop the send (the bridge gates unknown ids when
        ``require_in_flight`` is set).
        """
        from agent_host.contracts.types.ipc_messages import SystemMessage

        delivered = await self._ipc_bridge.send_request_message(
            client=client,
            request_id=request_id,
            payload=SystemMessage.lifecycle_event(
                request_id, domain="computer", action=action, payload=payload
            ).to_bytes(),
            require_in_flight=require_in_flight,
        )
        return delivered is not False

    async def _computer_audit(self, record: dict) -> None:
        """``Auditor`` for the live session: free text is hashed, screenshots never kept."""
        event, data = _live_audit_record(record, include_text=self._audit_include_prompt())
        await self._runtime.run_blocking_with_timeout(
            label="db.computer_audit", timeout_seconds=self._db_timeout_seconds,
            func=self._audit_logger.log_event, args=(event, data),
            request_id=str(getattr(self, "_computer_request_id", "computer")),
            method="computer.audit",
        )

    def _computer_owner_error(self, client: Any) -> str | None:
        """Why ``client`` may not drive the running session (``None`` if it may)."""
        if self._computer_live is None:
            return "No computer-use session is running"
        if getattr(client, "address", None) != self._computer_client_address:
            return "Only the client that started the session can control it"
        return None

    async def _computer_reply_error(self, request: Any, client: Any, message: str) -> None:
        from agent_host.contracts.types.ipc_messages import ErrorMessage, StatusUpdate

        await client.send(ErrorMessage.invalid_request(request.id, message).to_bytes())
        await client.send(StatusUpdate.complete(request.id).to_bytes())

    async def _computer_app_reply(self, request: Any, client: Any, kind: str) -> None:
        """``computer.screen_state`` / ``computer.act_result``: hand the reply to the
        waiting op, or drop it (late / unknown op id) with an audit note (Ruling 47)."""
        from agent_host.contracts.types.ipc_messages import ResultMessage

        params = request.params if isinstance(request.params, dict) else {}
        op_id = params.get("op_id")
        pending = self._computer_pending
        owner_ok = (
            self._computer_session_active
            and getattr(client, "address", None) == self._computer_client_address
        )
        if pending is None or not owner_ok:
            # Not the session's app: dropped, with no audit row it could fill.
            logger.debug("computer-use: dropped a %s reply from a non-owner client", kind)
            await client.send(ResultMessage.create(request.id, "ok").to_bytes())
            return
        reason = pending.resolve(op_id, kind, dict(params))
        if reason is not None:
            try:
                self._audit_logger.log_event(
                    "computer_late_reply",
                    {"kind": kind, "op_id": str(op_id)[:64], "reason": reason},
                )
            except Exception as exc:  # the drop stands even if the note can't be written
                logger.warning("computer-use: late-reply audit failed: %s", exc)
        await client.send(ResultMessage.create(request.id, "ok").to_bytes())

    async def handle_computer_screen_state(self, request, client) -> None:
        await self._computer_app_reply(request, client, "perceive")

    async def handle_computer_act_result(self, request, client) -> None:
        await self._computer_app_reply(request, client, "act")

    async def handle_computer_control(self, request, client) -> None:
        """``computer.control{action, mode?}`` from the session's own client."""
        from agent_host.contracts.types.ipc_messages import ResultMessage

        params = request.params if isinstance(request.params, dict) else {}
        action = params.get("action")
        if (
            action == "stop"
            and self._computer_session_active
            and getattr(client, "address", None) == self._computer_client_address
        ):
            # Works in every phase, including the catalog warm-up (no session object yet).
            self._stop_computer_use()
            await client.send(ResultMessage.create(request.id, "ok").to_bytes())
            return
        error = self._computer_owner_error(client)
        if error is not None:
            await self._computer_reply_error(request, client, error)
            return
        controls = self._computer_live.controls
        handlers = {
            "pause": controls.pause,
            "resume": controls.resume,
            "undo": controls.undo,
            "take_over": controls.take_over,
            "hand_back": controls.hand_back,
            "step_go": controls.step_go,
            "step_skip": controls.step_skip,
        }
        if action == "stop":
            self._stop_computer_use()
        elif action == "set_mode":
            try:
                controls.set_mode(str(params.get("mode", "")))
            except ValueError as exc:
                await self._computer_reply_error(request, client, str(exc))
                return
        elif action in handlers:
            handlers[action]()
        else:
            await self._computer_reply_error(
                request, client, f"Unknown computer.control action: {str(action)[:40]!r}"
            )
            return
        await client.send(ResultMessage.create(request.id, "ok").to_bytes())

    async def handle_computer_feedback(self, request, client) -> None:
        """Owner-bound, acknowledged correction lifecycle; no action authority added."""
        from agent_host.contracts.types.ipc_messages import ResultMessage

        error = self._computer_owner_error(client)
        if error is not None:
            await self._computer_reply_error(request, client, error)
            return
        params = request.params if isinstance(request.params, dict) else {}
        try:
            if any(not isinstance(params.get(key), str) for key in ("phase", "feedback_id")):
                raise ValueError("Correction phase and ID must be strings")
            if any(params.get(key) is not None and not isinstance(params[key], str)
                   for key in ("text", "ask_id")):
                raise ValueError("Correction text and question ID must be strings")
            status = self._computer_live.feedback(
                params["phase"], params["feedback_id"], text=params.get("text"),
                ask_id=params.get("ask_id"),
            )
        except ValueError as exc:
            await self._computer_reply_error(request, client, str(exc))
            return
        await client.send(ResultMessage.create(request.id, status).to_bytes())

    def steer_live_computer(self, text: str) -> bool:
        """An agent run's typed note to the live computer-use session (run.steer)."""
        if self._computer_live is None:
            return False
        self._computer_live.controls.steer("type", text=text)
        return True

    async def handle_computer_steer(self, request, client) -> None:
        """``computer.steer{kind, text?, point?, element_id?, ask_id?}`` → the session.

        An ``ask_id`` that is not the open question is dropped by the session
        (Ruling 44 / 59).
        """
        from agent_host.contracts.types.ipc_messages import ResultMessage

        error = self._computer_owner_error(client)
        if error is not None:
            await self._computer_reply_error(request, client, error)
            return
        params = request.params if isinstance(request.params, dict) else {}
        try:
            self._computer_live.controls.steer(
                str(params.get("kind", "")),
                text=params.get("text") if isinstance(params.get("text"), str) else None,
                point=params.get("point"),
                element_id=params.get("element_id"),
                ask_id=params.get("ask_id") if isinstance(params.get("ask_id"), str) else None,
            )
        except ValueError as exc:
            await self._computer_reply_error(request, client, str(exc))
            return
        except Exception as exc:  # a steer must never take the IPC handler down
            logger.warning("computer-use: steer failed: %s", exc, exc_info=True)
            await self._computer_reply_error(request, client, "The steer could not be applied")
            return
        await client.send(ResultMessage.create(request.id, "ok").to_bytes())

    def _computer_register_guard(self, guard_id: str, future: Any) -> bool:
        """Register a guard card so ``tool.confirm`` can answer it. After a stop the card
        is denied at once and never shown (returns False)."""
        if self._computer_stop_requested or not self._computer_session_active:
            if not future.done():
                future.set_result(False)
            return False
        # Owner = the session's client; stop / disconnect deny it like any approval.
        self._pending_tool_confirmations[guard_id] = (self._computer_client_address, future)
        self._computer_approval_ids.add(guard_id)
        self._computer_guard_scopes[guard_id] = "once"
        return True

    def _computer_unregister_guard(self, guard_id: str) -> None:
        self._pending_tool_confirmations.pop(guard_id, None)
        self._computer_approval_ids.discard(guard_id)
        self._computer_guard_scopes.pop(guard_id, None)

    async def run_computer_session(
        self,
        *,
        task: str,
        client: Any,
        envelope_request_id: str,
        require_in_flight: bool = True,
        model: str | None = None,
        scope: dict[str, Any] | None = None,
        save_progress: bool = False,
        resume_id: str | None = None,
        deep_think: bool = False,
    ) -> dict[str, Any]:
        """Run one live computer-use session to completion; return the REAL outcome.

        Single entry point for the orchestrator's ``computer_use`` interception
        (launched only AFTER the owner approved the task) and the ``computer.start`` RPC.
        The session runs on exactly ``model``, the owner's selection (else the app's
        configured model), never a substitute: a model that can't do computer use is
        refused here, before anything reaches the app. ``deep_think`` is the chat's
        deep-think toggle; it sets how long the model thinks per step (off = quick).

        Messages to the app (``perceive``, ``act``, ``ui``) stream under
        ``envelope_request_id``; replies arrive through ``computer.screen_state`` /
        ``computer.act_result``, owner input through ``computer.control`` /
        ``computer.steer`` / ``tool.confirm`` (guard cards).
        """
        # Ruling 112: the session has its own limits (agent time only, owner time
        # excluded); it never counts toward the enclosing prompt's timeout.
        with exempt_from_prompt_timeout():
            return await self._run_computer_session(
                task=task, client=client, envelope_request_id=envelope_request_id,
                require_in_flight=require_in_flight, model=model,
                scope=scope, save_progress=save_progress, resume_id=resume_id,
                deep_think=deep_think,
            )

    async def _run_computer_session(
        self,
        *,
        task: str,
        client: Any,
        envelope_request_id: str,
        require_in_flight: bool = True,
        model: str | None = None,
        scope: dict[str, Any] | None = None,
        save_progress: bool = False,
        resume_id: str | None = None,
        deep_think: bool = False,
    ) -> dict[str, Any]:
        from agent_host.computer_use.guard import Guard
        from agent_host.computer_use.live_ipc import (
            GUARD_TIMEOUT_S,
            IPCActuator,
            IPCGuardPrompt,
            IPCScreenSource,
            IPCUiSink,
            Outbox,
            PendingOps,
        )
        from agent_host.computer_use.live_session import LiveSession
        from agent_host.computer_use.reasoner import Reasoner, UnsupportedModelError
        from agent_host.computer_use.types import SessionPolicy
        from agent_host.contracts.types.ipc_messages import SystemMessage

        if held_edits():   # a best-of-N variant never drives the Mac (the orchestrator refuses first)
            return await self._computer_refused(client, envelope_request_id, require_in_flight,
                                               "A Best-of-N version can't use the computer")
        approved_scope = TaskScope.from_mapping(scope)
        if (save_progress and self._computer_checkpoints is None) or (resume_id and not save_progress):
            return await self._computer_refused(client, envelope_request_id, require_in_flight,
                                               "Encrypted progress storage is unavailable or unapproved")
        policy = self._computer_live_policy or SessionPolicy.from_environment()
        if self._computer_session_active:
            busy = (
                # Ruling 85: a stopped session still holds the slot while its last act
                # returns from the app.
                "The previous action is still finishing — try again in a moment"
                if self._computer_stop_requested
                else "A computer-use session is already running; only one may drive the "
                "machine."
            )
            return await self._computer_refused(
                client, envelope_request_id, require_in_flight, busy
            )
        # Claim the one slot BEFORE the first await: a second start, or a kill switch,
        # arriving during the catalog warm-up must see this session.
        self._computer_session_active = True
        self._computer_stop_requested = False
        self._computer_client_address = getattr(client, "address", None)
        started = False
        try:
            session_model = (model or getattr(self._config, "model_name", None) or "").strip()
            # Ruling 23: warm the model catalog off the event loop, then check capability.
            list_models = getattr(self._gemini_client, "list_models", None)
            if callable(list_models):
                try:
                    await asyncio.to_thread(list_models)
                except Exception as exc:  # unknown ⇒ "unverified"; the first call names it
                    logger.warning("computer-use: could not refresh the model catalog: %s", exc)
            if self._computer_stop_requested:
                return await self._computer_refused(
                    client, envelope_request_id, require_in_flight, "Stopped by the owner"
                )
            try:
                reasoner = Reasoner(self._gemini_client, session_model, deep_think=deep_think)
            except UnsupportedModelError as exc:
                return await self._computer_refused(
                    client, envelope_request_id, require_in_flight, str(exc)
                )
            logger.info("computer_use session model: %s", session_model)

            include_text = self._audit_include_prompt()
            # Audit-before-execute: no audit record, no session (an error propagates).
            self._audit_logger.log_event(
                "computer_session",
                {"phase": "start", "model": session_model,
                 **_audit_text_fields("task", task, include_text=include_text)},
            )
            started = True
        finally:
            if not started:
                self._computer_session_active = False
                self._computer_client_address = None

        def ui_not_keeping_up() -> None:
            live = self._computer_live
            if live is not None:
                live.abort("The app's screen is not keeping up; the session was stopped")
            # The same brake as an owner stop: nothing queued may reach the app any more.
            self._stop_computer_use()

        def session_is_live() -> bool:
            live = self._computer_live
            stopped = live is not None and live.controls.stopped
            return not (self._computer_stop_requested or stopped)

        # The outbox drains in its own task. Bind its sender here, while this is
        # still the owning prompt task; direct sends from the worker fail the
        # bridge's current-task check even when the app is connected.
        send_message = self._ipc_bridge.bind_request_sender(
            client=client, request_id=envelope_request_id,
            require_in_flight=require_in_flight,
        )

        async def send_event(action: str, payload: dict[str, Any]) -> bool:
            return await send_message(SystemMessage.lifecycle_event(
                envelope_request_id, domain="computer", action=action, payload=payload,
            ).to_bytes())

        outbox = Outbox(
            send_event,
            # After a stop nothing queued for the app (perceive/act/card) is delivered.
            is_live=session_is_live,
            on_overflow=ui_not_keeping_up,
        )
        pending = PendingOps()
        ui_sink = IPCUiSink(outbox)
        shell_context = (
            self._computer_shell.for_capabilities(self._runtime.client_capabilities_for(client.address))
            if self._computer_shell is not None else None
        )
        session = LiveSession(
            reasoner,
            IPCScreenSource(outbox, pending),
            IPCActuator(
                outbox, pending, act_timeout_s=policy.act_timeout_s,
                shell_act_timeout_s=policy.shell_act_timeout_s,
                shell_sandbox=(
                    shell_context.sandbox_payload()
                    if shell_context is not None else None
                ),
            ),
            ui_sink,
            Guard(),
            IPCGuardPrompt(
                outbox,
                register=self._computer_register_guard,
                unregister=self._computer_unregister_guard,
                scope_of=lambda guard_id: self._computer_guard_scopes.get(guard_id, "once"),
                timeout_s=self._computer_guard_timeout_s or GUARD_TIMEOUT_S,
            ),
            self._computer_audit,
            policy,
            scope=approved_scope,
            checkpoints=self._computer_checkpoints if save_progress else None,
            resume_id=resume_id,
            shell_context=shell_context,
            access_mode=self._computer_access_mode(),
        )
        self._computer_live = session
        self._computer_pending = pending
        if self._computer_stop_requested:  # a stop raced the session start
            session.controls.stop()

        outcome: dict[str, Any] = {"ok": False, "output": "", "steps": 0}
        try:
            result = await session.run(task)
            outcome = {
                "ok": result.ok,
                "output": result.summary if result.ok else result.error,
                "steps": result.steps,
                "verified": result.verified,
                "evidence": result.evidence,
                "checkpoint_id": result.checkpoint_id,
            }
        except Exception as exc:  # session bugs must not kill the prompt turn
            logger.error("computer-use session crashed: %s", exc)
            outcome = {"ok": False, "output": f"computer-use session failed: {exc}", "steps": 0}
        finally:
            # Release the slot first: a stop frees the machine at once, whatever the
            # transport is doing.
            self._computer_session_active = False
            self._computer_live = None
            self._computer_pending = None
            self._computer_client_address = None
            pending.fail_all("the computer-use session ended")
            self._deny_session_approvals()
            ui_sink.flush_final_state()  # the app always learns the session stopped
            try:
                await asyncio.wait_for(outbox.aclose(), timeout=1.0)
            except Exception as exc:  # best effort: the outcome stands
                logger.debug("computer-use: outbox close failed: %s", exc)
                outbox.abort()  # never leave the drain worker stuck on a hung send
            self._audit_logger.log_event(
                "computer_session",
                {
                    "phase": "end",
                    "ok": outcome["ok"],
                    "steps": outcome["steps"],
                    **_audit_text_fields(
                        "output", outcome["output"], include_text=include_text, max_chars=500),
                },
            )
        return outcome

    async def _computer_refused(
        self, client: Any, envelope_request_id: str, require_in_flight: bool, message: str
    ) -> dict[str, Any]:
        """A session that never started. On the ``computer.start`` path nobody else
        relays the outcome, so the app is told (``ui.error`` then ``ui.state stopped``)."""
        if not require_in_flight:
            for payload in (
                {"kind": "error", "text": message},
                {"kind": "state", "state": "stopped", "mode": "auto"},
            ):
                await self._computer_send(
                    client, "ui", envelope_request_id, payload, require_in_flight=False
                )
        return {"ok": False, "output": message, "steps": 0}

    def _audit_include_prompt(self) -> bool:
        return bool(getattr(self._config, "audit_include_prompt", False))

    def _deny_session_approvals(self) -> int:
        """Resolve every pending guard card of the session as DENIED and drop it."""
        denied = 0
        for approval_id in list(self._computer_approval_ids):
            self._computer_approval_ids.discard(approval_id)
            self._computer_guard_scopes.pop(approval_id, None)
            pending = self._pending_tool_confirmations.pop(approval_id, None)
            if pending is None:
                continue
            _, future = pending
            if not future.done():
                future.set_result(False)
                denied += 1
        return denied

    def _deny_task_approvals(self, client_address: str | None = None) -> int:
        """Deny the orchestrator's pending ``computer_use`` task approval(s)."""
        deny = getattr(self._orchestrator, "deny_pending_computer_use_approvals", None)
        if not callable(deny):
            return 0
        try:
            return int(deny(client_address=client_address))
        except Exception as exc:  # never let a brake path raise
            logger.warning("denying computer_use task approvals failed: %s", exc)
            return 0

    def _stop_computer_use(
        self, *, client_address: str | None = None, disconnected: bool = False
    ) -> None:
        """The brake: stop the active session and resolve every pending computer-use
        approval as DENIED right away. An act already in flight is allowed to return
        (the app finishes it); on a disconnect nothing can answer, so open operations
        fail at once instead of waiting for their timeouts."""
        if self._computer_session_active:
            self._computer_stop_requested = True
        session = self._computer_live
        if session is not None:
            session.controls.stop()
        if disconnected and self._computer_pending is not None:
            self._computer_pending.fail_all("the app disconnected")
        self._deny_session_approvals()
        self._deny_task_approvals(client_address)

    async def handle_computer_start(self, request, client) -> None:
        """User-initiated session from the app (no model in the loop to
        approve, so starting it IS the user's task approval). Guard cards still
        apply inside the session.

        Runs as a background task: the IPC server awaits each handler before
        reading the client's next message, so an inline session could never
        receive this client's replies, ``tool.confirm`` or ``computer.control``.
        """
        from agent_host.contracts.types.ipc_messages import ResultMessage

        task = request.params.get("task", "")
        raw_model = request.params.get("model")
        selected_model = raw_model.strip() if isinstance(raw_model, str) and raw_model.strip() else None
        await client.send(ResultMessage.create(request.id, "started").to_bytes())
        session_task = asyncio.create_task(self.run_computer_session(
            task=task,
            client=client,
            envelope_request_id=str(request.id),
            require_in_flight=False,
            model=selected_model,
        ))
        self._computer_start_tasks[session_task] = str(getattr(client, "address", ""))
        session_task.add_done_callback(self._on_computer_start_task_done)

    def _on_computer_start_task_done(self, task: asyncio.Task[Any]) -> None:
        self._computer_start_tasks.pop(task, None)
        if task.cancelled():
            return
        exc = task.exception()
        if exc is not None:
            logger.error("computer.start session failed: %s", exc)

    async def handle_computer_stop(self, request, client) -> None:
        """The kill switch (⌘⌥Esc): stop and deny everything, from any state."""
        from agent_host.contracts.types.ipc_messages import ResultMessage

        self._stop_computer_use()
        await client.send(ResultMessage.create(request.id, "stopped").to_bytes())

    # ------------------------------------------------------------------
    # handle_device_register
    # ------------------------------------------------------------------

    async def handle_device_register(self, request: Any, client: Any) -> None:
        """Register the connected device manifest for capability-aware tool routing."""
        from agent_host.contracts.types.ipc_messages import ErrorMessage, StatusUpdate, ResultMessage

        device_id = request.params.get("device_id")
        platform = request.params.get("platform")
        device_name = request.params.get("device_name")
        app_version = request.params.get("app_version")
        raw_capabilities = request.params.get("capabilities", [])

        if not isinstance(device_id, str) or not device_id.strip():
            await client.send(
                ErrorMessage.invalid_request(request.id, "device_id is required").to_bytes()
            )
            await client.send(StatusUpdate.complete(request.id).to_bytes())
            return
        if not isinstance(platform, str) or not platform.strip():
            await client.send(
                ErrorMessage.invalid_request(request.id, "platform is required").to_bytes()
            )
            await client.send(StatusUpdate.complete(request.id).to_bytes())
            return
        if not isinstance(device_name, str) or not device_name.strip():
            await client.send(
                ErrorMessage.invalid_request(request.id, "device_name is required").to_bytes()
            )
            await client.send(StatusUpdate.complete(request.id).to_bytes())
            return
        if not isinstance(app_version, str) or not app_version.strip():
            await client.send(
                ErrorMessage.invalid_request(request.id, "app_version is required").to_bytes()
            )
            await client.send(StatusUpdate.complete(request.id).to_bytes())
            return
        if not isinstance(raw_capabilities, list):
            await client.send(
                ErrorMessage.invalid_request(request.id, "capabilities must be a list").to_bytes()
            )
            await client.send(StatusUpdate.complete(request.id).to_bytes())
            return

        capabilities = sorted(
            {
                capability.strip()
                for capability in raw_capabilities
                if isinstance(capability, str) and capability.strip()
            }
        )
        raw_supported_tools = request.params.get("supported_tools", [])
        supported_tools = sorted(
            {
                t.strip()
                for t in (raw_supported_tools if isinstance(raw_supported_tools, list) else [])
                if isinstance(t, str) and t.strip()
            }
        )
        payload = {
            "device_id": device_id.strip(),
            "platform": platform.strip(),
            "device_name": device_name.strip(),
            "app_version": app_version.strip(),
            "capabilities": capabilities,
            "supported_tools": supported_tools,
            "registered_at": time.time(),
        }
        self._device_registry[client.address] = payload
        await client.send(
            ResultMessage.create(request.id, json.dumps(payload)).to_bytes()
        )
        await client.send(StatusUpdate.complete(request.id).to_bytes())

    # ------------------------------------------------------------------
    # handle_ping
    # ------------------------------------------------------------------

    async def handle_ping(self, request: Any, client: Any) -> None:
        """Handles ping requests for health check."""
        from agent_host.contracts.types.ipc_messages import ResultMessage

        result = ResultMessage.create(request.id, "pong")
        await client.send(result.to_bytes())

    # ------------------------------------------------------------------
    # handle_system_diagnostics
    # ------------------------------------------------------------------

    async def handle_system_diagnostics(self, request: Any, client: Any) -> None:
        """Handles comprehensive end-to-end system diagnostics checks."""
        from agent_host.contracts.types.ipc_messages import ResultMessage

        diagnostics: dict[str, Any] = {
            "status": "ok",
            "api_key_valid": False,
            "db_connected": False,
            "tools_ready": False,
            "errors": []
        }

        # 1. Check API Key
        api_key = os.environ.get("GEMINI_API_KEY", "").strip() or os.environ.get("GOOGLE_API_KEY", "").strip()
        if api_key and len(api_key) > 10:
            diagnostics["api_key_valid"] = True
        else:
            diagnostics["status"] = "error"
            diagnostics["errors"].append("GEMINI_API_KEY or GOOGLE_API_KEY environment variable is missing or invalid.")

        # 2. Check Database Connection
        try:
            if self._memory_manager is not None:
                await asyncio.to_thread(self._memory_manager.list_sessions, limit=1)
                diagnostics["db_connected"] = True
            else:
                diagnostics["status"] = "error"
                diagnostics["errors"].append("MemoryManager is not initialized.")
        except Exception as e:
            diagnostics["status"] = "error"
            diagnostics["errors"].append(f"Database connection failed: {e}")

        # 3. Check Tools Readiness
        try:
            registered_tools = self._tool_executor.list_plugins()
            missing_tools = [t for t in CORE_TOOLS if t not in registered_tools]
            if not missing_tools:
                diagnostics["tools_ready"] = True
            else:
                diagnostics["status"] = "error"
                diagnostics["errors"].append(f"Core tools missing: {', '.join(missing_tools)}")
        except Exception as e:
            diagnostics["status"] = "error"
            diagnostics["errors"].append(f"Tool registry check failed: {e}")

        # Per-plugin health status
        try:
            plugin_health = self._tool_executor.get_health_status()
            diagnostics["plugin_health"] = plugin_health
        except Exception as exc:
            diagnostics["plugin_health_error"] = str(exc)

        result = ResultMessage.create(request.id, json.dumps(diagnostics))
        await client.send(result.to_bytes())

    # ------------------------------------------------------------------
    # handle_tool_execute_response
    # ------------------------------------------------------------------

    @staticmethod
    def _sanitize_proxy_result(obj: Any) -> Any:
        """Recursively sanitize proxy result to ensure JSON-serializable values."""
        if obj is None:
            return ""
        if isinstance(obj, bool):
            return obj
        if isinstance(obj, (int, float)):
            if isinstance(obj, float) and (math.isnan(obj) or math.isinf(obj)):
                return 0
            return obj
        if isinstance(obj, str):
            return obj
        if isinstance(obj, dict):
            return {str(k): InfrastructureHandlers._sanitize_proxy_result(v) for k, v in obj.items()}
        if isinstance(obj, (list, tuple)):
            return [InfrastructureHandlers._sanitize_proxy_result(item) for item in obj]
        # Fallback: convert to string
        return str(obj)

    async def handle_tool_execute_response(self, request: Any, client: Any) -> None:
        """Handle tool execution result proxied back from the mobile device."""
        from agent_host.contracts.types.ipc_messages import ErrorMessage, StatusUpdate, ResultMessage

        proxy_key = request.params.get("proxy_key", "")
        result = request.params.get("result", {})
        if not isinstance(proxy_key, str) or not proxy_key.strip():
            await client.send(
                ErrorMessage.invalid_request(request.id, "proxy_key is required").to_bytes()
            )
            await client.send(StatusUpdate.complete(request.id).to_bytes())
            return

        pending = self._pending_tool_proxies.pop(proxy_key, None)
        if pending is None:
            logger.warning("No pending tool proxy for key: %s", proxy_key)
            await client.send(StatusUpdate.complete(request.id).to_bytes())
            return

        owner_addr, proxy_future = pending
        if owner_addr != client.address:
            logger.warning(
                "Tool proxy response from wrong client: expected %s, got %s",
                owner_addr, client.address,
            )
            # Re-insert so the correct client can still resolve it
            self._pending_tool_proxies[proxy_key] = pending
            await client.send(StatusUpdate.complete(request.id).to_bytes())
            return

        if not proxy_future.done():
            # Normalize result to match ToolExecutor output format
            if not isinstance(result, dict):
                result = {"status": "failed", "error": "Invalid result from device"}
            # Sanitize the result to remove non-JSON-serializable values
            result = self._sanitize_proxy_result(result)
            tool_name = proxy_key.split(":")[1] if ":" in proxy_key else "unknown"
            try:
                _payload_size = len(json.dumps(result, default=str))
                logger.info("Proxy result payload size: %d bytes for %s", _payload_size, proxy_key)
            except Exception:
                pass
            proxy_future.set_result({
                "tool": tool_name,
                "ok": result.get("status") == "success",
                "timestamp": time.time(),
                "started_at": time.time(),
                "finished_at": time.time(),
                "latency_ms": 0,
                "output": result,
            })
            logger.info("Resolved tool proxy %s ok=%s", proxy_key, result.get("status") == "success")

        await client.send(
            ResultMessage.create(request.id, "Tool execution result received.").to_bytes()
        )
        await client.send(StatusUpdate.complete(request.id).to_bytes())

    # ------------------------------------------------------------------
    # handle_client_disconnect
    # ------------------------------------------------------------------

    async def handle_client_disconnect(self, disconnected_client: Any) -> None:
        address = disconnected_client.address
        # Computer-use brake first: the only client that could approve or see
        # this session's prompts is gone, so deny everything it owned now.
        if self._computer_session_active and self._computer_client_address == address:
            self._stop_computer_use(client_address=address, disconnected=True)
        else:
            self._deny_task_approvals(address)
        preparations = getattr(self, "_preparing_prompts", {})
        preparation_tasks = []
        for request_id, (owner, task) in list(preparations.items()):
            if owner == address:
                preparations.pop(request_id, None)
                task.cancel()
                preparation_tasks.append(task)
        session_tasks = [task for task, owner in self._computer_start_tasks.items()
                         if owner == address]
        for session_task in session_tasks:
            if not session_task.done():
                session_task.cancel()
        if self._task_journal is not None:
            for owned in set(self._client_prompt_index.get(address, set())):
                self._task_journal.note_stop_requested(owned, "disconnected")
        cancelled = self._runtime.cancel_requests_for_client(address)
        # Standalone reverse operations may not belong to a prompt task. Settle
        # only this connection's futures before awaiting any task cleanup.
        for table, denied_value in (
            (self._pending_tool_confirmations, False),
            (self._pending_screen_captures, None),
        ):
            for key, (owner, future) in list(table.items()):
                if owner == address:
                    table.pop(key, None)
                    if not future.done():
                        future.set_result(denied_value)
        for key, (owner, future) in list(self._pending_tool_proxies.items()):
            if owner == address:
                self._pending_tool_proxies.pop(key, None)
                if not future.done():
                    future.cancel()
        self._device_registry.pop(disconnected_client.address, None)
        if session_tasks or preparation_tasks:
            await asyncio.gather(*session_tasks, *preparation_tasks, return_exceptions=True)
        for session_task in session_tasks:
            self._computer_start_tasks.pop(session_task, None)
        if cancelled > 0:
            logger.info(
                "Cancelled %s in-flight request(s) after client disconnect: %s",
                cancelled,
                disconnected_client.address,
            )
