"""Steering for ordinary chat prompts (`prompt.steer`, BACKEND.md R7): the same RunControl
boundaries as agent runs. Each chat prompt gets a control while it runs; the owner's
correction lands at the next step (or interrupts, or waits for the turn's end), and its
status reaches the app as request-scoped `steer` lifecycle events.

A correction is owner text with a prompt's standing: it is framed as the owner's words, never
answers an approval card, and every later tool call still meets every gate. Audited by hash.
"""

from __future__ import annotations

import asyncio
import hashlib
import logging
from collections.abc import Awaitable, Callable, Coroutine
from dataclasses import dataclass
from typing import Any

from agent_host.contracts.ports.clock import Clock
from agent_host.contracts.types.ipc_messages import SystemMessage
from agent_host.contracts.types.runs import RunEventKind, RunId, SteerHow
from agent_host.core.runs.control import RunControl

logger = logging.getLogger(__name__)

Send = Callable[[Any, str, bytes], Coroutine[Any, Any, bool]]
Audit = Callable[[str, dict[str, Any]], Awaitable[None]]


class SteerNotOwnerError(PermissionError):
    """Another connection's prompt: only the client that sent a prompt may steer it."""


@dataclass
class _Chat:
    control: RunControl
    client: Any


class ChatSteering:
    def __init__(self, *, clock: Clock, send: Send, audit: Audit | None = None) -> None:
        self._clock, self._send, self._audit = clock, send, audit
        self._chats: dict[str, _Chat] = {}
        self._deliveries: set[asyncio.Task[Any]] = set()

    def open(self, request_id: str, client: Any) -> RunControl:
        """The prompt `request_id` starts: its steering hooks (the orchestrator calls this)."""
        control = RunControl(RunId(request_id),
                             emit=lambda kind, payload: self._emit(request_id, kind, payload),
                             clock=self._clock)
        self._chats[request_id] = _Chat(control, client)
        return control

    def close(self, request_id: str) -> None:
        """The prompt ended: notes that never landed are reported dropped."""
        chat = self._chats.get(request_id)
        if chat is not None:
            chat.control.drop_pending()
            del self._chats[request_id]

    def hooks_for(self, request_id: str) -> RunControl | None:
        chat = self._chats.get(request_id)
        return chat.control if chat is not None else None

    async def steer(self, request_id: str, client: Any, text: str, how: SteerHow) -> str:
        """Raises LookupError (no such running prompt), SteerNotOwnerError, ValueError."""
        chat = self._chats.get(request_id)
        if chat is None:
            raise LookupError(request_id)
        if getattr(chat.client, "address", None) != getattr(client, "address", object()):
            raise SteerNotOwnerError(request_id)
        steer_id = chat.control.steer(text, SteerHow(how))
        if self._audit is not None:
            try:
                await self._audit("prompt.steer", {
                    "request_id": request_id, "how": SteerHow(how).value,
                    "text_sha256": hashlib.sha256(text.encode("utf-8")).hexdigest()})
            except Exception as exc:  # the audit must not break steering
                logger.warning("prompt.steer audit failed: %s", type(exc).__name__)
        return steer_id

    def _emit(self, request_id: str, kind: RunEventKind, payload: dict[str, Any]) -> None:
        # The app has the text it sent: only the status travels (R7 `step.correction`).
        if kind is not RunEventKind.STEER_STATUS:
            return
        chat = self._chats.get(request_id)
        if chat is None:
            return
        message = SystemMessage.lifecycle_event(request_id, domain="steer", action="status",
                                                payload=dict(payload))
        delivery: asyncio.Task[bool] = asyncio.get_running_loop().create_task(
            self._send(chat.client, request_id, message.to_bytes()))
        self._deliveries.add(delivery)
        delivery.add_done_callback(self._deliveries.discard)
