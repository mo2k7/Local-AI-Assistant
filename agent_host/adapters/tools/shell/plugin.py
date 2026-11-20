"""The ``shell`` tool: run a terminal command in the Mac app's sandboxed shell (S4a).

The model is an untrusted principal. For every ``run`` this plugin:

1. normalises the command exactly like the allow store (ASCII whitespace stripped) and
   from then on only ever shows and executes that text (Ruling 8);
2. classifies it (S1, as-is) against the chat's current directory; a refusal ends here;
3. adds what the classifier can't know: programs resolving into writable folders through
   the session PATH (Ruling 58), the ``.git`` paths a repo-creating git command writes
   (Rulings 48/57), ``open`` (LaunchServices, Ruling 27), sudo's exact argv (Ruling 47)
   and long timeouts;
4. in Plan Mode allows only read-only, confident commands that need no card;
5. decides the owner approval: none for read-only + confident; none for an exact
   allow-store hit unless the command uses sudo, ``open``, writes outside the allowed
   folders (or a ``.git`` / ``.git/config`` path), runs a program from the owner's
   folders, runs longer than 120 s or in the background; otherwise an inline approval
   card (Touch ID for sudo and outside writes, which are never "always allowed");
6. audits the decision (command SHA-256, never the text; no record, no run), sends
   ``shell.run`` to the app, waits for ``shell.done``, and audits the end (exit code,
   duration; never output);
7. returns ``{exit_code, duration_ms, cwd, output, timed_out, stopped}`` to the model.
   ``output`` is built only from ``shell.done.output``, the app's one redaction pass over
   the raw output (Ruling 62h), never from the streamed drawer chunks: filtered
   (Ruling 59), stripped of control sequences and redacted again (Rulings 62h/62i), and
   capped at 30,000 characters. Without a valid ``shell.done.output`` the model gets a fixed message and
   the exit status, never the stream.

Wire contract: docs/shell-protocol.md.
"""

from __future__ import annotations

import time
import asyncio
import contextlib
import dataclasses
import importlib
import logging
import os
import re
import shlex
import signal as _signal
from collections import OrderedDict
from collections.abc import Awaitable, Callable, Mapping, Sequence
from dataclasses import dataclass, field
from pathlib import Path
from typing import Any, cast, get_args
from urllib.parse import urlsplit

from agent_host.adapters.tools.shell.allow_store import _normalize
from agent_host.contracts.types.receipts import CommandDecision, CommandEntry, CommandStatus, CommandUpdate
from agent_host.contracts.types.audit import audit_digest
from agent_host.adapters.tools.shell.classifier import (
    NETWORK_CARD_TEXT,
    CommandAssessment,
    classify,
    infer_network_hosts,
)
from agent_host.adapters.tools.shell.command_text import (
    command_text_problem,
    normalise_newlines,
)
from agent_host.adapters.tools.shell.command_parts import (
    leaves_background_processes,
    opens_app,
    program_candidates,
    GitConfigRun,
    GitCreation,
    git_config_run,
    path_folder_grant,
    git_creation,
    repo_creation_writes,
    simple_commands,
    sudo_argv,
)
from agent_host.adapters.tools.shell import jobs as job_logs
from agent_host.adapters.tools.shell.output import DEFAULT_OUTPUT_LIMIT, cap_output, select_for_model
from agent_host.adapters.tools.shell.program_paths import programs_from_writable_dirs
from agent_host.adapters.tools.shell.redact import redact
from agent_host.adapters.tools.shell.result_parsers import parse_tool_output
from agent_host.adapters.tools.shell.bridge import BridgeService
from agent_host.adapters.tools.shell.egress_proxy import EgressProxy, ProxyHandle
from agent_host.adapters.tools.shell.vm_egress import (
    TaskHostMemory, VmEgressPolicy, VmEgressProxy,
)
from agent_host.adapters.tools.shell.lander import (
    CHANGED_AFTER_REVIEW, Lander, LandingReport, LandingUndo,
)
from agent_host.adapters.tools.shell.workspaces import (
    WorkspaceRegistry, journal_entries, landing_event, landing_text,
)
from agent_host.adapters.tools.shell.session_client import (
    DISCONNECTED_TEXT,
    MAX_JOBS_PER_SESSION,
    CollectedOutput,
    RunOutcome,
    ShellSession,
    ShellSessionClient,
    new_run_id,
)
from agent_host.contracts.ports.roots import BlockedSet
from agent_host.contracts.types.approval import ApprovalRequest, PermissionClass
from agent_host.contracts.types.computer_shell import (
    INSTALL_PROTECTION_UNAVAILABLE, SHELL_INSTALL_PROTECTION,
)
from agent_host.contracts.types.domain import ExecutionMode
from agent_host.contracts.types.errors import AgentError, ErrorCode
from agent_host.contracts.types.result import Failure, Result, Success
from agent_host.contracts.types.task_context import current_task
from agent_host.contracts.ports.held_edits import held_workspace_id
from agent_host.contracts.types.runs import run_id_of
from agent_host.contracts.ports.access import (
    GENERAL_WORKSPACE_ID, AccessModes, current_workspace, folder_mode, inside_any, held_edits,
)
from agent_host.contracts.types.agent_environment import AccessMode, HarmGuard
from agent_host.core.access_policy import classify_command_harm
from agent_host.core.mac_bridge import DynamicMacCall, TicketBook

logger = logging.getLogger(__name__)

TOOL_NAME = "shell"
# device.register capabilities the app reports (S4b).
CAP_SHELL = "shell"
CAP_SUDO_TOUCH_ID = "shell.sudo_touch_id"
#: The app keeps the sandbox's writes to a run's `write_roots` (a project's own folders).
CAP_WRITE_ROOTS = "shell.write_roots.v1"
# The app's one-time setup sheet triggers on exactly this text (SudoTouchIDSetup.swift).
SUDO_SETUP_REASON = "Touch ID for sudo is not set up"
DEFAULT_TIMEOUT_S = 120
MAX_TIMEOUT_S = 1800
CARD_FREE_TIMEOUT_S = 120
MODEL_OUTPUT_LIMIT = DEFAULT_OUTPUT_LIMIT  # 30,000 characters
WRITABLE_PROGRAM_REASON = "runs a program from your folders"
UNKNOWN_PATH_REASON = "can't confirm which program runs (the shell's PATH is unknown)"
GIT_SENSITIVE_FILTER = "git_sensitive"

SUDO_SETUP_TEXT = (
    f"{SUDO_SETUP_REASON} on this Mac, so sudo commands can't run. The owner can enable it "
    "once by adding the line `auth       sufficient     pam_tid.so` to "
    "/etc/pam.d/sudo_local (the app shows how; it never edits /etc itself). Do not retry "
    "sudo until then; tell the owner what you need root for."
)
ADMIN_COMMAND_REASON = (
    "Runs as administrator outside the shell sandbox. Can change the agent's code, "
    "environment and stored data."
)
PLAN_MODE_TEXT = (
    "Plan Mode runs only read-only shell commands that need no approval. This command "
    "can't run here ({why}). Switch to Direct mode to run it."
)
NO_ENGINE_TEXT = (
    "This app can't run shell commands (its shell engine isn't available). The owner "
    "may need to update the app."
)
AUDIT_FAILED_TEXT = (
    "The command was not run: the audit log couldn't be written, and nothing runs "
    "without its audit record. Tell the owner."
)
APP_TEXT_LIMIT = 2_000
CARD_PATH_LIMIT = 12
OPEN_REASON = "opens apps or files (LaunchServices is allowed for this run)"
BACKGROUND_GRANT_REFUSAL = (
    "Commands that write outside the allowed folders or create a repository can't run in the "
    "background (Ruling 77f). Run it in the foreground, or keep the background job inside the "
    "allowed folders."
)
BACKGROUND_REASON = "keeps running in the background until stopped or the chat ends"
#: Ruling 82b: a foreground run whose list backgrounds a process (`cmd &`, nohup, setsid,
#: disown) without a later `wait`: what it leaves running is killed when it ends.
BACKGROUND_IDIOM_TEXT = ("Background processes are killed when the command ends; "
                         "use background: true.")
NO_OUTPUT_TEXT = "The app didn't return this command's output."
DENIED_TEXT = ("The owner denied running this command, so nothing ran. Don't retry it; "
               "adapt your plan or tell the owner what you couldn't do.")
#: Ruling 82d: the card went unanswered (the approval port's "timeout").
APPROVAL_TIMEOUT_TEXT = ("The owner didn't answer in time; the command didn't run. "
                         "Ask again only if it's still needed.")
#: Ruling 82d addendum: the card couldn't be shown (the approval port's "undelivered").
APPROVAL_UNDELIVERED_TEXT = ("The approval couldn't be shown (the app isn't connected); "
                             "the command didn't run.")
#: Ruling 76c: the owner already denied this exact command during this prompt.
STICKY_DENY_TEXT = ("The owner already denied this exact command during this request, so it "
                    "was not run and no new approval was asked. Don't retry it; adapt your plan "
                    "or tell the owner what you couldn't do.")
#: Ruling 82e: elevated runs (network, outside writes, open) start from a clean
#: environment (Ruling 28): the session's exported variables and virtualenv don't apply.
CLEAN_ENV_NOTE = ("This command ran in a clean environment (network, outside-write and open "
                  "runs do): exported variables and an activated virtualenv don't apply. Set "
                  "them inline, e.g. `source .venv/bin/activate && pip install …` or "
                  "`FOO=1 cmd`.")
_VAR_USE = re.compile(r"\$\{?([A-Za-z_][A-Za-z0-9_]*)")
#: Ruling 82f: a background run with no live job when the app looked for it.
BACKGROUND_EXITED_TEXT = ("The background command exited immediately with code {code}; "
                          "nothing is running. The end of its log:\n")
BACKGROUND_NO_JOB_TEXT = ("The app found no background job for this command (it ended at "
                          "once or never started); nothing is running. See log_path.")
#: Prompts whose denied commands are remembered (oldest forgotten first).
STICKY_DENY_PROMPTS = 64
OUTPUT_WITHHELD = (
    "[output withheld: the filter that hides sensitive files from this git command's "
    "output isn't available]"
)
OUTPUT_GAPPED_WITHHELD = (
    "[output withheld: the app omitted parts of this output, so sensitive file sections "
    "cannot be identified safely; request a narrower git diff or log]"
)
_SOURCE = "shell"


def _sha256(text: str) -> str:
    return audit_digest(text.encode("utf-8", errors="surrogatepass"))


def _minutes(seconds: int) -> str:
    return f"{seconds // 60}" if seconds % 60 == 0 else f"{seconds / 60:.1f}"


def _app_text(text: str) -> str:
    """App- or engine-supplied text on its way to the model: redacted and capped."""
    return cap_output(redact(text), APP_TEXT_LIMIT)


def _failure(message: str, **extra: Any) -> dict[str, Any]:
    return {"ok": False, "output": message, "summary": message[:200], **extra}


def _load_git_output_filter() -> Callable[[str], tuple[str, int]] | None:
    """``filter_git_output`` from the shell package (S1, Ruling 59), wherever it lands."""
    for module_name in (
        "agent_host.adapters.tools.shell",
        "agent_host.adapters.tools.shell.git_output",
        "agent_host.adapters.tools.shell.git_filter",
        "agent_host.adapters.tools.shell.output_filter",
        "agent_host.adapters.tools.shell.classifier",
        "agent_host.adapters.tools.shell.output",
    ):
        try:
            module = importlib.import_module(module_name)
        except ImportError:
            continue
        candidate = getattr(module, "filter_git_output", None)
        if callable(candidate):
            return candidate  # type: ignore[no-any-return]
    return None


