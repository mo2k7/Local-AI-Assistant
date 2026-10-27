"""The backend side of the shell IPC (docs/shell-protocol.md).

One run: the backend sends ``shell.run`` (a ``system`` lifecycle event, domain
``"shell"``), the app streams ``shell.output`` and ends with exactly one ``shell.done``.
The backend can send ``shell.stop`` (a run or a background job) and ``shell.end`` (the
chat ended: kill everything of that session).

The backend keeps the owning app connection, the cwd/PATH needed for classification
(Ruling 56), background jobs, and a bounded per-chat cache of filtered/redacted recent
output. The app owns shell execution; this client correlates messages and snapshots.

Robustness rules:

* A run waits at most ``timeout_s + done_grace_s`` (background: ``background_start_s +
  done_grace_s``) for ``shell.done``. Then it sends ``shell.stop``, waits
  ``stop_wait_s`` more, and reports a timeout either way.
* An app disconnect, ``forget_client`` (connection closed) or ``end_session`` ends a
  waiting run with an error result; cancelling the prompt sends ``shell.stop`` and
  re-raises.
* Messages for unknown or finished runs, from another connection, with a repeated
  ``seq`` or after ``shell.done`` are ignored.
* The model's text comes only from ``shell.done.output``: the app's one redaction pass
  over the run's raw output (Ruling 62h). Streamed ``shell.output`` chunks are the
  drawer's best-effort live view; they are checked (run, connection, ``seq``) and
  counted, never kept, so they can't reach the model. A ``shell.done`` without a valid
  ``output`` string leaves the outcome without output (the plugin fails closed).
* The ``output`` kept per run is bounded: its first and last ``output_keep_chars``
  characters and a total count.
"""

from __future__ import annotations

import asyncio
import dataclasses
import logging
import os
import re
import time
import uuid
from collections import OrderedDict
from collections.abc import Awaitable, Callable, Mapping, Sequence
from dataclasses import dataclass, field
from typing import Any

from .egress_proxy import ProxyHandle
from .output_store import OutputStore

logger = logging.getLogger(__name__)

SendFn = Callable[[str, dict[str, Any]], Awaitable[bool]]

DEFAULT_DONE_GRACE_S = 15.0  # app-side kill (2 s grace) + fresh shell + transport slack
DEFAULT_STOP_WAIT_S = 5.0
DEFAULT_BACKGROUND_START_S = 30.0
DEFAULT_MAX_SESSIONS = 32
# The app bounds its selected wire output to 4 MB UTF-8. Keep that whole string
# contiguous so section filters and diagnostic selection do not lose its middle.
DEFAULT_OUTPUT_KEEP_CHARS = 2_000_000
MAX_JOBS_PER_SESSION = 50
_MAX_PATH_CHARS = 65_536
_MAX_CWD_CHARS = 4_096
_CONTROL_SEND_TIMEOUT_S = 2.0
_ENV_NAME = re.compile(r"[A-Za-z_][A-Za-z0-9_]{0,127}")


#: Ruling 76f: what the model gets when the app disconnects while a run is waiting.
DISCONNECTED_TEXT = "The app disconnected; the command's outcome is unknown"


def new_run_id() -> str:
    return f"shell-{uuid.uuid4()}"


class _RunAborted(Exception):
    """A waiting run ended without ``shell.done`` (disconnect, chat ended)."""


@dataclass
class CollectedOutput:
    """Bounded output of one run: a head, a tail and how much arrived in total."""

    keep: int = DEFAULT_OUTPUT_KEEP_CHARS
    head: str = ""
    tail: str = ""
    total_chars: int = 0
    _tail_parts: list[str] = field(default_factory=list)
    _tail_len: int = 0

    @property
    def overflowed(self) -> bool:
        return self.total_chars > len(self.head) + len(self.tail)

    def append(self, text: str) -> None:
        if not text:
            return
        self.total_chars += len(text)
        room = self.keep - len(self.head)
        if room > 0 and not self._tail_parts and not self.tail:
            self.head += text[:room]
            text = text[room:]
        if not text:
            return
        self._tail_parts.append(text)
        self._tail_len += len(text)
        if self._tail_len > 2 * self.keep:
            self._trim_tail()

    def _trim_tail(self) -> None:
        joined = self.tail + "".join(self._tail_parts)
        self.tail = joined[-self.keep:] if self.keep > 0 else ""
        self._tail_parts = []
        self._tail_len = len(self.tail)

    def finish(self) -> None:
        if self._tail_parts or len(self.tail) > self.keep:
            self._trim_tail()

    def text(self) -> str:
        """Everything kept (only the whole output when nothing overflowed)."""
        self.finish()
        return self.head + self.tail


