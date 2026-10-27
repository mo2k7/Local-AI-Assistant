# agent_host/computer_use/live_ipc.py
"""IPC adapters for the live computer-use session (``docs/computer-use-live-protocol.md``).

They implement the ``ports.py`` Protocols on top of one injected coroutine that sends a
``computer``-domain lifecycle event to the Mac app (``send(action, payload) -> bool``):

* ``Outbox``: every message to the app (``ui``, ``perceive``, ``act``) goes through one
  FIFO, so the app sees them in the order the session produced them (the arrow and
  outline before the act they announce).
* ``PendingOps``: ``op_id`` correlation for ``perceive`` → ``computer.screen_state`` and
  ``act`` → ``computer.act_result``. A reply for an ``op_id`` that is not open (it timed
  out, was cancelled, or never existed) is refused, so the caller can drop and audit it.
* ``IPCScreenSource`` / ``IPCActuator`` / ``IPCUiSink`` / ``IPCGuardPrompt``: the ports.

Ring rule: standard library plus this package only.
"""

import asyncio
import contextlib
import copy
import logging
import time
import uuid
from collections import OrderedDict
from collections.abc import Awaitable, Callable, Mapping
from dataclasses import replace
from typing import Any

from agent_host.computer_use.actions import PlannedAction
from agent_host.computer_use.guard import (
    OWNER_AUTH_CATEGORIES,
    Decision,
    GuardCategory,
    GuardVerdict,
)
from agent_host.computer_use.ports import (
    ActResult,
    PerceptionError,
    act_result_from_payload,
    screen_state_from_payload,
)
from agent_host.computer_use.screen_state import ScreenState
from agent_host.computer_use.types import DEFAULT_SHELL_ACT_TIMEOUT_S, floored_act_timeout

logger = logging.getLogger(__name__)

Send = Callable[[str, dict[str, Any]], Awaitable[bool]]

#: ``perceive`` always asks for at most this many elements (protocol C10).
MAX_ELEMENTS = 400
#: The guard card's default-deny timer (protocol C8/C9).
GUARD_TIMEOUT_S = 60
#: How many expired op ids are remembered to label late replies.
_EXPIRED_MEMORY = 256
#: More queued messages than this mean the app's UI is not keeping up.
MAX_QUEUED = 256


class Outbox:
    """One ordered queue of messages to the app, drained by a single worker task.

    ``post`` (``ui`` events) is fire-and-forget. ``send`` (``perceive``, ``act``, the
    guard card) waits for delivery, and its item is **dropped, never delivered later**
    when its waiter is gone (timed out or cancelled), when ``is_live()`` says the
    session was stopped, or when the outbox is closing. ``aclose`` therefore flushes
    only ``ui`` events. More than ``max_items`` queued items mean the app can't keep up:
    ``on_overflow`` is called once and further items are dropped.
    """

    def __init__(
        self,
        send: Send,
        *,
        is_live: Callable[[], bool] | None = None,
        max_items: int = MAX_QUEUED,
        on_overflow: Callable[[], None] | None = None,
    ) -> None:
        self._send = send
        self._is_live = is_live
        self._max_items = max_items
        self._on_overflow = on_overflow
        self._queue: asyncio.Queue[tuple[str, dict[str, Any], asyncio.Future[bool] | None]] = (
            asyncio.Queue()
        )
        self._worker: asyncio.Task[None] | None = None
        self._closed = False
        self._closing = False
        self._overflowed = False

    def post(self, action: str, payload: dict[str, Any], *, force: bool = False) -> bool:
        """Queue a message without waiting (``ui`` events); return whether it was queued.

        ``force`` bypasses the size cap (only for the session's final ``state``).
        """
        if self._closed or (not force and not self._has_room()):
            return False
        self._ensure_worker()
        self._queue.put_nowait((action, payload, None))
        return True

    async def send(self, action: str, payload: dict[str, Any]) -> bool:
        """Queue a message after everything posted before it; return whether delivered."""
        if self._closed or self._closing or not self._has_room():
            return False
        self._ensure_worker()
        done: asyncio.Future[bool] = asyncio.get_running_loop().create_future()
        self._queue.put_nowait((action, payload, done))
        try:
            return await asyncio.shield(done)
        except asyncio.CancelledError:
            done.cancel()  # the waiter is gone: the worker drops this item
            raise

    async def aclose(self) -> None:
        """Deliver the queued ``ui`` events (dropping everything else), then stop."""
        self._closing = True
        if self._worker is not None and not self._worker.done():
            await self._queue.join()
            self._worker.cancel()
            with contextlib.suppress(asyncio.CancelledError):
                await self._worker
        self._closed = True

    def abort(self) -> None:
        """Stop at once, dropping anything still queued (e.g. the app stopped reading)."""
        self._closed = True
        if self._worker is not None and not self._worker.done():
            self._worker.cancel()

    def _has_room(self) -> bool:
        if self._queue.qsize() < self._max_items:
            return True
        if not self._overflowed:
            self._overflowed = True
            logger.warning("computer-use: the app is not reading its messages (queue full)")
            if self._on_overflow is not None:
                self._on_overflow()
        return False

    def _ensure_worker(self) -> None:
        if self._worker is None or self._worker.done():
            self._worker = asyncio.get_running_loop().create_task(self._drain())

    def _stale(self, done: asyncio.Future[bool] | None) -> bool:
        if done is None:
            return False  # ui events always go
        if done.done():
            return True  # the waiter timed out or was cancelled
        return self._closing or (self._is_live is not None and not self._is_live())

    async def _drain(self) -> None:
        while True:
            action, payload, done = await self._queue.get()
            try:
                if self._stale(done):
                    if done is not None and not done.done():
                        done.set_result(False)
                    continue
                try:
                    delivered = await self._send(action, payload)
                except Exception as exc:  # a broken connection must not kill the session
                    logger.warning("computer-use: could not send %s: %s", action, exc)
                    delivered = False
                if done is not None and not done.done():
                    done.set_result(delivered is not False)
            finally:
                self._queue.task_done()


