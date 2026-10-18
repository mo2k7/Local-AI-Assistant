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
import logging
import uuid
from collections import OrderedDict
from collections.abc import Awaitable, Callable
from typing import Any

from agent_host.computer_use.actions import PlannedAction
from agent_host.computer_use.guard import Decision, GuardCategory, GuardVerdict
from agent_host.computer_use.ports import (
    ActResult,
    PerceptionError,
    act_result_from_payload,
    screen_state_from_payload,
)
from agent_host.computer_use.screen_state import ScreenState

logger = logging.getLogger(__name__)

Send = Callable[[str, dict[str, Any]], Awaitable[bool]]

#: ``perceive`` always asks for at most this many elements (protocol C10).
MAX_ELEMENTS = 400
#: The guard card's default-deny timer (protocol C8/C9).
GUARD_TIMEOUT_S = 60
#: How many expired op ids are remembered to label late replies.
_EXPIRED_MEMORY = 256


class Outbox:
    """One ordered queue of messages to the app, drained by a single worker task."""

    def __init__(self, send: Send) -> None:
        self._send = send
        self._queue: asyncio.Queue[tuple[str, dict[str, Any], asyncio.Future[bool] | None]] = (
            asyncio.Queue()
        )
        self._worker: asyncio.Task[None] | None = None
        self._closed = False

    def post(self, action: str, payload: dict[str, Any]) -> None:
        """Queue a message without waiting (``ui`` events)."""
        if self._closed:
            return
        self._ensure_worker()
        self._queue.put_nowait((action, payload, None))

    async def send(self, action: str, payload: dict[str, Any]) -> bool:
        """Queue a message after everything posted before it; return whether delivered."""
        if self._closed:
            return False
        self._ensure_worker()
        done: asyncio.Future[bool] = asyncio.get_running_loop().create_future()
        self._queue.put_nowait((action, payload, done))
        return await asyncio.shield(done)

    async def aclose(self) -> None:
        """Deliver what is queued, then stop."""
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

    def _ensure_worker(self) -> None:
        if self._worker is None or self._worker.done():
            self._worker = asyncio.get_running_loop().create_task(self._drain())

    async def _drain(self) -> None:
        while True:
            action, payload, done = await self._queue.get()
            try:
                delivered = await self._send(action, payload)
            except Exception as exc:  # a broken connection must not kill the session
                logger.warning("computer-use: could not send %s: %s", action, exc)
                delivered = False
            finally:
                self._queue.task_done()
            if done is not None and not done.done():
                done.set_result(delivered is not False)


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

    async def perceive(self) -> ScreenState:
        op_id, future = self._pending.open("perceive")
        try:
            delivered = await self._outbox.send(
                "perceive", {"op_id": op_id, "max_elements": MAX_ELEMENTS}
            )
            if not delivered:
                raise PerceptionError("the app is not connected")
            try:
                payload = await future
            except ConnectionError as exc:
                raise PerceptionError(str(exc)) from None
        finally:
            self._pending.close(op_id)  # a reply after a timeout is now late
        return screen_state_from_payload(payload)


class IPCActuator:
    """``Actuator``: ``act`` → ``computer.act_result``."""

    def __init__(self, outbox: Outbox, pending: PendingOps) -> None:
        self._outbox = outbox
        self._pending = pending

    async def act(self, payload: dict) -> ActResult:
        op_id, future = self._pending.open("act")
        try:
            delivered = await self._outbox.send("act", {"op_id": op_id, "action": payload})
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
    """``UiSink``: ``ui`` events, posted in order, never blocking the session."""

    def __init__(self, outbox: Outbox) -> None:
        self._outbox = outbox

    def emit(self, kind: str, **fields: Any) -> None:
        self._outbox.post("ui", {"kind": kind, **fields})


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
        register: Callable[[str, "asyncio.Future[bool]"], None],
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
    ) -> Decision:
        guard_id = uuid.uuid4().hex
        future: asyncio.Future[bool] = asyncio.get_running_loop().create_future()
        self._register(guard_id, future)  # registered before the app can see the card
        decision = "cancelled"
        what, what_truncated = self.card_what(verdict)
        try:
            delivered = await self._outbox.send(
                "ui",
                {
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
                },
            )
            if not delivered:
                decision = "deny"  # nobody can see the card: never approve
                return "deny"
            try:
                approved = await asyncio.wait_for(asyncio.shield(future), self._timeout_s)
            except TimeoutError:
                decision = "timeout"
                return "timeout"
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
