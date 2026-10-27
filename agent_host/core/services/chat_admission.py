"""Parallel chats on the agent runs' concurrency governor: one system, not two.

- **One prompt per chat at a time.** A chat session answers one prompt at a time, whoever
  started it (the owner's chat or an agent run continuing it); a second prompt to a chat that
  is still answering is refused (``chat_busy``). The owner corrects a working chat with
  ``prompt.steer``.
- **The owner's chats share the governor.** They are admitted up to the governor's limit plus
  its owner reserve, counted on their own, so background runs never crowd the owner out of a
  new chat. Runs count the owner's working chats as load (``load``): a new run queues behind
  them, and ``on_release`` tells the run manager when a slot frees up.
"""

from __future__ import annotations

import asyncio
import logging
from collections.abc import Callable

from agent_host.core.tool_scheduler import ConcurrencyGovernor

logger = logging.getLogger(__name__)


class ChatAdmission:
    def __init__(self, governor: ConcurrencyGovernor | None = None, *,
                 on_release: Callable[[], None] | None = None) -> None:
        self._governor = governor or ConcurrencyGovernor()
        self._on_release = on_release
        self._owner = 0
        self._sessions: dict[str, str] = {}
        self._released_waiters: dict[str, asyncio.Event] = {}  # chat → set when its holder lets go
        self._holder_tasks: dict[str, asyncio.Task[None]] = {}  # chat → its holder's prompt task

    @property
    def governor(self) -> ConcurrencyGovernor:
        return self._governor

    def bind(self, governor: ConcurrencyGovernor, *,
             on_release: Callable[[], None] | None = None) -> None:
        """The composition root shares the run manager's governor and pump."""
        self._governor, self._on_release = governor, on_release

    # -- the owner's chats -------------------------------------------------------------

    def admit_owner(self) -> bool:
        """Claim a slot for an owner chat prompt (before any await)."""
        if not self._governor.fits(float(self._owner), 1.0, owner=True):
            return False
        self._owner += 1
        return True

    def release_owner(self) -> None:
        self._owner = max(0, self._owner - 1)
        self._released()

    def load(self) -> float:
        """Slots the owner's working chats hold, for the run manager's admission."""
        return float(self._owner)

    # -- one prompt per chat -----------------------------------------------------------

    def claim_session(self, session_id: str, request_id: str) -> bool:
        holder = self._sessions.get(session_id)
        if holder is not None and holder != request_id:
            return False
        self._sessions[session_id] = request_id
        return True

    def bind_task(self, session_id: str, request_id: str, task: asyncio.Task[None]) -> None:
        """The chat's holder handed its prompt to ``task`` (until then it is preparing)."""
        if self._sessions.get(session_id) == request_id:
            self._holder_tasks[session_id] = task

    def holder_task(self, session_id: str) -> asyncio.Task[None] | None:
        """The holder's prompt task, once bound (None while it prepares)."""
        return self._holder_tasks.get(session_id)

    def release_session(self, session_id: str, request_id: str) -> None:
        if self._sessions.get(session_id) == request_id:
            del self._sessions[session_id]
            self._holder_tasks.pop(session_id, None)
            waiter = self._released_waiters.pop(session_id, None)
            if waiter is not None:
                waiter.set()

    async def wait_released(self, session_id: str, request_id: str, timeout: float) -> bool:
        """True once ``request_id`` no longer holds the chat; False if it still does after
        ``timeout`` seconds. Cancelling the caller only ends its own wait."""
        deadline = asyncio.get_running_loop().time() + timeout
        while self._sessions.get(session_id) == request_id:
            remaining = deadline - asyncio.get_running_loop().time()
            if remaining <= 0:
                return False
            waiter = self._released_waiters.setdefault(session_id, asyncio.Event())
            try:
                await asyncio.wait_for(waiter.wait(), remaining)
            except TimeoutError:
                return self._sessions.get(session_id) != request_id
        return True

    def answering(self, session_id: str) -> bool:
        return session_id in self._sessions

    def holder(self, session_id: str) -> str | None:
        """The request that holds the chat, if one does."""
        return self._sessions.get(session_id)

    def _released(self) -> None:
        if self._on_release is None:
            return
        try:
            self._on_release()
        except Exception as exc:  # a pump failure must not leak a prompt's slot
            logger.warning("chat admission release hook failed: %s", type(exc).__name__)