class PendingOps:
    """Open request/reply operations by ``op_id``."""

    def __init__(self) -> None:
        self._open: dict[str, tuple[str, asyncio.Future[Any]]] = {}
        self._expired: OrderedDict[str, str] = OrderedDict()

    def open(self, kind: str) -> tuple[str, asyncio.Future[Any]]:
        op_id = uuid.uuid4().hex
        future: asyncio.Future[Any] = asyncio.get_running_loop().create_future()
        self._open[op_id] = (kind, future)
        return op_id, future

    def close(self, op_id: str) -> None:
        """The waiter is gone (answered, timed out or cancelled): later replies are late."""
        entry = self._open.pop(op_id, None)
        if entry is not None:
            kind, future = entry
            if not future.done():
                future.cancel()
            self._expired[op_id] = kind
            while len(self._expired) > _EXPIRED_MEMORY:
                self._expired.popitem(last=False)

    def resolve(self, op_id: Any, kind: str, payload: dict[str, Any]) -> str | None:
        """Deliver a reply. Returns ``None`` when accepted, else why it was dropped
        (``"timed_out"`` for an op that already expired, ``"unknown"`` otherwise)."""
        entry = self._open.get(op_id) if isinstance(op_id, str) else None
        if entry is None or entry[0] != kind:
            return "timed_out" if isinstance(op_id, str) and op_id in self._expired else "unknown"
        future = entry[1]
        if future.done():
            return "timed_out"
        future.set_result(payload)
        return None

    def fail_all(self, message: str) -> None:
        """The app is gone: every open op fails now instead of waiting for a timeout."""
        for op_id, (kind, future) in list(self._open.items()):
            if not future.done():
                future.set_exception(ConnectionError(message))
            self._open.pop(op_id, None)
            self._expired[op_id] = kind


class IPCScreenSource:
    """``ScreenSource``: ``perceive`` → ``computer.screen_state``."""

    def __init__(self, outbox: Outbox, pending: PendingOps) -> None:
        self._outbox = outbox
        self._pending = pending

    async def perceive(self, *, want_image: bool = True) -> ScreenState:
        op_id, future = self._pending.open("perceive")
        request: dict[str, Any] = {"op_id": op_id, "max_elements": MAX_ELEMENTS}
        if not want_image:
            # Sent only when false: a full perceive is the message as it always was, and an
            # app that does not know the field treats a missing one as true.
            request["want_image"] = False
        try:
            delivered = await self._outbox.send("perceive", request)
            if not delivered:
                raise PerceptionError("the app is not connected")
            try:
                payload = await future
            except ConnectionError as exc:
                raise PerceptionError(str(exc)) from None
        finally:
            self._pending.close(op_id)  # a reply after a timeout is now late
        state = screen_state_from_payload(payload)
        # Set here, from what the backend asked for, never from the reply: the model is
        # told "text only, no image requested" rather than a privacy failure.
        return state if want_image else replace(state, image_omitted=True)