_MAX_VM_CHANGES = 50_000


def _dict_list(value: Any, limit: int) -> tuple[Mapping[str, Any], ...] | None:
    """A JSON list of objects (bounded), else None."""
    if not isinstance(value, list):
        return None
    return tuple(item for item in value[:limit] if isinstance(item, dict))


@dataclass(frozen=True)
class RunOutcome:
    """How one run ended, from the app's ``shell.done`` (or the backend's own failure)."""

    run_id: str
    # The app's redacted model text (shell.done ``output``), bounded; None when no valid
    # ``output`` arrived (no shell.done, or one without the field). Never the stream.
    output: CollectedOutput | None = None
    exit_code: int | None = None
    duration_ms: int = 0
    cwd: str = ""
    timed_out: bool = False
    stopped: bool = False
    refused: str | None = None
    truncated_bytes: int = 0
    output_truncated_bytes: int = 0  # raw bytes the app left out of ``output``
    output_has_gaps: bool = False  # selected fragments cannot undergo section filtering
    output_omitted_bytes: int = 0  # redacted bytes omitted by app-side selection
    streamed_chars: int = 0  # characters of accepted shell.output chunks (count only)
    hint: str | None = None
    background_pid: int | None = None
    log_path: str | None = None
    log_device: int | None = None
    log_inode: int | None = None
    error: str | None = None  # the backend could not get a result from the app
    git_quarantined: int = 0  # Ruling 77e: unsafe new .git folders the app moved aside
    # Ruling 82f: a background run whose job had already exited when the app looked for
    # it (``exit_code`` is then the job's own, ``output`` the end of its log).
    background_exited: bool = False
    signal: int | None = None  # Ruling 76g: the signal that ended a timed-out/stopped run
    # Clone-and-land: set (possibly empty) only when a ``vm: "edit"`` run executed in the
    # VM; None means the host engine ran it and there is nothing to land.
    vm_changes: tuple[Mapping[str, Any], ...] | None = None
    vm_clones: tuple[Mapping[str, Any], ...] = ()
    vm_changes_overflow: bool = False


@dataclass
class ShellJob:
    command: str
    started_at: float
    running: bool | None = True
    exit_code: int | None = None
    signal: int | None = None
    reported_end: bool = False
    output_filter: str | None = None
    pid: int | None = None
    log_path: str | None = None
    log_device: int | None = None
    log_inode: int | None = None


@dataclass
class ShellSession:
    """What the backend knows about one chat's shell (owned by one app connection)."""

    session_id: str
    client_address: str
    cwd: str
    # The PATH the app runs commands with; None when unknown (see programs_from_writable_dirs).
    path: str | None
    lock: asyncio.Lock = field(default_factory=asyncio.Lock)
    jobs: OrderedDict[str, ShellJob] = field(default_factory=OrderedDict)
    outputs: OutputStore = field(default_factory=OutputStore)
    egress: dict[str, ProxyHandle] = field(default_factory=dict, repr=False)
    send_control: SendFn | None = None
    last_used: float = field(default_factory=time.monotonic)
    # Ruling 82e: names (never values) of the variables the app's session carries.
    carried: frozenset[str] = frozenset()


@dataclass
class _Run:
    run_id: str
    session_id: str
    client_address: str
    future: asyncio.Future[dict[str, Any]]
    streamed_chars: int = 0  # the drawer stream is counted, never kept (Ruling 62h)
    last_seq: int = -1  # seq is a strictly increasing integer from 0 (or 1)
    owner_stopped: bool = False