@dataclass
class _Plan:
    """Everything decided about one run before anything is sent."""

    command: str  # normalised model command (allow-store key, audit hash)
    executed: str  # what the app runs (hardened git form or the command; sudo: argv text)
    assessment: CommandAssessment
    reasons: list[str] = field(default_factory=list)
    extra_write_paths: list[str] = field(default_factory=list)
    privileged_argv: tuple[str, ...] = ()
    # Ruling 77f: a single `git init`/`git clone` run as argv (no shell) with a .git grant.
    git_argv: tuple[str, ...] = ()
    network_hosts: frozenset[str] | None = None
    git_network: bool = False  # the git_argv run needs the network (an https clone)
    allow_open: bool = False
    card_free: bool = False  # read-only + confident with nothing else needing a card
    never_always: bool = False  # never offer "Always allow", never skip via allow store
    elevated: bool = False  # Ruling 82e: runs from the clean environment (Ruling 28)


class ShellPlugin:
    """Async plugin for ``shell`` (registered by composition._build_async_plugins and
    wired by composition.register_shell; until then it fails closed)."""

    _UNSET: Any = object()

    def __init__(self) -> None:
        self._client: ShellSessionClient | None = None
        self._allow_store: Any = None
        self._roots: list[Path] = []
        self._home: Path | None = None
        self._blocked: BlockedSet | None = None
        self._audit: Callable[[str, dict[str, Any]], None] | None = None
        self._classify: Callable[..., CommandAssessment] = classify
        self._output_filters: Mapping[str, Callable[[str], tuple[str, int]]] | None = None
        # Ruling 76c: per prompt (request id), the exact commands the owner denied.
        self._denied: OrderedDict[str, set[str]] = OrderedDict()
        # Clone-and-land: per-task baselines and the lander (made once wired).
        self._workspaces: WorkspaceRegistry | None = None
        # Phase E: the owner's access mode per workspace (None: today's cards everywhere).
        self._access: AccessModes | None = None
        # Phase C: hosts the owner allowed or refused for the VM, per task.
        self._hosts = TaskHostMemory()
        self._edit_locks: dict[str, asyncio.Lock] = {}
        self._install_lock = asyncio.Lock()
        # Phase F: one-time tickets for the agent's literal `mac` calls, and the host side.
        self._tickets = TicketBook()
        self.bridge = BridgeService(
            tickets=self._tickets, roots=lambda: list(self._roots), access=lambda: self._access,
            is_read_only=self._bridge_read_only,
            audit=lambda event, data: self._audit(event, data) if self._audit else None,
            blocked=lambda: self._blocked)

    # ------------------------------------------------------------------ plugin protocol

    @property
    def name(self) -> str:
        return TOOL_NAME

    @property
    def description(self) -> str:
        return "Run a terminal command in the Mac app's sandboxed shell"

    @property
    def input_schema(self) -> dict[str, Any]:
        return {
            "type": "object",
            "properties": {
                "action": {"type": "string", "enum": ["run", "run_many", "output", "jobs", "logs", "stop"]},
                "command": {"type": "string"},
                "timeout_s": {"type": "integer"},
                "background": {"type": "boolean"},
                "ready_pattern": {"type": "string", "minLength": 1, "maxLength": 200},
                "ready_timeout_s": {"type": "integer", "minimum": 1, "maximum": 120},
                "tail_lines": {"type": "integer", "minimum": 1, "maximum": 500},
                "since_offset": {"type": "integer", "minimum": 0},
                "job_id": {"type": "string"},
                "commands": {"type": "array", "minItems": 1, "maxItems": 8,
                             "items": {"type": "string", "minLength": 1, "maxLength": 8000}},
                "run_id": {"type": "string", "minLength": 1, "maxLength": 200},
                "offset_line": {"type": "integer", "minimum": 0},
                "max_lines": {"type": "integer", "minimum": 1, "maximum": 2000},
                "grep": {"type": "string", "maxLength": 2000},
            },
            "required": ["action"],
        }

    def configure(
        self,
        *,
        client: Any = _UNSET,
        allow_store: Any = _UNSET,
        allowed_roots: Any = _UNSET,
        home: Any = _UNSET,
        blocked: Any = _UNSET,
        audit: Any = _UNSET,
        classify_fn: Any = _UNSET,
        output_filters: Any = _UNSET,
        access: Any = _UNSET,
    ) -> None:
        """Wire the plugin (composition root); any subset may be given."""
        if client is not self._UNSET:
            self._client = client
        if allow_store is not self._UNSET:
            self._allow_store = allow_store
        if allowed_roots is not self._UNSET:
            self._roots = [Path(r) for r in allowed_roots]
        if home is not self._UNSET:
            self._home = Path(home)
        if blocked is not self._UNSET:
            self._blocked = blocked
        if audit is not self._UNSET:
            self._audit = audit
        if classify_fn is not self._UNSET:
            self._classify = classify_fn
        if output_filters is not self._UNSET:
            self._output_filters = output_filters
        if access is not self._UNSET:
            self._access = access

    def _wired(self) -> bool:
        return self._client is not None and self._home is not None and bool(self._roots)

    def health_check(self) -> Result:
        if not self._wired():
            return Failure(AgentError(code=ErrorCode.CONFIGURATION,
                                      message="shell tool is not wired", source=_SOURCE))
        return Success(True)

    async def execute(self, arguments: Mapping[str, Any], *, ctx: Any) -> Result:
        """Run one ``shell`` call. ``Success({ok, output, summary, …})`` for anything the
        model should hear about; ``Failure`` only for internal faults."""
        if not self._wired():
            return Success(_failure("The shell tool is not available in this backend."))
        try:
            action = arguments.get("action", "run")
            if action == "run":
                return Success(await self._run(arguments, ctx))
            if action == "run_many":
                return Success(await self._run_many(arguments, ctx))
            if action == "output":
                return Success(await self._output(arguments, ctx))
            if action == "logs":
                return Success(await self._logs(arguments, ctx))
            if action == "jobs":
                return Success(self._jobs(ctx))
            if action == "stop":
                return Success(await self._stop(arguments, ctx))
            return Success(_failure("action must be one of: run, run_many, output, jobs, logs, stop."))
        except asyncio.CancelledError:
            raise
        except Exception as exc:
            logger.error("shell tool failed: %s", exc, exc_info=True)
            return Failure(AgentError(code=ErrorCode.INTERNAL, message=f"shell failed: {exc}",
                                      source=_SOURCE))

    # ------------------------------------------------------------------ permissions

    def permission_class(self, request: Mapping[str, Any]) -> PermissionClass:
        """``request_permission`` class for ``shell`` (T0 PermissionClassifier rule):
        read-only + confident commands need no permission; everything else is ``risky``."""
        resource = request.get("resource")
        value = resource.get("value") if isinstance(resource, Mapping) else None
        command = _normalize(value) if isinstance(value, str) else ""
        if command and self._home is not None and self._roots:
            # Classify where the chat's shell is (the orchestrator adds session_id; the
            # model can't, as request_permission's schema forbids extra keys).
            cwd = self._home
            session_id = request.get("session_id")
            if self._client is not None and isinstance(session_id, str):
                known = self._client.existing_session(session_id)
                if known is not None:
                    cwd = Path(known.cwd)
            assessment = self._classify(command, cwd=cwd, allowed_roots=self._write_roots(),
                                        home=self._home, blocked=self._blocked)
            if (assessment.read_only and assessment.confident and not assessment.sudo
                    and assessment.refusal is None):
                return PermissionClass(action_class="read_only", required=False)
        # M3: the tool asks the owner on its own card for each risky command, so a
        # request_permission alert (which can't show the command) adds nothing.
        return PermissionClass(action_class="risky", required=True, deferred=True,
                               note="The owner approves each risky command on its own card "
                                    "when you run it.")

    # ------------------------------------------------------------------ actions

    def _session(self, ctx: Any) -> ShellSession:
        assert self._client is not None
        return self._client.session(str(ctx.session_id), str(ctx.client_address))

    def _jobs(self, ctx: Any) -> dict[str, Any]:
        assert self._client is not None
        jobs = self._client.jobs(self._session(ctx))
        running = sum(1 for job in jobs if job["running"])
        return {"ok": True, "jobs": jobs, "output": f"{running} running, {len(jobs)} listed",
                "summary": f"{running} background job(s) running"}

    async def _stop(self, arguments: Mapping[str, Any], ctx: Any) -> dict[str, Any]:
        assert self._client is not None
        job_id = arguments.get("job_id")
        if not isinstance(job_id, str) or not job_id:
            return _failure("stop needs the job_id of a background job (see action=jobs).")
        session = self._session(ctx)
        if not await self._client.stop_job(session, job_id, ctx.send_control):
            return _failure(f"No background job {job_id!r} in this chat (see action=jobs).")
        return {"ok": True, "output": f"Stop sent for job {job_id}.", "summary": "Stop sent"}

    def _engine_problem(self, ctx: Any) -> str | None:
        """Every native run, including host-built log reads, needs the P0 sandbox."""
        if CAP_SHELL not in ctx.client_capabilities or self._client is None:
            return NO_ENGINE_TEXT
        if (SHELL_INSTALL_PROTECTION not in ctx.client_capabilities
                or not self._client.hard_denied_writes):
            return INSTALL_PROTECTION_UNAVAILABLE
        if CAP_WRITE_ROOTS not in ctx.client_capabilities and self._write_scope() is not None:
            # Fail closed: an app that can't narrow the sandbox would let a project's run
            # write in every granted folder.
            return WRITE_ROOTS_UNAVAILABLE
        return None

    async def _read_job_log(self, session: ShellSession, job_id: str, ctx: Any) -> tuple[str | None, str]:
        assert self._client is not None
        if problem := self._engine_problem(ctx):
            return None, problem
        job = session.jobs.get(job_id)
        if job is None or not job.log_path or not os.path.isabs(job.log_path):
            return None, "No readable log for that job in this chat."
        try:
            command = job_logs.pinned_read_command(job.log_path, job.log_device, job.log_inode)
        except ValueError as exc:
            return None, str(exc)
        run_id = new_run_id()
        if not self._audit_decision(ctx, command, None, "job_log_read", None, run_id=run_id):
            return None, AUDIT_FAILED_TEXT
        outcome = await self._client.run(
            session, command=command, timeout_s=5, background=False, run_id=run_id,
            send_event=ctx.send_event, send_control=ctx.send_control,
            client_connected=ctx.client_connected, may_change_env=False,
            log_read_job_id=job_id, write_roots=self._sent_write_roots(),
        )
        self._audit_done(command, outcome)
        if (outcome.error or outcome.refused or outcome.stopped or outcome.timed_out
                or outcome.exit_code != 0 or outcome.output is None):
            return None, "The job log could not be read safely through the shell."
        if outcome.output_has_gaps or outcome.output_truncated_bytes or outcome.output.overflowed:
            return None, "The log exceeds the complete capture limit; safe continuous paging is unavailable."
        _, _, text = self._model_output(outcome.output, job.output_filter)
        return text, "The job log could not be filtered safely." if text is None else ""

    async def _logs(self, arguments: Mapping[str, Any], ctx: Any) -> dict[str, Any]:
        job_id = arguments.get("job_id")
        if not isinstance(job_id, str) or not 1 <= len(job_id) <= 200:
            return _failure("logs needs a job_id from this chat.")
        tail, offset = arguments.get("tail_lines", 100), arguments.get("since_offset")
        try:
            job_logs.page("", tail, offset)  # Validate before reading anything.
        except ValueError as exc:
            return _failure(str(exc))
        session = self._session(ctx)
        async with session.lock:
            text, error = await self._read_job_log(session, job_id, ctx)
        if text is None:
            return _failure(error)
        job = session.jobs.get(job_id)
        return {"ok": True, "job_id": job_id, "summary": "Redacted job log",
                **job_logs.page(text, tail, offset, live=job is not None and job.running is not False)}

    async def _wait_ready(self, session: ShellSession, job_id: str, pattern: Any,
                          timeout: int, result: dict[str, Any], ctx: Any) -> dict[str, Any]:
        assert self._client is not None
        deadline = asyncio.get_running_loop().time() + timeout
        result["ready"] = False
        try:
            while True:
                remaining = deadline - asyncio.get_running_loop().time()
                if remaining <= 0:
                    result["summary"] = "Background job not ready yet; readiness wait expired."
                    return result
                try:
                    async with asyncio.timeout(remaining):
                        text, error = await self._read_job_log(session, job_id, ctx)
                except TimeoutError:
                    result["summary"] = "Background job not ready yet; readiness wait expired."
                    return result
                if text is None:
                    result.update(ok=False, summary=error, output=error)
                    return result
                result["output"] = select_for_model(job_logs.page(text, 100, None)["output"], MODEL_OUTPUT_LIMIT).text
                job = session.jobs.get(job_id)
                if job is None or self._client.existing_session(session.session_id) is not session:
                    result.update(ok=False, stopped=True, summary="The chat shell was closed or replaced.")
                    return result
                if job.running is False:
                    signal = self._signal_name(RunOutcome(
                        job_id, signal=job.signal, background_exited=True))
                    ending = signal or f"exit {job.exit_code}"
                    result.update(ok=False, exit_code=job.exit_code,
                                  summary=f"Background job exited before ready ({ending}).")
                    if signal is not None:
                        result["signal"] = signal
                    return result
                try:
                    ready = await asyncio.to_thread(job_logs.matches, pattern, text)
                except TimeoutError:
                    result.update(ok=False, summary="Readiness pattern exceeded its CPU limit; job remains tracked.")
                    return result
                if ready:
                    result.update(ready=True, summary="Background job is ready.")
                    return result
                await asyncio.sleep(min(0.1, max(0, deadline - asyncio.get_running_loop().time())))
        except asyncio.CancelledError:
            await self._client.stop_job(session, job_id, ctx.send_control)
            raise

    async def _output(self, arguments: Mapping[str, Any], ctx: Any) -> dict[str, Any]:
        run_id = arguments.get("run_id")
        if not isinstance(run_id, str) or not 1 <= len(run_id) <= 200:
            return _failure("output needs the run_id from a command in this chat.")
        offset = arguments.get("offset_line", 0)
        maximum = arguments.get("max_lines", 200)
        try:
            text, total = await asyncio.to_thread(
                self._session(ctx).outputs.get, run_id, offset_line=offset,
                max_lines=maximum, grep=arguments.get("grep"),
            )
        except ValueError as exc:
            return _failure(str(exc), run_id=run_id)
        except KeyError:
            return _failure("Output is not available in this chat: the run is unknown, "
                            "was evicted, or returned no safe output. The last 20 runs are kept.",
                            run_id=run_id)
        returned = text.count("\n") + int(bool(text) and not text.endswith("\n"))
        return {"ok": True, "run_id": run_id, "output": text, "total_lines": total,
                "offset_line": offset, "next_offset_line": min(total, offset + returned),
                "summary": f"{returned} saved output line(s); {total} available"}

    def _batch_preflight(self, commands: list[str], session: ShellSession,
                         ctx: Any) -> tuple[int, str] | None:
        """No side effects. Prefix classification accounts for preceding cd commands
        and their possible failure paths; prefixes are never sent to the engine."""
        assert self._home is not None
        prefix: list[str] = []
        for index, command in enumerate(commands):
            prefix.append(command)
            try:
                for candidate in dict.fromkeys((command, "\n".join(prefix))):
                    assessment = self._classify(candidate, cwd=Path(session.cwd),
                                                allowed_roots=self._write_roots(), home=self._home,
                                                blocked=self._blocked)
                    plan = self._plan(candidate, assessment, session, ctx,
                                      timeout_s=DEFAULT_TIMEOUT_S, background=False)
                    if isinstance(plan, str):
                        return index, plan
                    if not plan.card_free:
                        return index, "; ".join(plan.reasons) or "not confidently read-only"
            except Exception:
                return index, "could not be analysed safely"
        return None

    async def _run_many(self, arguments: Mapping[str, Any], ctx: Any) -> dict[str, Any]:
        raw = arguments.get("commands")
        if (not isinstance(raw, list) or not 1 <= len(raw) <= 8
                or any(not isinstance(c, str) or not _normalize(c) or len(c) > 8000 for c in raw)):
            return _failure("run_many needs 1–8 non-empty commands, each at most 8000 characters.")
        for index, value in enumerate(raw):
            problem = command_text_problem(normalise_newlines(value))
            if problem is None and leaves_background_processes(value):
                problem = BACKGROUND_IDIOM_TEXT
            if problem is not None:
                self._audit_decision(ctx, value, None, "batch_refused", None)
                return _failure(f"Batch not run: command {index + 1}: {problem}")
        commands = [_normalize(normalise_newlines(c)) for c in raw]
        if problem := self._engine_problem(ctx):
            return _failure(problem)
        session = self._session(ctx)
        results: list[dict[str, Any]] = []
        async with session.lock:
            refused = await asyncio.to_thread(self._batch_preflight, commands, session, ctx)
            if refused is not None:
                index, reason = refused
                self._audit_decision(ctx, commands[index], None, "batch_refused", None)
                return _failure(f"Batch not run: command {index + 1} "
                                f"({_app_text(commands[index])}) needs approval or is not "
                                f"confidently read-only: {_app_text(reason)}.")
            stopped = False
            for command in commands:
                run_id = new_run_id()
                if stopped:
                    self._audit_decision(ctx, command, None, "batch_stopped", None, run_id=run_id)
                    result = _failure("Not run: the batch was stopped or lost a safe execution state.",
                                      run_id=run_id)
                else:
                    result = await self._run_locked({"command": command}, ctx, session,
                                                    run_id=run_id, read_only=True)
                    result.setdefault("run_id", run_id)
                    stopped = bool(result.get("stopped") or result.get("timed_out")
                                   or result.get("error") or result.get("refused")
                                   or result.get("exit_code") is None)
                results.append(result)
        ok = all(result["ok"] for result in results)
        return {"ok": ok, "results": results, "output": f"{len(results)} command results, in order.",
                "summary": f"Batch: {sum(bool(r['ok']) for r in results)}/{len(results)} succeeded"}

    async def _run(self, arguments: Mapping[str, Any], ctx: Any) -> dict[str, Any]:
        session = self._session(ctx)
        run_id = new_run_id()
        held = _HeldLock(session.lock)
        await held.acquire()
        try:
            # Phase I2: a VM run gives the chat's shell back once it's decided (release).
            result = await self._run_locked(arguments, ctx, session, run_id=run_id,
                                            release=held.release)
        finally:
            held.release()
        result.setdefault("run_id", run_id)
        return result

    def _workspace_lock(self, workspace_id: str) -> asyncio.Lock:
        """VM edits of one workspace share its clone: one at a time, prepare to landing."""
        lock = self._edit_locks.get(workspace_id)
        if lock is None:
            lock = self._edit_locks[workspace_id] = asyncio.Lock()
        return lock

    async def _run_locked(
        self, arguments: Mapping[str, Any], ctx: Any, session: ShellSession,
        *, run_id: str, read_only: bool = False,
        release: Callable[[], None] | None = None,
    ) -> dict[str, Any]:
        async with contextlib.AsyncExitStack() as vm_locks:
            return await self._run_decided(arguments, ctx, session, run_id=run_id,
                                           read_only=read_only, release=release,
                                           vm_locks=vm_locks)

    async def _run_decided(
        self, arguments: Mapping[str, Any], ctx: Any, session: ShellSession,
        *, run_id: str, read_only: bool, release: Callable[[], None] | None,
        vm_locks: contextlib.AsyncExitStack,
    ) -> dict[str, Any]:
        assert self._client is not None and self._home is not None
        raw = arguments.get("command")
        if not isinstance(raw, str) or not _normalize(raw):
            return _failure("run needs a non-empty command.")
        # Ruling 82a: CRLF → LF, then the shared character rule, before any card.
        normalised = normalise_newlines(raw)
        text_problem = command_text_problem(normalised)
        command = _normalize(normalised)
        timeout_s = arguments.get("timeout_s", DEFAULT_TIMEOUT_S)
        if (isinstance(timeout_s, bool) or not isinstance(timeout_s, int)
                or not 1 <= timeout_s <= MAX_TIMEOUT_S):
            return _failure(f"timeout_s must be a whole number from 1 to {MAX_TIMEOUT_S}.")
        background = arguments.get("background", False) is True
        try:
            ready_pattern, ready_timeout = job_logs.readiness(arguments)
        except ValueError as exc:
            return _failure(str(exc))
        if background and sum(job.running is not False for job in session.jobs.values()) >= MAX_JOBS_PER_SESSION:
            return _failure("This chat already has 50 live background jobs; stop one before starting another.")
        if problem := self._engine_problem(ctx):
            self._audit_decision(ctx, command, None, "no_engine", None, run_id=run_id)
            return _failure(problem)
        if text_problem is None and not background and leaves_background_processes(command):
            text_problem = BACKGROUND_IDIOM_TEXT
        if text_problem is not None:
            self._audit_decision(ctx, command, None, "refused", None, run_id=run_id)
            return _failure(text_problem, refused=text_problem)

        try:
            # Slice B: a project's run classifies against its own editable folders, so a
            # write anywhere else is an outside write (refused in Edit, carded below Full).
            assessment = await asyncio.to_thread(
                self._classify, command, cwd=Path(session.cwd),
                allowed_roots=self._write_roots(), home=self._home, blocked=self._blocked,
            )
        except Exception as exc:
            logger.warning("shell classifier failed: %s", exc)
            self._audit_decision(ctx, command, None, "classifier_error", None, run_id=run_id)
            return _failure("The command couldn't be analysed, so it was not run.")
        # Repo and PATH lookups touch the filesystem: off the event loop too.
        plan_or_refusal = await asyncio.to_thread(
            self._plan, command, assessment, session, ctx,
            timeout_s=timeout_s, background=background,
        )
        if isinstance(plan_or_refusal, str):
            self._audit_decision(ctx, command, assessment, "refused", None, run_id=run_id)
            return _failure(plan_or_refusal, refused=plan_or_refusal)
        plan = plan_or_refusal
        if read_only and not plan.card_free:
            self._audit_decision(ctx, command, assessment, "batch_revalidation_refused", plan,
                                 run_id=run_id)
            return _failure("Batch command was not run: it is no longer confidently read-only "
                            "without approval.")
        if ctx.execution_mode == ExecutionMode.PLAN and not plan.card_free:
            why = "; ".join(plan.reasons) or "it isn't read-only"
            self._audit_decision(ctx, command, assessment, "plan_mode_blocked", plan, run_id=run_id)
            return _failure(PLAN_MODE_TEXT.format(why=why))

        # Phase E: the owner's mode for this workspace, when they chose one.
        workspace = current_workspace()
        mode = (self._access.mode_for(workspace)
                if self._access is not None and workspace is not None else None)
        mode_refusal: str | None = None
        if self._access is not None and not plan.card_free:
            writes = [*plan.extra_write_paths, *assessment.outside_writes]
            # Any run, bound or not and whatever its mode: never a change inside a Read Only
            # folder (its cwd, its resolved writes, or a folder named in the command). VM
            # edits are checked again, path by path, when they land.
            folders = self._access.read_only_folders()
            if self._writes_another_workspace(writes):
                # Slice B: a project's run never changes another project's folder, in any
                # mode and whatever a card would say (general keeps every granted folder).
                mode_refusal = OTHER_WORKSPACE_TEXT
            elif folders and (
                    any(inside_any(path, folders)
                        for path in [os.path.realpath(session.cwd), *writes])
                    or any(folder.casefold() in command.casefold() for folder in folders)):
                mode_refusal = (READ_ONLY_MODE_TEXT if mode == AccessMode.READ_ONLY
                                else READ_ONLY_FOLDER_TEXT)
        if mode_refusal is None and mode is not None:
            mode_refusal = self._mode_refusal(mode, plan)
        if mode_refusal is not None:
            self._audit_decision(ctx, command, assessment, "refused", plan, run_id=run_id)
            return _failure(mode_refusal, refused=mode_refusal)
        edit_eligible = (_vm_edit_enabled() and not background and not plan.git_argv
                         and not plan.privileged_argv and not plan.extra_write_paths
                         and not plan.allow_open and not assessment.network
                         and plan.network_hosts is None and vm_edit_portable(plan.executed))
        # Phase C: a networked command of portable tools may run in the VM, whose only way
        # out is its own guarded egress proxy.
        net_eligible = (_vm_edit_enabled() and assessment.network and not background
                        and not plan.git_argv and not plan.privileged_argv
                        and not plan.extra_write_paths and not plan.allow_open
                        and plan.network_hosts is None and vm_network_portable(plan.executed))

        denied = self._denied.get(str(ctx.request_id), set())
        if command in denied and not plan.card_free:
            # Ruling 76c: no second card for a command the owner just said no to.
            self._audit_decision(ctx, command, assessment, "sticky_deny", plan,
                                 run_id=run_id, background=background, timeout_s=timeout_s)
            return _failure(STICKY_DENY_TEXT)
        install = net_eligible and is_install_command(plan.executed)
        # Session 3: a held best-of-N variant changes files only in its own clone. Refuse,
        # before any card, what can never run there; the invariant below catches the rest.
        held = held_edits()
        if held and _MAC_WORD.search(plan.executed):
            return _failure(HELD_MAC_TEXT, refused=HELD_MAC_TEXT)
        if held and not plan.card_free and (install or not (edit_eligible or net_eligible)):
            return _failure(HELD_EDIT_TEXT, refused=HELD_EDIT_TEXT)
        vm_eligible = edit_eligible or net_eligible
        guarded = mode is not None and not plan.card_free and (
            classify_command_harm(plan.executed) is not None
            or (mode == AccessMode.EDIT and vm_eligible and _unverifiable(plan.executed)))
        if guarded:
            # The harm guards hold in every chosen mode: Touch ID, never card-free.
            decision, carded = await self._approve_full(plan, ctx, command, timeout_s=timeout_s)
        elif install and mode != AccessMode.FULL:
            # A package's install scripts run as root in the agent's environment: the owner
            # approves each install on a card, in every mode below Full.
            decision, carded = await self._approve(plan, ctx, timeout_s=timeout_s)
        elif mode == AccessMode.EDIT and not plan.card_free and vm_eligible:
            # Edit Approved Files: inside the folder, no card; the VM edit lands with undo.
            decision, carded = "access_edit", False
        elif mode == AccessMode.FULL and not plan.card_free:
            decision, carded = await self._approve_full(plan, ctx, command, timeout_s=timeout_s)
        else:
            decision, carded = await self._approve(plan, ctx, timeout_s=timeout_s)
        audited = self._audit_decision(ctx, command, assessment, decision, plan,
                                       run_id=run_id, background=background,
                                       timeout_s=timeout_s)
        if decision == "timeout":
            # Ruling 82d: unanswered is not "no"; never sticky.
            return _failure(APPROVAL_TIMEOUT_TEXT)
        if decision == "undelivered":
            # Ruling 82d addendum: a card that couldn't be shown is not "no"; never sticky.
            return _failure(APPROVAL_UNDELIVERED_TEXT)
        if decision != "deny" and not audited:
            # Audit before act fails closed: nothing runs without its record.
            return _failure(AUDIT_FAILED_TEXT)
        if decision == "deny":
            if carded:
                self._remember_denied(str(ctx.request_id), command)
            return _failure(DENIED_TEXT)
        if decision == "always" and not plan.never_always and self._allow_store is not None:
            try:
                self._allow_store.add(command)
            except Exception as exc:  # the run was approved; only "always" is lost
                logger.warning("shell allow store not updated: %s", exc)

        proxy = None
        if plan.network_hosts is not None:
            try:
                proxy = await EgressProxy().start(plan.network_hosts, run_id=run_id)
            except Exception:
                # No exception text/credential in audit or model output. Never broaden egress.
                outcome = RunOutcome(run_id, error="The scoped network proxy could not start; nothing was run.")
                self._audit_done(command, outcome)
                return _failure(outcome.error or "The scoped network proxy could not start.")

        # An owner-approved run has its own limit (timeout_s, up to 30 min), so it
        # doesn't count toward the prompt timeout; a card-less run does.
        # Agent environment ("safe now"): only a card-free read-only run of Linux-portable
        # programs may go to the agent's VM; everything else stays on the host engine.
        vm = (decision == "auto_read_only" and not background and not plan.git_argv
              and not plan.privileged_argv and not plan.extra_write_paths and not plan.allow_open
              and not assessment.network and proxy is None and vm_portable(plan.executed))
        # Clone-and-land: an approved edit of Linux-portable tools inside the granted folders
        # runs in the VM against the task's workspace clones; what changed lands through the
        # file rules with undo. The card decision is unchanged (Phase E makes edits inside
        # the folders card-free); only where the run happens moves.
        vm_mode: bool | str = vm
        vm_workspace: dict[str, Any] | None = None
        workspace_id = _workspace_id(ctx)
        held_run = run_id_of(str(getattr(ctx, "request_id", "") or "")) if held else None
        if held_run is not None:  # one copy per variant run, across every start of its prompt
            workspace_id = held_workspace_id(held_run)
        vm_egress: ProxyHandle | None = None
        if (not vm and decision in ("once", "always", "allow_store", "access_edit")
                and (edit_eligible or net_eligible) and proxy is None):
            edit_roots = self._edit_roots(workspace)
            if not edit_roots and not install and decision == "access_edit":
                # A project with no editable folder: nothing to clone, and a card-free edit
                # never runs on the host.
                return _failure(NO_EDITABLE_FOLDER_TEXT, refused=NO_EDITABLE_FOLDER_TEXT)
            try:
                if install:  # the agent's own environment: no workspace, nothing to land
                    raise _InstallRun
                if not edit_roots:
                    raise ValueError("this workspace has no folder it may change")
                # Held from the clone's refresh until its changes have landed.
                await vm_locks.enter_async_context(self._workspace_lock(workspace_id))
                if held:  # its changes are recorded, and land only if the owner chooses it
                    self._registry().hold(workspace_id)
                refresh = await asyncio.to_thread(self._registry().prepare, workspace_id, edit_roots)
            except _InstallRun:
                vm_mode = True
            except (ValueError, OSError) as exc:
                logger.info("shell: edit stays on the host engine: %s", exc)
                if held:  # a held variant only in its own copy: never on the host
                    return _failure(HELD_EDIT_TEXT, refused=HELD_EDIT_TEXT)
                if decision == "access_edit":  # card-free only with undo: never on the host
                    return _failure(EDIT_UNAVAILABLE_TEXT, refused=EDIT_UNAVAILABLE_TEXT)
            else:
                vm_mode = "edit"
                vm_workspace = {"id": workspace_id, "refresh": refresh, "roots": edit_roots,
                                "required": decision == "access_edit" or held}
                if held:  # the app pins this clone: never evicted or re-cloned
                    vm_workspace["held"] = True
            if vm_mode is not False and net_eligible:
                # Legacy (no chosen mode): the owner approved this networked command, so
                # any public host; a chosen mode asks per unknown host.
                policy = VmEgressPolicy(
                    mode=mode or AccessMode.FULL, memory=self._hosts, task_id=workspace_id,
                    approve=lambda host: self._approve_host(ctx, host))
                try:
                    vm_egress = await VmEgressProxy().start(policy, run_id=run_id)
                except Exception:
                    outcome = RunOutcome(run_id, error="The agent's network proxy could not "
                                         "start; nothing was run.")
                    self._audit_done(command, outcome)
                    return _failure(outcome.error or "The network proxy could not start.")
        if held and decision != "auto_read_only" and vm_mode != "edit":
            # The invariant: a held variant's command that may write runs only as a VM edit.
            # Today's eligibility rules refuse such commands above; this is the backstop for
            # any future route that skips the VM edit block.
            if vm_egress is not None:
                await vm_egress.close()
            return _failure(HELD_EDIT_TEXT, refused=HELD_EDIT_TEXT)
        vm_install_run = install and vm_mode is True
        if vm_install_run:  # one install at a time: each snapshots the shared environment
            await vm_locks.enter_async_context(self._install_lock)
        if vm_mode is not False and not background and release is not None:
            # Phase I2: a VM run uses its own lane, never the chat's host shell, so other
            # commands of this chat may run while it does (edits and installs stay serial
            # through the locks above; a VM run's done never moves the chat's cwd).
            release()
        mac_tickets: list[dict[str, Any]] = []
        if vm_mode is not False and _MAC_WORD.search(plan.executed):
            try:  # tickets for the agent's own literal `mac` calls, bound to this run
                mac_tickets = [dataclasses.asdict(t) for t in self._tickets.mint_for_command(
                    plan.executed, run_id=run_id, lane_id=run_id)]
            except DynamicMacCall as exc:
                if vm_egress is not None:
                    await vm_egress.close()
                return _failure(str(exc), refused=str(exc))
            self.bridge.register_run(run_id, ctx, workspace)
        try:
            with (ctx.timeout_exempt() if carded else contextlib.nullcontext()):
                outcome = await self._client.run(
                    session,
                    run_id=run_id,
                    command=(shlex.join(install_argv(plan.executed) or [])
                             if vm_install_run else plan.executed),
                    timeout_s=timeout_s,
                    background=background,
                    send_event=ctx.send_event,
                    send_control=ctx.send_control,
                    client_connected=ctx.client_connected,
                    extra_write_paths=plan.extra_write_paths,
                    # A local git_argv clone needs no network (Ruling 77f).
                    allow_network=plan.git_network if plan.git_argv else assessment.network,
                    allow_open=plan.allow_open,
                    privileged_argv=plan.privileged_argv,
                    git_argv=plan.git_argv,
                    env_overrides=(dict(assessment.env_overrides)
                                   if assessment.hardened_command and not plan.privileged_argv
                                   else {}),
                    may_change_env=not assessment.read_only,
                    egress=proxy,
                    vm=vm_mode,
                    vm_workspace=vm_workspace,
                    vm_proxy=_proxy_spec(vm_egress),
                    vm_install=vm_install_run,
                    mac_tickets=mac_tickets,
                    write_roots=self._sent_write_roots(),
                    visible_roots=self._sent_visible_roots(),
                )
        except asyncio.CancelledError:
            # M1 / Ruling 76f: the prompt went away mid-run (owner Stop, prompt timeout,
            # disconnect): a best-effort done record, then the cancel goes on.
            connected = True
            with contextlib.suppress(Exception):
                connected = bool(ctx.client_connected())
            self._audit_done(command, RunOutcome(run_id),
                             outcome_name="cancelled" if connected else "disconnected")
            raise
        finally:
            if vm_egress is not None:  # every path (done, error, cancel) closes the run's proxy
                with contextlib.suppress(Exception):
                    await vm_egress.close()
            self.bridge.unregister_run(run_id)  # its tickets can't be used after it ends
        if proxy is not None and proxy.blocked:
            from dataclasses import replace
            outcome = replace(outcome, hint="The host-scoped proxy refused a destination or exceeded its "
                              "connection/request/byte budget. Only the approved hosts and public IPs "
                              "are reachable; there is no whole-network retry.")
        self._audit_done(command, outcome)
        landing_note: str | None = None
        if vm_mode == "edit" and outcome.vm_changes is not None:
            landing_note = await self._land(workspace_id, outcome, run_id=run_id, ctx=ctx)
        result = self._result(outcome, self._assessment_filter(assessment),
                              background=background, command=command, session=session)
        if landing_note is not None:
            result["changes"] = landing_note
        if plan.elevated and outcome.error is None and outcome.refused is None:
            result["hint"] = (result["hint"] + "\n" + CLEAN_ENV_NOTE) if result.get("hint") \
                else CLEAN_ENV_NOTE
        job = session.jobs.get(run_id)
        if background and job is not None:
            job.output_filter = self._assessment_filter(assessment)
        if background and ready_pattern is not None:
            result["ready"] = False
        if background and ready_pattern is not None and result["ok"]:
            with ctx.timeout_exempt():
                return await self._wait_ready(session, run_id, ready_pattern, ready_timeout, result, ctx)
        return result

    # ------------------------------------------------------------------ clone-and-land

    def landing_undo(self) -> LandingUndo | None:
        """The undo records of what VM edit runs landed (a rewind reverses a run's by
        `tokens_for`); None before the shell is configured."""
        return self._registry().lander.undo if self._home is not None else None

    def _registry(self) -> WorkspaceRegistry:
        assert self._home is not None
        if self._workspaces is None:
            home = self._home
            blocked = self._blocked
            lander = Lander(
                home=home, allowed_roots=lambda: list(self._roots),
                trash_dir=home / ".Trash", workspaces_base=workspaces_base(home),
                undo=LandingUndo(),
                is_blocked=(lambda path: blocked.match(str(path)) is not None) if blocked else None,
                read_only_folders=self._read_only_folders,
            )
            self._workspaces = WorkspaceRegistry(lander=lander)
        return self._workspaces

    def _read_only_folders(self) -> list[str]:
        """The Read Only workspaces' folders now (the lander re-reads them per landing)."""
        return self._access.read_only_folders() if self._access is not None else []

    def _mode_refusal(self, mode: AccessMode, plan: _Plan) -> str | None:
        """What the owner's mode refuses before any card (None: go on)."""
        if mode == AccessMode.READ_ONLY and not plan.card_free:
            return READ_ONLY_MODE_TEXT
        if mode == AccessMode.EDIT and not plan.card_free:
            if plan.extra_write_paths:
                return EDIT_OUTSIDE_TEXT
            if plan.privileged_argv:
                return EDIT_ADMIN_TEXT
        return None

    async def _approve_full(self, plan: _Plan, ctx: Any, command: str, *,
                            timeout_s: int) -> tuple[str, bool]:
        """Full Access: no card, except sudo (as always) and the harm guards (purchases,
        sending, credentials), which ask for the owner's Touch ID in every mode."""
        if plan.privileged_argv:
            return await self._approve(plan, ctx, timeout_s=timeout_s)
        guard = classify_command_harm(plan.executed)
        if guard is None and not _unverifiable(plan.executed):
            return "access_full", False
        if ctx.request_approval is None:
            return "deny", False
        title = HARM_GUARD_TITLES[guard] if guard is not None else UNVERIFIABLE_TITLE
        reason = HARM_GUARD_REASON if guard is not None else UNVERIFIABLE_REASON
        request = ApprovalRequest(
            tool=TOOL_NAME, title=title, detail=plan.executed,
            reasons=(reason, *dict.fromkeys(plan.reasons)), risk="high",
            offers_always=False, requires_owner_auth=True,
        )
        with ctx.timeout_exempt():
            decision = await ctx.request_approval(request)
        if decision in ("timeout", "undelivered"):
            return decision, True
        return ("once" if decision in ("once", "always") else "deny"), True

    def revoke_bridge(self) -> None:
        """Owner Stop: every outstanding `mac` ticket stops working at once."""
        self._tickets.revoke_all()

    def _bridge_read_only(self, argv: Any) -> bool:
        if self._home is None:
            return False
        try:
            assessment = self._classify(shlex.join(list(argv)), cwd=self._home,
                                        allowed_roots=self._roots, home=self._home,
                                        blocked=self._blocked)
        except Exception:  # noqa: BLE001 - unknown is not read-only
            return False
        return bool(assessment.read_only and assessment.confident)

    async def _approve_host(self, ctx: Any, host: str) -> bool:
        """Phase C: one card per unknown host per task (uploads ask)."""
        if ctx.request_approval is None:
            return False
        request = ApprovalRequest(
            tool=TOOL_NAME, title=f"Let the agent reach {host}", detail=host,
            reasons=(HOST_CARD_REASON,), risk="medium", offers_always=False,
            requires_owner_auth=False)
        with ctx.timeout_exempt():
            decision = await ctx.request_approval(request)
        return decision in ("once", "always")

    def _project_folders(self) -> tuple[list[str], list[str]] | None:
        """The folders of the project this run is bound to (any workspace but general the
        owner set up), inside a granted folder: (all of them, the editable ones), each sorted
        and empty when it has none (fail closed). None for general, a workspace never set
        up, or no access store: every granted folder, as before."""
        workspace = current_workspace()
        if self._access is None or workspace is None or workspace == GENERAL_WORKSPACE_ID \
                or not self._access.configured(workspace):
            return None  # general, and a project never set up, keep General's folders
        mode = self._access.mode_for(workspace)
        if mode is None:
            return None
        granted = [os.path.realpath(r) for r in self._roots]
        seen: set[str] = set()
        editable: set[str] = set()
        for folder in self._access.folders_for(workspace):
            real = os.path.realpath(folder.path)
            if not inside_any(real, granted):
                continue
            seen.add(real)
            if folder_mode(mode, read_only=folder.read_only) != AccessMode.READ_ONLY:
                editable.add(real)
        return sorted(seen), sorted(editable)

    def _write_scope(self) -> list[Path] | None:
        """Slice B: the folders this run's host shell may write, when its workspace narrows
        them: a project's editable folders (none when it has none). None: every granted
        folder. Reads are not narrowed on the host (the VM shell replaces it, Phase J)."""
        folders = self._project_folders()
        return [Path(path) for path in folders[1]] if folders is not None else None

    def _sent_visible_roots(self) -> list[str] | None:
        """Slice C: `visible_roots` for `shell.run`: a project's folders (its Read Only ones
        included), the only shared folders its VM run sees. None: every granted folder."""
        folders = self._project_folders()
        return folders[0] if folders is not None else None

    def _write_roots(self) -> list[Path]:
        """The folders a command is classified against (where it may write without an
        outside-write grant): the run's narrowed folders, else every granted folder."""
        scope = self._write_scope()
        return scope if scope is not None else list(self._roots)

    def _sent_write_roots(self) -> list[str] | None:
        """`write_roots` for `shell.run` (the app's sandbox writes only there); None keeps
        today's payload. Every run of a chat sends the same value, so the app's session
        isn't reset between them."""
        scope = self._write_scope()
        return [str(path) for path in scope] if scope is not None else None

    def _writes_another_workspace(self, targets: Sequence[str]) -> bool:
        """A project's run writes to (or around) a folder of another workspace."""
        workspace = current_workspace()
        if not targets or self._access is None or self._write_scope() is None:
            return False
        try:
            return any(self._access.holder_of(os.path.realpath(path), besides=workspace) is not None
                       for path in targets)
        except Exception:  # noqa: BLE001 - a store that can't answer refuses (fail closed)
            return True

    def _edit_roots(self, workspace: str | None) -> list[str]:
        """The folders an edit run may write: a workspace with folders, exactly its editable
        ones inside a granted folder (a folder marked Read Only never; none when all are);
        a workspace without folders (general), the granted folders as before."""
        roots = self._vm_roots()
        folders = (self._access.folders_for(workspace)
                   if self._access is not None and workspace is not None else [])
        chosen = (self._access.mode_for(workspace)
                  if self._access is not None and workspace and self._access.configured(workspace)
                  else None)
        if not folders:
            # A project the owner set up but left without folders changes nothing (fail
            # closed); general, and a workspace never chosen, keep the granted folders.
            return [] if chosen is not None and workspace != GENERAL_WORKSPACE_ID else roots
        mode = chosen or AccessMode.EDIT
        editable: set[str] = set()
        for folder in folders:
            if folder_mode(mode, read_only=folder.read_only) == AccessMode.READ_ONLY:
                continue
            real = os.path.realpath(folder.path)
            if any(real == r or real.startswith(r.rstrip("/") + "/") for r in roots) and vm_mount_point_ok(real):
                editable.add(real)
        return sorted(editable)

    def _vm_roots(self) -> list[str]:
        """The granted folders the app shares with the VM, as it computes them (real paths,
        sorted, never a guest system folder)."""
        return sorted({os.path.realpath(r) for r in self._roots
                       if vm_mount_point_ok(os.path.realpath(r))})

    async def _land(self, workspace_id: str, outcome: RunOutcome, *, run_id: str,
                    ctx: Any = None) -> str:
        registry = self._registry()
        held_workspace = registry.is_held(workspace_id)
        if held_edits() and not held_workspace:
            return "This version's copy has been closed. Its changes were not applied."
        if held_workspace:  # Session 3: recorded; lands only if chosen
            try:
                count = await asyncio.to_thread(
                    registry.record_held, workspace_id, outcome.vm_clones,
                    outcome.vm_changes or (), complete=not outcome.vm_changes_overflow)
            except ValueError:
                return ("This version changed too many files to keep; none of its changes "
                        "can land.")
            return (f"Changes stay in this version's own copy until you choose it "
                    f"({count} file{'s' if count != 1 else ''} so far).")
        task = current_task()
        task_id = task.task_id if task is not None else workspace_id
        changes = outcome.vm_changes or ()
        request_id = str(getattr(ctx, "request_id", "") or "")
        try:
            reports = await asyncio.to_thread(self._registry().land, workspace_id,
                                              outcome.vm_clones, changes, task_id, request_id)
        except Exception as exc:  # never lose the run's result over a landing failure
            logger.warning("shell: landing failed: %s", exc)
            return "Changes to your folders: none landed (the landing failed; nothing was changed)."
        if task is not None and task.recorder is not None:
            entries = journal_entries(reports, step=task.recorder.current_step(task.task_id))
            if entries:
                task.recorder.record_file_ops(task.task_id, entries)
        if self._audit is not None:
            with contextlib.suppress(Exception):
                self._audit("shell.vm_landing", {
                    "run_id": run_id,
                    "landed": sum(len(r.landed) for _, r in reports),
                    "refused": sum(len(r.refused) for _, r in reports),
                    "conflicts": sum(len(r.conflicts) for _, r in reports),
                })
        text = landing_text(reports, overflow=outcome.vm_changes_overflow)
        send = getattr(ctx, "send_event", None)
        if callable(send) and reports:
            # The owner's controls: undo per change, Keep Yours / Take Agent's per conflict.
            with contextlib.suppress(Exception):
                await send("landed", landing_event(
                    reports, run_id=run_id, session_id=str(getattr(ctx, "session_id", "")),
                    workspace_id=workspace_id, clones=outcome.vm_clones, summary=text,
                    request_id=request_id))
        return text

    async def release_held(self, workspace_id: str, *, task_id: str, run_id: str,
                           request_id: str, session_id: str,
                           send: Callable[[str, Any], Awaitable[bool]] | None,
                           expected: Mapping[str, Mapping[str, str]] | None = None
                           ) -> tuple[list[tuple[str, LandingReport]], str]:
        """Session 3: land the owner's chosen best-of-N variant the way ``_land`` lands a run:
        through the registry and the lander, audited, then the owner's ``shell.landed``
        controls (undo, conflicts). The variant's task journal isn't reachable from here."""
        registry = self._registry()
        clones = [{"root": root, "clone": clone}
                  for root, clone in registry.held_clones(workspace_id).items()]
        reports = await asyncio.to_thread(registry.release, workspace_id, task_id,
                                          request_id=request_id, expected=expected)
        if self._audit is not None:
            with contextlib.suppress(Exception):
                self._audit("shell.vm_landing", {
                    "run_id": run_id, "held": True,
                    "landed": sum(len(r.landed) for _, r in reports),
                    "refused": sum(len(r.refused) for _, r in reports),
                    "conflicts": sum(len(r.conflicts) for _, r in reports),
                })
        text = landing_text(reports)
        put_back = any(r.reason == CHANGED_AFTER_REVIEW for _, report in reports
                       for r in report.refused)
        if send is not None and reports and not put_back:
            with contextlib.suppress(Exception):
                await send("landed", landing_event(
                    reports, run_id=run_id, session_id=session_id, workspace_id=workspace_id,
                    clones=clones, summary=text, request_id=request_id))
        return reports, text

    # ------------------------------------------------------------------ planning

    def _plan(
        self, command: str, assessment: CommandAssessment, session: ShellSession, ctx: Any,
        *, timeout_s: int, background: bool,
    ) -> _Plan | str:
        """The run plan, or the refusal text for the model."""
        assert self._home is not None
        if assessment.refusal is not None:
            return assessment.refusal
        commands = simple_commands(command) or []
        # Rulings 76e/84b: an approved network run may serve, and SBPL can't keep a server on
        # loopback, so the card says other devices on the network can reach it.
        plan = _Plan(command=command, executed=command, assessment=assessment,
                     reasons=[r.replace("uses the network", NETWORK_CARD_TEXT, 1)
                              if r.startswith("uses the network") else r
                              for r in assessment.reasons])

        if assessment.sudo:
            if CAP_SUDO_TOUCH_ID not in ctx.client_capabilities:
                return SUDO_SETUP_TEXT
            argv, refusal = sudo_argv(command)
            if argv is None:
                return refusal or "This sudo command can't run."
            plan.privileged_argv = argv
            plan.executed = shlex.join(argv)
            plan.reasons.insert(0, ADMIN_COMMAND_REASON)
        elif assessment.hardened_command:
            plan.executed = assessment.hardened_command

        repo = repo_creation_writes(commands, cwd=session.cwd, home=self._home)
        if repo.undetermined:
            plan.reasons.append(
                f"can't tell which repository `{repo.undetermined}` changes, so the "
                "protected git files it may write stay blocked")
        if repo.creates:
            plan.reasons.append("creates a git repository")
        if repo.configures:
            plan.reasons.append("changes git configuration (.git/config)")
        # Ruling 77f: a `.git` grant only for one simple `git init <dir>` / `git clone <url>
        # <dir>`, run as argv; every other run keeps only exact `.git/config` paths.
        repo_paths = [p for p in repo.paths if os.path.basename(p).lower() != ".git"]
        # Ruling 77g (J1): an existing repository's protected paths (its config) only for
        # one simple git command run as argv with an allowlisted key.
        if repo_paths:
            config_run = git_config_run(command, repo_paths, roots=self._write_roots())
            if isinstance(config_run, GitConfigRun) and not assessment.sudo:
                plan.git_argv = config_run.argv
                plan.git_network = assessment.network
                repo_paths = list(config_run.paths)
            else:
                plan.reasons.append(str(config_run))
                repo_paths = []
        creation = git_creation(command, cwd=session.cwd, roots=self._write_roots(),
                                home=self._home)
        if isinstance(creation, GitCreation) and not assessment.sudo:
            plan.git_argv = creation.argv
            plan.git_network = creation.network
            git_dir = os.path.join(creation.dest, ".git")
            repo_paths += [creation.dest, git_dir] if (
                creation.clone or not os.path.lexists(creation.dest)) else [git_dir]
        elif isinstance(creation, str):
            plan.reasons.append(creation)
        plan.extra_write_paths = list(dict.fromkeys([*assessment.outside_writes, *repo_paths]))
        if background and (plan.extra_write_paths or plan.git_argv):
            return BACKGROUND_GRANT_REFUSAL
        # Ruling 77j (M2): never a grant inside a folder on the base PATH (the app refuses it).
        base_path = getattr(self._client, "base_path", "") or ""
        on_path = path_folder_grant(plan.extra_write_paths, home=self._home, base_path=base_path)
        if on_path is not None:
            return on_path
        if plan.extra_write_paths:
            shown = plan.extra_write_paths[:CARD_PATH_LIMIT]
            more = len(plan.extra_write_paths) - len(shown)
            plan.reasons.append("allows writes to: " + ", ".join(shown)
                                + (f" and {more} more" if more else ""))

        flagged, path_unknown = programs_from_writable_dirs(
            program_candidates(commands), path=session.path, cwd=session.cwd,
            roots=self._roots, home=self._home,
        )
        if flagged:
            plan.reasons.append(f"{WRITABLE_PROGRAM_REASON} ({', '.join(flagged)})")
        if path_unknown:
            plan.reasons.append(UNKNOWN_PATH_REASON)

        plan.allow_open = opens_app(commands)
        if plan.allow_open:
            plan.reasons.append(OPEN_REASON)
        # Ruling 82e: an elevated run won't see the session's exported variables.
        plan.elevated = (assessment.network or bool(plan.extra_write_paths) or plan.allow_open) \
            and not plan.privileged_argv and not plan.git_argv
        if plan.elevated and session.carried:
            for name in dict.fromkeys(_VAR_USE.findall(command)):
                if name in session.carried and name != "VIRTUAL_ENV":
                    plan.reasons.append(f"uses ${name}, which this run won't have (it starts from "
                                        "a clean environment)")
            if "VIRTUAL_ENV" in session.carried:
                plan.reasons.append("the activated virtualenv won't apply (this run starts "
                                    "from a clean environment)")
        if timeout_s > CARD_FREE_TIMEOUT_S:
            plan.reasons.append(f"runs up to {_minutes(timeout_s)} min")
        if background:
            plan.reasons.append(BACKGROUND_REASON)

        # A background job has no time limit: never card-free, never allow-listed (an
        # "Always" given to a short foreground run doesn't cover an unlimited one).
        plan.card_free = (
            assessment.read_only and assessment.confident and not assessment.sudo
            and not plan.extra_write_paths and not flagged and not path_unknown
            and timeout_s <= CARD_FREE_TIMEOUT_S and not background and not plan.allow_open
            and not repo.undetermined
        )
        plan.never_always = (
            not assessment.offers_always or assessment.sudo or bool(plan.extra_write_paths)
            or plan.allow_open or bool(flagged) or path_unknown or background
        )
        network = plan.git_network if plan.git_argv else assessment.network
        if network and os.environ.get("AI_AGENT_SHELL_HOST_SCOPED_NETWORK", "").lower() in {"1", "true", "yes"}:
            hosts = infer_network_hosts(command)
            if hosts is None or plan.privileged_argv or plan.allow_open:
                return ("Host-scoped network is enabled, but this command's destination hosts cannot be "
                        "determined safely. Nothing was run; there is no whole-network fallback.")
            plan.network_hosts = hosts
            plan.reasons = [r for r in plan.reasons if NETWORK_CARD_TEXT not in r]
            plan.reasons.append("network access only through an authenticated proxy to: " + ", ".join(sorted(hosts))
                                + "; private addresses and direct connections stay blocked")
        return plan

    async def _approve(self, plan: _Plan, ctx: Any, *, timeout_s: int) -> tuple[str, bool]:
        """``(decision, carded)``; decision is ``auto_read_only``, ``allow_store``,
        ``once``, ``always``, ``deny`` or (Ruling 82d, + addendum) ``timeout`` or
        ``undelivered``."""
        if plan.card_free:
            return "auto_read_only", False
        if (not plan.never_always and timeout_s <= CARD_FREE_TIMEOUT_S
                and self._allow_store is not None and self._allow_store.is_allowed(plan.command)):
            return "allow_store", False
        if ctx.request_approval is None:
            return "deny", False
        assessment = plan.assessment
        high = assessment.sudo or bool(plan.extra_write_paths)
        low = assessment.read_only and assessment.confident and not plan.never_always
        request = ApprovalRequest(
            tool=TOOL_NAME,
            title="Run administrator command" if assessment.sudo else "Run command",
            detail=plan.executed,
            reasons=tuple(dict.fromkeys(plan.reasons)),
            risk="high" if high else "low" if low else "medium",
            offers_always=not plan.never_always and self._allow_store is not None,
            requires_owner_auth=high,
        )
        with ctx.timeout_exempt():
            decision = await ctx.request_approval(request)
        if decision in ("timeout", "undelivered"):  # Ruling 82d (+ addendum): not "no"
            return decision, True
        return (decision if decision in ("once", "always") else "deny"), True

    def _remember_denied(self, request_id: str, command: str) -> None:
        """Ruling 76c: remember a denial for the rest of this prompt (bounded)."""
        self._denied.setdefault(request_id, set()).add(command)
        self._denied.move_to_end(request_id)
        while len(self._denied) > STICKY_DENY_PROMPTS:
            self._denied.popitem(last=False)

    # ------------------------------------------------------------------ results

    @staticmethod
    def _assessment_filter(assessment: Any) -> str | None:
        value = getattr(assessment, "output_filter", None)
        return value if isinstance(value, str) and value else None

    def _filter_fn(self, name: str) -> Callable[[str], tuple[str, int]] | None:
        if self._output_filters is not None:
            return self._output_filters.get(name)
        if name == GIT_SENSITIVE_FILTER:
            return _load_git_output_filter()
        return None

    @staticmethod
    def _no_output_text(outcome: RunOutcome) -> str:
        """Fail closed (Ruling 62h): no ``shell.done.output``, so no output at all."""
        if outcome.exit_code is None:
            return f"{NO_OUTPUT_TEXT} Exit status: none."
        return f"{NO_OUTPUT_TEXT} Exit status: {outcome.exit_code}."

    def _model_output(
        self, output: CollectedOutput, filter_name: str | None
    ) -> tuple[str, int | None, str | None]:
        """``shell.done.output`` → filter (Ruling 59) → ``redact`` (which strips control
        sequences first, Rulings 62h/62i) → error-preserving selection. Oversized
        legacy payloads retain the safe prefix/independent-ends overflow behavior.
        Returns (display text, omitted sections, safe text for per-chat retention).

        The app already stripped and redacted this text once; both run again here so a
        miss on either side alone never reaches the model."""
        limit = MODEL_OUTPUT_LIMIT
        overflowed = output.overflowed
        # Whole when it fit; after an overflow the two kept ends are not contiguous.
        head = output.head if overflowed else output.text()
        if filter_name is not None:
            fn = self._filter_fn(filter_name)
            if fn is None:
                return OUTPUT_WITHHELD, None, None
            # Section filtering needs the start of every section: after an overflow only
            # the head (a true prefix of the output) is filtered and shown.
            try:
                filtered, omitted = fn(head)
            except Exception as exc:
                logger.warning("shell output filter %s failed: %s", filter_name, exc)
                return OUTPUT_WITHHELD, None, None
            if not isinstance(filtered, str):
                return OUTPUT_WITHHELD, None, None
            count = omitted if isinstance(omitted, int) and not isinstance(omitted, bool) else 0
            if not overflowed:
                retained = redact(filtered)
                return select_for_model(retained, limit).text, count, retained
            note = (f"\n…[output cut here: {output.total_chars - len(output.head)} more "
                    "characters not shown]…")
            safe = cap_output(redact(filtered), limit - len(note)) + note
            return safe, count, safe
        if not overflowed:
            retained = redact(head)
            return select_for_model(retained, limit).text, None, retained
        # The middle was dropped as it arrived. Redact each kept end on its own; a secret
        # cut at a buffer edge lies far outside the part shown (the buffers are larger).
        marker_room = len(f"\n…[{output.total_chars} chars omitted]…\n")
        keep = max(0, (limit - marker_room) // 2)
        head = redact(head)[:keep]
        tail_text = redact(output.tail)
        tail = tail_text[len(tail_text) - keep:] if keep else ""
        omitted_chars = max(0, output.total_chars - len(head) - len(tail))
        safe = head + f"\n…[{omitted_chars} chars omitted]…\n" + tail
        return safe, None, safe

    def _result(
        self, outcome: RunOutcome, filter_name: str | None, *, background: bool,
        command: str = "", session: ShellSession | None = None,
    ) -> dict[str, Any]:
        if outcome.output is None:
            text, sections, retained = self._no_output_text(outcome), None, None
        elif filter_name is not None and outcome.output_has_gaps:
            # A selected body may have lost the diff header that identifies it as
            # sensitive. Never treat those fragments as a complete section stream.
            text, sections, retained = OUTPUT_GAPPED_WITHHELD, None, None
        else:
            text, sections, retained = self._model_output(outcome.output, filter_name)
        if session is not None and retained is not None:
            session.outputs.put(outcome.run_id, retained)
        no_job = (background and outcome.error is None and outcome.refused is None
                  and not outcome.stopped and outcome.background_pid is None)
        if no_job:
            # Ruling 82f: a job that already exited is reported, never as started.
            code = "none" if outcome.exit_code is None else str(outcome.exit_code)
            text = (BACKGROUND_EXITED_TEXT.format(code=code) + text
                    if outcome.background_exited else BACKGROUND_NO_JOB_TEXT)
        if background:
            ok = (outcome.error is None and outcome.refused is None and not no_job
                  and not outcome.stopped and not outcome.timed_out)
        else:
            ok = (outcome.error is None and outcome.refused is None and not outcome.timed_out
                  and not outcome.stopped and outcome.exit_code == 0)
        result: dict[str, Any] = {
            "ok": ok,
            "run_id": outcome.run_id,
            "exit_code": outcome.exit_code,
            "duration_ms": outcome.duration_ms,
            "cwd": outcome.cwd,
            "output": text,
            "timed_out": outcome.timed_out,
            "stopped": outcome.stopped,
            "summary": self._summary(outcome, background=background),
        }
        if (not background and outcome.output is not None and outcome.refused is None
                and text not in {OUTPUT_WITHHELD, OUTPUT_GAPPED_WITHHELD}):
            structured = parse_tool_output(command, text, outcome.exit_code)
            if structured is not None:
                result["structured"] = structured
        if outcome.refused is not None:
            result["refused"] = _app_text(outcome.refused)
        if outcome.error is not None:
            result["error"] = _app_text(outcome.error)
        signal_name = self._signal_name(outcome)
        if signal_name is not None:
            result["signal"] = signal_name  # Ruling 76g
        if outcome.truncated_bytes:
            result["truncated_bytes"] = outcome.truncated_bytes
        if outcome.output_truncated_bytes:
            result["output_truncated_bytes"] = outcome.output_truncated_bytes
        if outcome.output_omitted_bytes:
            result["output_omitted_bytes"] = outcome.output_omitted_bytes
        if outcome.hint:
            result["hint"] = _app_text(outcome.hint)
        if sections is not None:
            result["sensitive_sections_omitted"] = sections
        if background:
            result["background"] = True
            if not no_job:
                result["job_id"] = outcome.run_id
            if outcome.log_path:
                result["log_path"] = outcome.log_path
        return result

    @staticmethod
    def _signal_name(outcome: RunOutcome) -> str | None:
        """Ruling 76g: the signal that ended a timed-out or stopped run, by name."""
        if outcome.signal is None or not (outcome.timed_out or outcome.stopped or outcome.background_exited):
            return None
        try:
            return _signal.Signals(outcome.signal).name
        except ValueError:
            return f"signal {outcome.signal}"

    @staticmethod
    def _summary(outcome: RunOutcome, *, background: bool) -> str:
        """Card preview. Backend/app text only: never the command's output, which the
        model controls (it could otherwise spoof the app's sudo setup trigger)."""
        seconds = outcome.duration_ms / 1000
        if outcome.error is not None:
            return _app_text(outcome.error)[:200]
        if outcome.refused is not None:
            return f"Refused: {_app_text(outcome.refused)}"[:200]
        if background and outcome.background_pid is None and not outcome.stopped:
            if outcome.background_exited:
                code = "none" if outcome.exit_code is None else outcome.exit_code
                return f"Background command exited immediately (code {code})"
            return "No background job started"
        if background:
            return f"Started in the background (job {outcome.run_id})"
        name = ShellPlugin._signal_name(outcome)
        how = f" ({name})" if name else ""
        if outcome.timed_out:
            return f"Timed out · {seconds:.1f} s{how}"
        if outcome.stopped:
            return f"Stopped · {seconds:.1f} s{how}"
        if outcome.exit_code is None:
            return f"Finished · {seconds:.1f} s"
        return f"Exit {outcome.exit_code} · {seconds:.1f} s"

    # ------------------------------------------------------------------ audit

    def _log(self, data: dict[str, Any]) -> bool:
        """Write one audit record; False when it couldn't be written."""
        if self._audit is None:
            return False
        try:
            self._audit("shell", data)
        except Exception as exc:  # the audit logger raises on disk errors
            logger.warning("shell audit failed: %s", exc)
            return False
        return True

    def _audit_decision(
        self, ctx: Any, command: str, assessment: CommandAssessment | None, decision: str,
        plan: _Plan | None, *, run_id: str | None = None, background: bool = False,
        timeout_s: int | None = None,
    ) -> bool:
        """Before anything runs: the hash of the command, never its text. Returns whether
        the record was written (a run must not start without it)."""
        written = self._log({
            "phase": "decision",
            "request_id": str(ctx.request_id),
            "session_id": str(ctx.session_id),
            "run_id": run_id,
            "command_sha256": _sha256(command),
            "command_chars": len(command),
            "decision": decision,
            "read_only": assessment.read_only if assessment else None,
            "confident": assessment.confident if assessment else None,
            "network": assessment.network if assessment else None,
            "sudo": assessment.sudo if assessment else None,
            "outside_writes": len(assessment.outside_writes) if assessment else 0,
            "extra_write_paths": len(plan.extra_write_paths) if plan else 0,
            "background": background,
            "timeout_s": timeout_s,
        })
        if written and run_id:
            _record_command(command, decision, run_id=run_id, background=background,
                            timeout_s=timeout_s)
        return written

    @staticmethod
    def _outcome_name(outcome: RunOutcome) -> str:
        if outcome.error is not None and outcome.error.startswith(DISCONNECTED_TEXT):
            return "disconnected"
        if outcome.timed_out:
            return "timeout"
        if outcome.stopped:
            return "stopped"
        if outcome.refused is not None:
            return "refused"
        if outcome.error is not None:
            return "error"
        return "completed"

    def _audit_done(self, command: str, outcome: RunOutcome, *,
                    outcome_name: str | None = None) -> None:
        self._log({
            "phase": "done",
            "outcome": outcome_name or self._outcome_name(outcome),
            "run_id": outcome.run_id,
            "command_sha256": _sha256(command),
            "exit_code": outcome.exit_code,
            "duration_ms": outcome.duration_ms,
            "timed_out": outcome.timed_out,
            "stopped": outcome.stopped,
            "refused": outcome.refused is not None,
            "error": outcome.error is not None,
            # Whether the app returned shell.done.output; its size, never its text.
            "output_returned": outcome.output is not None,
            "output_chars": outcome.output.total_chars if outcome.output is not None else 0,
            "output_truncated_bytes": outcome.output_truncated_bytes,
            "git_quarantined": outcome.git_quarantined,  # Ruling 77e
        })
        _finish_command(outcome, outcome_name or self._outcome_name(outcome))


# -- Receipts (docs/backend-plan/03 §6.3.4): the task's commands, as host facts --------------

_RECEIPT_DECISIONS: frozenset[str] = frozenset(get_args(CommandDecision))
_NOT_RUN_DECISIONS = frozenset({"refused", "plan_mode_blocked", "no_engine", "classifier_error"})
# Runs that started in the background, until their end is recorded (bounded: a start without
# an end never grows it past the cap).
_BACKGROUND_RUNS: dict[str, None] = {}
_BACKGROUND_RUNS_CAP = 256


def _receipt_recorder() -> tuple[str, Any] | None:
    task = current_task()
    recorder = getattr(task, "recorder", None) if task is not None else None
    return (task.task_id, recorder) if task is not None and recorder is not None else None


def _receipt_decision(decision: str) -> CommandDecision:
    if decision in _RECEIPT_DECISIONS:
        return cast(CommandDecision, decision)
    if decision == "sticky_deny":
        return "deny"
    if decision == "job_log_read":
        return "auto_read_only"
    return "refused"  # batch_refused, batch_stopped, batch_revalidation_refused: never ran


def _record_command(command: str, decision: str, *, run_id: str, background: bool,
                    timeout_s: int | None) -> None:
    if (found := _receipt_recorder()) is None:
        return
    task_id, recorder = found
    if background:
        _BACKGROUND_RUNS[run_id] = None
        while len(_BACKGROUND_RUNS) > _BACKGROUND_RUNS_CAP:
            _BACKGROUND_RUNS.pop(next(iter(_BACKGROUND_RUNS)))
    mapped = _receipt_decision(decision)
    status: CommandStatus = ("denied" if mapped == "deny" else "notRun" if mapped in _NOT_RUN_DECISIONS
                             else "running")
    try:
        recorder.record_command(task_id, CommandEntry(
            run_id=run_id, command=command, command_truncated=False, cwd="", decision=mapped,
            status=status, step=recorder.current_step(task_id),
            started_at_ms=int(time.time() * 1000), background=background, timeout_s=timeout_s))
    except Exception:  # a receipt must never stop a command's audit path
        logger.warning("Command receipt entry was not recorded")


def _finish_command(outcome: RunOutcome, name: str) -> None:
    """How it ended, in host words only: the app's own refused or error text is never kept.
    Only a completed run with exit 0, or a background start, reads ok: a cancel, a missing exit
    code or an ending this code doesn't know never does (security review)."""
    background = outcome.run_id in _BACKGROUND_RUNS
    _BACKGROUND_RUNS.pop(outcome.run_id, None)
    if (found := _receipt_recorder()) is None:
        return
    task_id, recorder = found
    status: CommandStatus
    note: str | None = None
    if name == "completed" and background and outcome.exit_code is None:
        status, note = "ok", "Started in the background"
    elif name == "refused":
        status, note = "notRun", "The app refused to run it"
    elif name == "error":
        status, note = "fail", "The app didn't return a result"
    elif name == "timeout":
        status, note = "fail", "Timed out"
    elif name == "stopped":
        status = "stopped"
    elif name == "disconnected":
        status, note = "stopped", "The app disconnected"
    elif name == "completed":
        status = "ok" if outcome.exit_code == 0 else "fail"
    else:  # "cancelled", or an ending added later: stopped, never ok
        status = "stopped"
    try:
        recorder.finish_command(task_id, outcome.run_id, CommandUpdate(
            status=status, exit_code=outcome.exit_code, duration_ms=int(outcome.duration_ms or 0),
            note=note, timed_out=name == "timeout"))
    except Exception:
        logger.warning("Command receipt end was not recorded")


# Programs that behave the same in the agent's Linux VM (GNU/busybox) as the task expects
# for a read-only run. macOS-only tools (mdfind, defaults, plutil, open, …) and tools whose
# flags differ between BSD and GNU (stat, date, ls -G, md5, …) stay on the host.
VM_PORTABLE_PROGRAMS = frozenset({
    "cat", "head", "tail", "wc", "grep", "egrep", "fgrep", "rg", "find", "sort", "uniq", "cut",
    "tr", "diff", "cmp", "file", "du", "jq", "git", "echo", "printf", "pwd", "basename",
    "dirname", "realpath", "nl", "tac", "rev", "comm", "join", "paste", "fold", "seq", "true",
    "false", "test", "[", "awk", "md5sum", "sha256sum", "sha1sum", "od", "uname", "id",
    "whoami", "which", "python3", "node",
})
READ_ONLY_MODE_TEXT = (
    "This workspace is Read Only: the owner allows only reading here, so nothing was run. "
    "Ask the owner to switch it to Edit Approved Files or Full Access.")
READ_ONLY_FOLDER_TEXT = (
    "That folder is Read Only: the owner allows only reading there, so nothing was run. Ask "
    "the owner to make it editable.")
EDIT_OUTSIDE_TEXT = (
    "This workspace allows edits only inside its own folders; this command writes outside them, "
    "so nothing was run. Ask the owner to add that folder to this workspace or switch to Full "
    "Access.")
OTHER_WORKSPACE_TEXT = (
    "Not run: this command would change a folder that belongs to another project. A project's "
    "agent changes only its own folders, in every access mode; work on that folder from its "
    "own project.")
WRITE_ROOTS_UNAVAILABLE = (
    "Shell commands in a project are unavailable because this app can't keep their changes "
    "inside the project's folders. Update the app and backend together; nothing was run.")
EDIT_ADMIN_TEXT = (
    "Administrator commands need Full Access; this workspace allows edits inside its folder "
    "only, so nothing was run.")
HELD_EDIT_TEXT = (
    "A Best-of-N version changes files only in its own copy in the agent's environment; this "
    "command can't run there, so nothing was run.")
HELD_MAC_TEXT = (
    "A Best-of-N version works only in its own copy, so it can't use `mac`; nothing was run.")
NO_EDITABLE_FOLDER_TEXT = (
    "This workspace has no folder the agent may change (none added, or all Read Only), so "
    "nothing was run. Ask the owner to add a folder or make one editable.")
EDIT_UNAVAILABLE_TEXT = (
    "The agent's environment is unavailable, and edits without approval run only there (with "
    "undo), so nothing was run.")
HARM_GUARD_REASON = "Full Access still asks for Touch ID before this kind of action"
UNVERIFIABLE_TITLE = "Run code the agent can't check"
UNVERIFIABLE_REASON = (
    "Full Access still asks for Touch ID when a command runs code the agent can't read "
    "(inline scripts, AppleScript, command substitution or a pipe into a shell), since it "
    "could make a purchase, send a message or read a credential")
#: Fail closed in Full Access: the harm guards read command text, so code they can't see
#: into (inline interpreter code, AppleScript, substitution, a pipe into a shell) asks.
_UNVERIFIABLE = re.compile(
    r"(?:^|[;&|(\s])(?:sh|bash|zsh|dash|ksh|fish|python3?|node|perl|ruby|php|osascript|"
    r"swift|deno|bun)\b[^;&|]*\s-(?:c|e|-eval|-command)\b"
    r"|(?:^|[;&|(\s])(?:eval|osascript|source|\.)\s"
    r"|\|\s*(?:sudo\s+)?(?:sh|bash|zsh|dash|python3?|node|perl|ruby)\b"
    r"|(?:^|[;&|(]\s*)[$`]")


def _unverifiable(command: str) -> bool:
    return bool(_UNVERIFIABLE.search(command))


HARM_GUARD_TITLES = {
    HarmGuard.PURCHASE: "Make a purchase", HarmGuard.SEND: "Send a message or email",
    HarmGuard.CREDENTIAL: "Use a password or credential",
}


#: Clone-and-land: tools an approved edit may use in the VM (GNU/busybox behave as the task
#: expects). git stays on the host (the VM has no git identity, and .git writes are
#: protected anyway); anything networked is already excluded by the classifier.
VM_EDIT_PROGRAMS = (VM_PORTABLE_PROGRAMS - {"git"}) | frozenset({
    "sed", "mkdir", "touch", "cp", "mv", "rm", "rmdir", "tee", "make", "patch", "tar", "gzip",
    "gunzip", "zcat", "bash", "sh", "chmod", "ln", "xargs", "sort", "split", "truncate",
    "mac",  # Phase F: the bridge; each call is ticketed and routed by the owner's mode
})
_MAC_WORD = re.compile(r"(?:^|[\s;&|(/])mac(?:\s|$)")
_VM_SEPARATORS = {";", "&&", "||", "|", "&", "(", ")", "|&"}
_GUEST_SYSTEM_TOPS = frozenset({"bin", "sbin", "etc", "dev", "proc", "sys", "lib", "usr", "tmp",
                                "root", "var", "run"})


def vm_mount_point_ok(path: str) -> bool:
    """The app's LaneProtocol.isValidMountPoint: never over the guest's own system folders."""
    if not path.startswith("/") or len(path) < 2 or any(ord(c) < 0x20 or ord(c) == 0x7F for c in path):
        return False
    return path.strip("/").split("/")[0] not in _GUEST_SYSTEM_TOPS


#: Phase C: tools a networked command may use in the VM (through its egress proxy).
VM_NETWORK_PROGRAMS = VM_EDIT_PROGRAMS | frozenset({"curl", "wget", "pip", "pip3", "npm", "npx",
                                                    "apk"})
HOST_CARD_REASON = (
    "A command in the agent's environment wants to reach this site. Package mirrors are always "
    "allowed; other sites ask once per task, since the agent could send them your data")


#: Phase D: installs into the agent's own environment (kept between tasks), run as the VM's
#: privileged lane after a disk snapshot. Only one plain install of named packages: the
#: command that runs is rebuilt from these checked words, never the model's raw text.
_INSTALL_PROGRAMS: dict[tuple[str, str], frozenset[str]] = {
    ("apk", "add"): frozenset({"--no-cache", "-q", "--quiet", "-U", "--update-cache", "--upgrade",
                               "-u"}),
    ("pip", "install"): frozenset({"-q", "--quiet", "-U", "--upgrade", "--no-deps",
                                   "--no-cache-dir", "--pre"}),
    ("pip3", "install"): frozenset({"-q", "--quiet", "-U", "--upgrade", "--no-deps",
                                    "--no-cache-dir", "--pre"}),
    ("npm", "install"): frozenset({"-g", "--global", "--no-fund", "--no-audit", "--silent"}),
    ("npm", "i"): frozenset({"-g", "--global", "--no-fund", "--no-audit", "--silent"}),
}
#: Package names per manager (no paths, URLs or archives anywhere).
_PACKAGE_GRAMMAR = {
    # PEP 508 name, optional version spec
    "pip": re.compile(r"[A-Za-z0-9](?:[A-Za-z0-9._-]*[A-Za-z0-9])?"
                      r"(?:(?:==|>=|<=|~=|!=|>|<)[A-Za-z0-9.*+!]+)?"),
    # (@scope/)name(@version); '/' only after a leading @scope
    "npm": re.compile(r"(?:@[a-z0-9][a-z0-9._-]*/)?[a-z0-9][a-z0-9._-]*(?:@[A-Za-z0-9.^~*-]+)?"),
    "apk": re.compile(r"[A-Za-z0-9][A-Za-z0-9._+-]*(?:=[A-Za-z0-9._-]+)?"),
}
_INSTALL_SAFE = re.compile(r"[A-Za-z0-9 @._+=<>~^*!/:-]+")
_ARCHIVE_SUFFIXES = (".whl", ".tar.gz", ".tgz", ".zip", ".tar", ".apk")


class _HeldLock:
    """An acquired asyncio.Lock that can be released early, once (Phase I2)."""

    def __init__(self, lock: asyncio.Lock) -> None:
        self._lock = lock
        self._held = False

    async def acquire(self) -> None:
        await self._lock.acquire()
        self._held = True

    def release(self) -> None:
        if self._held:
            self._held = False
            self._lock.release()


class _InstallRun(Exception):
    """Internal: this VM run installs into the environment (no workspace)."""


def install_argv(command: str) -> list[str] | None:
    """The checked argv of one plain install of named packages, else None. The argv joined
    back must equal the command (whitespace collapsed), so the card shows what runs."""
    if not _INSTALL_SAFE.fullmatch(command.strip(" ")):
        return None  # no newlines, comments, quotes, $, `, ;, &, |, redirections
    try:
        lexer = shlex.shlex(command, posix=True, punctuation_chars=True)
        lexer.whitespace_split = True
        words = list(lexer)
    except ValueError:
        return None
    if len(words) < 3 or len(words) > 64:
        return None
    allowed = _INSTALL_PROGRAMS.get((words[0], words[1]))
    if allowed is None:
        return None
    flags = [w for w in words[2:] if w.startswith("-")]
    packages = [w for w in words[2:] if not w.startswith("-")]
    if not packages or any(flag not in allowed for flag in flags):
        return None
    grammar = _PACKAGE_GRAMMAR["npm" if words[0] == "npm" else "apk" if words[0] == "apk" else "pip"]
    if any(not grammar.fullmatch(name) or name.lower().endswith(_ARCHIVE_SUFFIXES)
           or ".." in name for name in packages):
        return None
    if shlex.join(words) != " ".join(command.split()):
        return None
    if words[0] == "npm" and not ({"-g", "--global"} & set(flags)):
        return None  # a project-local npm install writes the folder: an ordinary edit
    return words


def is_install_command(command: str) -> bool:
    return install_argv(command) is not None


def vm_network_portable(command: str) -> bool:
    return _programs_within(command, VM_NETWORK_PROGRAMS)


def _proxy_spec(handle: ProxyHandle | None) -> dict[str, Any] | None:
    if handle is None:
        return None
    url = urlsplit(handle.url)
    return {"port": handle.port, "user": url.username, "password": url.password}


def _vm_edit_enabled() -> bool:
    """Launch flag AI_AGENT_VM_EDIT=0 keeps every edit on the host engine (A-17: launch env)."""
    return os.environ.get("AI_AGENT_VM_EDIT", "1").strip().lower() not in {"0", "false", "no"}


def _workspace_id(ctx: Any) -> str:
    """One workspace per task; the request id when no task is bound."""
    task = current_task()
    if task is not None:
        return task.task_id
    raw = str(getattr(ctx, "request_id", "") or "request")
    return "req-" + re.sub(r"[^A-Za-z0-9._-]", "-", raw)[:100]


def workspaces_base(home: Path) -> Path:
    """The app's workspace clones (ClonedWorkspace.defaultBase)."""
    return home / "Library" / "Caches" / "com.aiagent.AIAgentApp" / "workspaces"


def vm_edit_portable(command: str) -> bool:
    """True when every program the command runs is in VM_EDIT_PROGRAMS."""
    return _programs_within(command, VM_EDIT_PROGRAMS)


def vm_portable(command: str) -> bool:
    """True when every program the command runs is in VM_PORTABLE_PROGRAMS."""
    return _programs_within(command, VM_PORTABLE_PROGRAMS)


def _programs_within(command: str, allowed: frozenset[str]) -> bool:
    import shlex
    lexer = shlex.shlex(command.replace("\n", ";"), posix=True, punctuation_chars=True)
    lexer.whitespace_split = True
    try:
        words = list(lexer)
    except ValueError:
        return False
    programs: list[str] = []
    at_start = True
    for word in words:
        if word in _VM_SEPARATORS:
            at_start = True
        elif at_start:
            if "=" in word.split("/", 1)[0]:
                return False  # environment assignments: keep the host's semantics
            programs.append(word.rsplit("/", 1)[-1])
            at_start = False
    return bool(programs) and all(p in allowed for p in programs)