class IPCActuator:
    """``Actuator``: ``act`` → ``computer.act_result``.

    Every ``act`` carries ``expires_at_ms`` (Ruling 84): unix epoch milliseconds,
    ``act_timeout_s`` minus one second from now. The app refuses an act it reads after
    that, so a late delivery can never run after the backend gave up waiting.

    A ``run_shell`` act also carries ``shell`` (S7): the chat shell's sandbox configuration
    (``allowed_roots``, ``home``, ``base_path``), so the app runs the command in its
    sandboxed ``ShellSession``. Without one (``shell_sandbox=None``) the key is left out and
    the app refuses to run the command.
    """

    def __init__(
        self, outbox: Outbox, pending: PendingOps, *, act_timeout_s: float = 15.0,
        shell_act_timeout_s: float = DEFAULT_SHELL_ACT_TIMEOUT_S,
        shell_sandbox: Mapping[str, Any] | None = None,
    ) -> None:
        self._outbox = outbox
        self._pending = pending
        self._shell_sandbox = dict(shell_sandbox) if shell_sandbox is not None else None
        # Floored so expires_at_ms (timeout minus 1 s) is always in the future when sent;
        # the same floor as the session's wait (SessionPolicy.act_wait_s / act_wait_for).
        self._act_timeout_s = floored_act_timeout(act_timeout_s)
        self._shell_act_timeout_s = floored_act_timeout(
            shell_act_timeout_s, DEFAULT_SHELL_ACT_TIMEOUT_S
        )

    @property
    def act_wait_s(self) -> float:
        return self._act_timeout_s

    def _expires_at_ms(self, payload: dict) -> int:
        # Ruling 111: a run_shell act lives as long as its command may run.
        wait = (
            self._shell_act_timeout_s if payload.get("type") == "run_shell"
            else self._act_timeout_s
        )
        return int(time.time() * 1000 + wait * 1000 - 1000)

    async def act(self, payload: dict, *, perceive_id: int | None = None) -> ActResult:
        op_id, future = self._pending.open("act")
        message: dict[str, Any] = {
            "op_id": op_id, "action": payload, "expires_at_ms": self._expires_at_ms(payload)
        }
        if perceive_id is not None:
            message["perceive_id"] = perceive_id  # Ruling 86
        if payload.get("type") == "run_shell" and self._shell_sandbox is not None:
            message["shell"] = copy.deepcopy(self._shell_sandbox)  # S7
        try:
            delivered = await self._outbox.send("act", message)
            if not delivered:
                return ActResult(
                    ok=False, error="The app is not connected; nothing was done.", used="",
                    precheck={"found": True, "frame": None, "enabled": True}, after=None,
                )
            try:
                reply = await future
            except ConnectionError as exc:
                return ActResult(
                    ok=False, error=f"outcome_unknown: {exc}", used="", precheck={},
                    after=None,
                )
        finally:
            self._pending.close(op_id)
        return act_result_from_payload(reply)


class IPCUiSink:
    """``UiSink``: ``ui`` events, posted in order, never blocking the session.

    ``emit`` returns whether the event was queued (False when the outbox is full or
    closed). A ``state`` that could not be queued is kept, and ``flush_final_state``
    delivers it at the end of the session past the size cap, so the app always learns
    that the session stopped.
    """

    def __init__(self, outbox: Outbox) -> None:
        self._outbox = outbox
        self._unsent_state: dict[str, Any] | None = None

    def emit(self, kind: str, **fields: Any) -> bool:
        accepted = self._outbox.post("ui", {"kind": kind, **fields})
        if kind == "state":
            self._unsent_state = None if accepted else dict(fields)
        return accepted

    def flush_final_state(self) -> None:
        if self._unsent_state is not None:
            self._outbox.post("ui", {"kind": "state", **self._unsent_state}, force=True)
            self._unsent_state = None