def _int(value: Any, default: int | None = None) -> int | None:
    if isinstance(value, bool) or not isinstance(value, int):
        return default
    return value


def _flag(value: Any) -> bool:
    return value is True


def _text(value: Any, limit: int = 4_096) -> str | None:
    if not isinstance(value, str) or not value or "\x00" in value:
        return None
    return value[:limit]


class ShellSessionClient:
    """Correlates ``shell.*`` messages with the runs and sessions waiting for them."""

    def __init__(
        self,
        *,
        home: str,
        base_path: str,
        allowed_roots: Sequence[str],
        hard_denied_writes: Sequence[str] = (),
        done_grace_s: float = DEFAULT_DONE_GRACE_S,
        stop_wait_s: float = DEFAULT_STOP_WAIT_S,
        background_start_s: float = DEFAULT_BACKGROUND_START_S,
        max_sessions: int = DEFAULT_MAX_SESSIONS,
        output_keep_chars: int = DEFAULT_OUTPUT_KEEP_CHARS,
        poll_s: float = 0.5,
    ) -> None:
        self.home = home
        self.base_path = base_path
        self.allowed_roots = [str(r) for r in allowed_roots]
        self.hard_denied_writes = tuple(hard_denied_writes)
        self._done_grace_s = done_grace_s
        self._stop_wait_s = stop_wait_s
        self._background_start_s = background_start_s
        self._max_sessions = max(1, max_sessions)
        self._keep = max(0, output_keep_chars)
        self._poll_s = poll_s
        self._sessions: OrderedDict[str, ShellSession] = OrderedDict()
        self._runs: dict[str, _Run] = {}
        self._tasks: set[asyncio.Task[None]] = set()

    # ------------------------------------------------------------------ sessions

    def session(self, session_id: str, client_address: str) -> ShellSession:
        """The chat's shell state; created fresh (home, base PATH) on first use or when
        another app connection takes the chat over."""
        existing = self._sessions.get(session_id)
        if existing is not None and existing.client_address == client_address:
            existing.last_used = time.monotonic()
            self._sessions.move_to_end(session_id)
            return existing
        if existing is not None:
            self._revoke_proxies(existing)
        fresh = ShellSession(session_id=session_id, client_address=client_address,
                             cwd=self.home, path=self.base_path)
        self._sessions[session_id] = fresh
        self._sessions.move_to_end(session_id)
        self._evict(keep=session_id)
        return fresh

    def existing_session(self, session_id: str) -> ShellSession | None:
        """The chat's shell state if it exists (never creates one)."""
        return self._sessions.get(session_id)

    def _evict(self, *, keep: str) -> None:
        """End the least recently used chats beyond the bound (never a busy one, never
        the one being returned)."""
        excess = len(self._sessions) - self._max_sessions
        for sid, candidate in list(self._sessions.items()):
            if excess <= 0:
                return
            if sid == keep or candidate.lock.locked():
                continue
            excess -= 1
            self._spawn(self.end_session(sid))

    def _spawn(self, coro: Awaitable[None]) -> None:
        task: asyncio.Task[None] = asyncio.ensure_future(coro)
        self._tasks.add(task)
        task.add_done_callback(self._tasks.discard)

    @staticmethod
    async def _drain_proxy(proxy: ProxyHandle) -> None:
        try:
            await proxy.close()
        except Exception:
            # Never log exception text from an object containing proxy credentials.
            logger.warning("shell egress cleanup failed after capability revocation")

    def _revoke_proxy(self, session: ShellSession, run_id: str) -> None:
        if (proxy := session.egress.pop(run_id, None)) is not None:
            proxy.close_now()
            self._spawn(self._drain_proxy(proxy))

    def _revoke_proxies(self, session: ShellSession) -> None:
        for run_id in tuple(session.egress):
            self._revoke_proxy(session, run_id)

    async def end_session(self, session_id: str) -> None:
        """The chat ended: fail its waiting runs and tell the app (``shell.end``)."""
        session = self._sessions.pop(session_id, None)
        if session is not None:
            self._revoke_proxies(session)
        self._abort_runs(lambda run: run.session_id == session_id,
                         "The chat ended, so its shell was closed.")
        if session is None or session.send_control is None:
            return
        await self._send_quietly(session.send_control, "end", {"session_id": session_id})

    def forget_client(self, client_address: str) -> None:
        """An app connection closed: its sessions and waiting runs are gone. The app ends
        its shells when it loses the backend, so fresh state on both sides stays in sync."""
        for sid in [s for s, v in self._sessions.items() if v.client_address == client_address]:
            if (session := self._sessions.pop(sid, None)) is not None:
                self._revoke_proxies(session)
        self._abort_runs(lambda run: run.client_address == client_address,
                         DISCONNECTED_TEXT + ".")

    def _abort_runs(self, match: Callable[[_Run], bool], message: str) -> None:
        for run in list(self._runs.values()):
            if match(run) and not run.future.done():
                run.future.set_exception(_RunAborted(message))
                # Mark it read: on a disconnect the prompt waiting for it is cancelled
                # next, and nobody would, so asyncio would log an unretrieved exception.
                # A waiter that is still there gets it from result() as before.
                run.future.exception()

    # ------------------------------------------------------------------ runs

    async def run(
        self,
        session: ShellSession,
        *,
        command: str,
        timeout_s: float,
        background: bool,
        send_event: SendFn,
        send_control: SendFn,
        client_connected: Callable[[], bool],
        extra_write_paths: Sequence[str] = (),
        allow_network: bool = False,
        allow_open: bool = False,
        privileged_argv: Sequence[str] = (),
        git_argv: Sequence[str] = (),
        env_overrides: Mapping[str, str] | None = None,
        may_change_env: bool = True,
        vm: bool | str = False,
        vm_workspace: Mapping[str, Any] | None = None,
        vm_proxy: Mapping[str, Any] | None = None,
        vm_install: bool = False,
        mac_tickets: Sequence[Mapping[str, Any]] = (),
        run_id: str | None = None,
        log_read_job_id: str | None = None,
        egress: ProxyHandle | None = None,
        write_roots: Sequence[str] | None = None,
        visible_roots: Sequence[str] | None = None,
    ) -> RunOutcome:
        """Send one ``shell.run`` and wait for its ``shell.done`` (see the module rules).

        ``may_change_env``: the command could have changed the session's PATH, so an app
        that doesn't report ``path`` in ``shell.done`` makes the PATH unknown."""
        run_id = run_id or new_run_id()
        if self._sessions.get(session.session_id) is not session:
            # A batch/queued command may still hold the old object after chat end,
            # disconnect or takeover. It must not recreate a shell on that authority.
            if egress is not None:
                await self._drain_proxy(egress)
            return RunOutcome(run_id, cwd=session.cwd, stopped=True,
                              error="The chat shell was closed or replaced; the command was not run.")
        session.send_control = send_control
        session.last_used = time.monotonic()
        run = _Run(run_id=run_id, session_id=session.session_id,
                   client_address=session.client_address,
                   future=asyncio.get_running_loop().create_future())
        payload: dict[str, Any] = {
            "run_id": run_id,
            "session_id": session.session_id,
            "command": command,
            "timeout_s": timeout_s,
            "background": background,
            "extra_write_paths": list(extra_write_paths),
            "allow_network": allow_network,
            "allow_open": allow_open,
            "privileged": bool(privileged_argv),
            "privileged_argv": list(privileged_argv),
            "git_argv": list(git_argv),
            "env_overrides": dict(env_overrides or {}),
            "base_path": self.base_path,
            "allowed_roots": list(self.allowed_roots),
            "hard_denied_writes": list(self.hard_denied_writes),
            "home": self.home,
            "cwd": session.cwd,
        }
        if log_read_job_id is not None:
            payload["log_read_job_id"] = log_read_job_id
        if write_roots is not None:
            # Slice B: a project's run writes only in its own editable folders (each inside
            # allowed_roots); reads and the cwd keep allowed_roots.
            payload["write_roots"] = list(write_roots)
        if visible_roots is not None:
            # Slice C: the only granted folders a VM run of this project sees (agentd
            # `visible`); an install sees none. Not part of the session (per run).
            payload["visible_roots"] = list(visible_roots)
        if vm == "edit" and vm_workspace is not None:
            # Clone-and-land: an approved edit may run in the VM against its workspace's
            # clones; shell.done.vm_changes then says what to land.
            payload["vm"] = "edit"
            payload["vm_workspace"] = dict(vm_workspace)
        elif vm is True:
            # Agent environment: a card-free read-only run may use the agent's Linux VM.
            payload["vm"] = True
        if vm is True and vm_install:
            # Phase D: an install into the agent's own environment (privileged lane).
            payload["vm_install"] = True
        if vm and mac_tickets:
            # Phase F: one-time tickets for the agent's own literal `mac` calls.
            payload["mac_tickets"] = [dict(ticket) for ticket in mac_tickets]
        if vm and vm_proxy is not None:
            # Phase C: the VM's only way out, this run's guarded egress proxy.
            payload["vm_proxy"] = dict(vm_proxy)
        if egress is not None:
            session.egress[run_id] = egress
            payload["network_proxy_port"] = egress.port
            payload["env_overrides"].update(egress.env())
        keep_proxy = False
        self._runs[run_id] = run
        if background:
            # Register before sending: a very short job can report its final status
            # immediately after done, before this coroutine resumes.
            session.jobs[run_id] = ShellJob(command=command, started_at=time.time(), running=None)
        try:
            try:
                sent = await send_event("run", payload)
            except asyncio.CancelledError:
                # The app may already have the run while the send finishes its own
                # bookkeeping: stop it, or it runs on with nothing waiting. The app ignores
                # a stop for a run it never got (shell protocol §2.2).
                await self._send_quietly(send_control, "stop",
                                         {"run_id": run_id, "session_id": session.session_id})
                raise
            if not sent:
                return RunOutcome(run_id, error=(
                    "The command was not sent: the app is not connected or this request "
                    "is no longer active."))
            wait_s = (self._background_start_s if background else timeout_s)
            try:
                params = await self._await_done(run, wait_s + self._done_grace_s,
                                                client_connected)
            except _RunAborted as exc:
                return RunOutcome(run_id, error=str(exc), stopped=True,
                                  streamed_chars=run.streamed_chars)
            except asyncio.TimeoutError:
                return await self._after_timeout(run, session, send_control, timeout_s)
            except asyncio.CancelledError:
                await self._send_quietly(send_control, "stop",
                                         {"run_id": run_id, "session_id": session.session_id})
                raise
            outcome = self._outcome(run, params)
            self._record(session, outcome, command=command, background=background,
                         params=params, may_change_env=may_change_env, vm=vm is not False)
            job = session.jobs.get(run_id)
            keep_proxy = (background and job is not None and job.running is True
                          and not outcome.background_exited and not outcome.stopped
                          and not outcome.timed_out and outcome.refused is None)
            return outcome
        finally:
            self._runs.pop(run_id, None)
            if background and (job := session.jobs.get(run_id)) is not None and job.pid is None:
                session.jobs.pop(run_id, None)
            if not keep_proxy and (proxy := session.egress.pop(run_id, None)) is not None:
                await self._drain_proxy(proxy)

    async def _await_done(
        self, run: _Run, wait_s: float, client_connected: Callable[[], bool]
    ) -> dict[str, Any]:
        loop = asyncio.get_running_loop()
        deadline = loop.time() + max(0.0, wait_s)
        while True:
            remaining = deadline - loop.time()
            if remaining <= 0:
                raise asyncio.TimeoutError
            await asyncio.wait({run.future}, timeout=min(self._poll_s, remaining))
            if run.future.done():
                return run.future.result()  # raises _RunAborted when aborted
            if not client_connected():
                raise _RunAborted(DISCONNECTED_TEXT + ".")

    async def _after_timeout(
        self, run: _Run, session: ShellSession, send_control: SendFn, timeout_s: float
    ) -> RunOutcome:
        await self._send_quietly(send_control, "stop",
                                 {"run_id": run.run_id, "session_id": session.session_id})
        try:
            params = await asyncio.wait_for(asyncio.shield(run.future), self._stop_wait_s)
        except (asyncio.TimeoutError, _RunAborted):
            return RunOutcome(run.run_id, timed_out=True, stopped=True,
                              streamed_chars=run.streamed_chars, error=(
                f"The app did not report the end of the command within {timeout_s:g} s "
                "(plus a grace period); it was asked to stop it."))
        return dataclasses.replace(self._outcome(run, params), timed_out=True)

    async def _send_quietly(self, send: SendFn, action: str, payload: dict[str, Any]) -> bool:
        try:
            return bool(await asyncio.wait_for(send(action, payload), _CONTROL_SEND_TIMEOUT_S))
        except asyncio.CancelledError:
            raise
        except Exception as exc:  # a stop/end that can't be delivered changes nothing here
            logger.info("shell.%s not delivered: %s", action, exc)
            return False

    def _done_output(self, value: Any) -> CollectedOutput | None:
        """``shell.done.output``: a string, kept within the per-run bound; else None."""
        if not isinstance(value, str):
            return None
        output = CollectedOutput(keep=self._keep)
        output.append(value)
        output.finish()
        return output

    def _outcome(self, run: _Run, params: Mapping[str, Any]) -> RunOutcome:
        refused = _text(params.get("refused"))
        return RunOutcome(
            run_id=run.run_id,
            output=self._done_output(params.get("output")),
            exit_code=_int(params.get("exit_code")),
            duration_ms=max(0, _int(params.get("duration_ms"), 0) or 0),
            cwd=_text(params.get("cwd"), _MAX_CWD_CHARS) or "",
            timed_out=_flag(params.get("timed_out")),
            stopped=_flag(params.get("stopped")) or run.owner_stopped,
            refused=refused,
            truncated_bytes=max(0, _int(params.get("truncated_bytes"), 0) or 0),
            output_truncated_bytes=max(0, _int(params.get("output_truncated_bytes"), 0) or 0),
            # Absent means a legacy contiguous capture. Any malformed present flag
            # fails closed; only literal false declares contiguous output.
            output_has_gaps=params.get("output_has_gaps", False) is not False,
            output_omitted_bytes=max(0, _int(params.get("output_omitted_bytes"), 0) or 0),
            streamed_chars=run.streamed_chars,
            hint=_text(params.get("hint")),
            background_pid=_int(params.get("background_pid")),
            log_path=_text(params.get("log_path")),
            log_device=_int(params.get("log_device")),
            log_inode=_int(params.get("log_inode")),
            git_quarantined=max(0, _int(params.get("git_quarantined"), 0) or 0),
            background_exited=_flag(params.get("background_exited")),
            signal=_int(params.get("signal")),
            vm_changes=_dict_list(params.get("vm_changes"), _MAX_VM_CHANGES),
            vm_clones=_dict_list(params.get("vm_clones"), 64) or (),
            vm_changes_overflow=_flag(params.get("vm_changes_overflow")),
        )

    def _record(
        self, session: ShellSession, outcome: RunOutcome, *, command: str, background: bool,
        params: Mapping[str, Any], may_change_env: bool, vm: bool = False,
    ) -> None:
        # A VM run never moves the chat shell (it may also finish after a host run that did).
        if not vm and outcome.cwd and os.path.isabs(outcome.cwd):
            session.cwd = outcome.cwd
        carried = params.get("carried")
        if isinstance(carried, list):
            session.carried = frozenset(
                name for name in carried[:128]
                if isinstance(name, str) and _ENV_NAME.fullmatch(name))
        reported_path = _text(params.get("path"), _MAX_PATH_CHARS)
        if reported_path is not None:
            session.path = reported_path
        elif may_change_env:
            session.path = None
        # Only a job the app actually started (with a pid) is recorded.
        if background and outcome.refused is None and outcome.background_pid is not None:
            job = session.jobs.get(outcome.run_id)
            if job is not None:
                job.pid, job.log_path = outcome.background_pid, outcome.log_path
                job.log_device, job.log_inode = outcome.log_device, outcome.log_inode
                if job.running is None:
                    job.running = True
            # Never evict a live job: Stop/chat end must retain ownership of it.
            ended = [key for key, value in session.jobs.items() if value.running is False]
            while len(session.jobs) > MAX_JOBS_PER_SESSION and ended:
                session.jobs.pop(ended.pop(0), None)

    # ------------------------------------------------------------------ jobs

    def jobs(self, session: ShellSession) -> list[dict[str, Any]]:
        result = []
        for job_id, job in session.jobs.items():
            if job.reported_end:
                continue
            result.append({"job_id": job_id, "command": job.command, "running": job.running,
                           "exit_code": job.exit_code, "signal": job.signal,
                           "started_at": round(job.started_at, 3), "log_path": job.log_path})
            if job.running is False:
                job.reported_end = True
        return result

    async def stop_job(self, session: ShellSession, job_id: str, send_control: SendFn) -> bool:
        """Ask the app to stop one of THIS session's background jobs."""
        if job_id not in session.jobs:
            return False
        self._revoke_proxy(session, job_id)
        return await self._send_quietly(send_control, "stop",
                                        {"run_id": job_id, "session_id": session.session_id})

    # ------------------------------------------------------------------ app → backend

    def _owned_run(self, client_address: str, params: Mapping[str, Any]) -> _Run | None:
        run_id = params.get("run_id")
        run = self._runs.get(run_id) if isinstance(run_id, str) else None
        if run is None or run.client_address != client_address or run.future.done():
            return None
        return run

    def handle_output(self, client_address: str, params: Mapping[str, Any]) -> bool:
        """``shell.output {run_id, text, seq?}``: the drawer's live view. True when the
        chunk was accepted. Only its length is recorded; its text never reaches the model
        (Ruling 62h: the model's text is ``shell.done.output``)."""
        run = self._owned_run(client_address, params)
        text = params.get("text")
        if run is None or not isinstance(text, str):
            return False
        seq = _int(params.get("seq"))
        if seq is not None:
            if seq <= run.last_seq:
                return False
            run.last_seq = seq
        run.streamed_chars += len(text)
        return True

    def handle_done(self, client_address: str, params: Mapping[str, Any]) -> bool:
        """``shell.done {run_id, …}``. Only the first one for a waiting run counts."""
        run = self._owned_run(client_address, params)
        if run is None:
            return False
        run.future.set_result(dict(params))
        return True

    def handle_app_stop(self, client_address: str, params: Mapping[str, Any]) -> bool:
        """``shell.stop {run_id}`` from the app: the owner pressed Stop in the drawer."""
        run = self._owned_run(client_address, params)
        revoked = False
        run_id = params.get("run_id")
        if isinstance(run_id, str):
            for session in self._sessions.values():
                if session.client_address == client_address and run_id in session.egress:
                    self._revoke_proxy(session, run_id)
                    revoked = True
        if run is None:
            return revoked
        run.owner_stopped = True
        return True

    def handle_jobs(self, client_address: str, params: Mapping[str, Any]) -> bool:
        """``shell.jobs {session_id, jobs: [{run_id, running, exit_code?}]}``: the app's
        complete list of this session's background jobs; jobs it no longer lists ended."""
        session_id = params.get("session_id")
        session = self._sessions.get(session_id) if isinstance(session_id, str) else None
        listed = params.get("jobs")
        if session is None or session.client_address != client_address or not isinstance(
            listed, list
        ):
            return False
        seen: set[str] = set()
        for item in listed:
            if not isinstance(item, Mapping):
                continue
            run_id = item.get("run_id")
            if not isinstance(run_id, str) or run_id not in session.jobs:
                continue
            job = session.jobs[run_id]
            seen.add(run_id)
            # An ended job cannot be resurrected by a stale running snapshot.
            if job.running is not False:
                job.running = item.get("running") is not False
            if job.running is False:
                job.exit_code = _int(item.get("exit_code"), job.exit_code)
                job.signal = _int(item.get("signal"), job.signal)
                self._revoke_proxy(session, run_id)
        for job_id, job in session.jobs.items():
            if job_id not in seen and job.running:
                job.running = False
                self._revoke_proxy(session, job_id)
        return True