class IPCGuardPrompt:
    """``GuardPrompt``: the guard card over ``ui.guard`` and ``tool.confirm``.

    Owns the ``guard_id`` and the 60 s default-deny timer. ``register`` /
    ``unregister`` put the card's future where ``tool.confirm`` finds it (so only the
    open ``guard_id`` can be answered, once); ``scope_of`` returns the ``scope`` that
    answer carried. Always ends with ``ui.guard_resolved{guard_id, decision}`` where
    decision is ``once``, ``task``, ``deny``, ``timeout`` or ``cancelled``.
    """

    def __init__(
        self,
        outbox: Outbox,
        *,
        register: Callable[[str, "asyncio.Future[bool]"], bool],
        unregister: Callable[[str], None],
        scope_of: Callable[[str], str],
        timeout_s: float = GUARD_TIMEOUT_S,
    ) -> None:
        self._outbox = outbox
        self._register = register
        self._unregister = unregister
        self._scope_of = scope_of
        self._timeout_s = timeout_s

    @staticmethod
    def card_what(verdict: GuardVerdict) -> tuple[str, bool]:
        """The card text and whether it was shortened (Ruling 64: then the app offers only
        Deny and Show me first). Shell and credential cards are never shortened."""
        if verdict.category in (GuardCategory.SHELL, GuardCategory.CREDENTIAL):
            return verdict.full_what, False
        return verdict.what, verdict.what != verdict.full_what

    @staticmethod
    def card_full_what(verdict: GuardVerdict, action: PlannedAction | None) -> str:
        """For a shell card, the exact command string (the app latches it, Ruling 55b)."""
        if (
            verdict.category is GuardCategory.SHELL
            and action is not None
            and action.name == "run_shell"
        ):
            return str(action.args.get("command", ""))
        return verdict.full_what

    async def ask(
        self,
        verdict: GuardVerdict,
        frame: tuple[float, float, float, float] | None,
        action: PlannedAction | None = None,
        *,
        owner_auth: bool = False,
    ) -> Decision:
        guard_id = uuid.uuid4().hex
        future: asyncio.Future[bool] = asyncio.get_running_loop().create_future()
        # Registered before the app can see the card; refused (and never shown) once
        # the session has been stopped.
        if self._register(guard_id, future) is False:
            return "deny"
        decision = "cancelled"
        what, what_truncated = self.card_what(verdict)
        card: dict[str, Any] = {
            "kind": "guard",
            "guard_id": guard_id,
            "category": verdict.category.value,
            "what": what,
            "what_truncated": what_truncated,
            "why": verdict.why,
            "buttons": list(verdict.buttons),
            "timeout_s": int(self._timeout_s) if float(self._timeout_s).is_integer()
            else self._timeout_s,
            "frame": list(frame) if frame is not None else None,
            "full_what": self.card_full_what(verdict, action),
            # Ruling 100: the app asks for Touch ID / the login password to approve.
            # Agent environment E2: Full Access adds a send to the Touch ID cards (never fewer).
            "owner_auth": verdict.category in OWNER_AUTH_CATEGORIES or owner_auth,
            # Ruling 109: the planned action's name, so the app never infers it from `what`.
            "action": action.name if action is not None else "",
        }
        if action is not None and action.name == "run_shell":
            # Ruling 109: the exact command the act will carry; the app latches only this
            # (never the display text, which is escaped and prefixed).
            card["command"] = str(action.args.get("command", ""))
            rights = action.args.get("rights")
            if isinstance(rights, dict):
                # Ruling 75: the rights this run gets beyond the default sandbox; the app
                # shows them and latches the command together with exactly these.
                card["shell_rights"] = copy.deepcopy(rights)

        async def show_and_wait() -> bool | None:
            if not await self._outbox.send("ui", card):
                return None
            return await asyncio.shield(future)

        try:
            try:
                # The default-deny deadline covers delivering the card too: a hung
                # transport still ends in a denial.
                approved = await asyncio.wait_for(show_and_wait(), self._timeout_s)
            except TimeoutError:
                decision = "timeout"
                return "timeout"
            if approved is None:
                decision = "deny"  # nobody can see the card: never approve
                return "deny"
            if approved is not True:
                decision = "deny"
            elif self._scope_of(guard_id) == "task":
                # "Allow for this task" only where it was offered (protocol C9).
                decision = "task" if verdict.allow_for_task_permitted else "deny"
            else:
                decision = "once"
            return decision  # type: ignore[return-value]
        finally:
            self._unregister(guard_id)
            if not future.done():
                future.cancel()
            self._outbox.post(
                "ui", {"kind": "guard_resolved", "guard_id": guard_id, "decision": decision}
            )
