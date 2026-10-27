"""Steering for ordinary chat prompts (`prompt.steer`, `prompt.pause`/`prompt.continue`,
BACKEND.md R7): the same RunControl boundaries as agent runs. Each chat prompt gets a control while it runs; the owner's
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
from agent_host.core.reliability import exempt_from_prompt_timeout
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
    pause_requested: bool = False
    release: asyncio.Event | None = None   # set while parked at a step boundary
    paused_after: int | None = None


class ChatSteering:
    def __init__(self, *, clock: Clock, send: Send, audit: Audit | None = None) -> None:
        self._clock, self._send, self._audit = clock, send, audit
        self._chats: dict[str, _Chat] = {}
        self._deliveries: set[asyncio.Task[Any]] = set()

    def open(self, request_id: str, client: Any) -> RunControl:
        """The prompt `request_id` starts: its steering hooks (the orchestrator calls this)."""
        control = RunControl(RunId(request_id),
                             emit=lambda kind, payload: self._emit(request_id, kind, payload),
                             clock=self._clock, gate=lambda step: self._gate(request_id, step))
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
        chat = self._owned(request_id, client)
        steer_id = chat.control.steer(text, SteerHow(how))
        if self._audit is not None:
            try:
                await self._audit("prompt.steer", {
                    "request_id": request_id, "how": SteerHow(how).value,
                    "text_sha256": hashlib.sha256(text.encode("utf-8")).hexdigest()})
            except Exception as exc:  # the audit must not break steering
                logger.warning("prompt.steer audit failed: %s", type(exc).__name__)
        return steer_id

    async def pause(self, request_id: str, client: Any) -> str:
        """Pause after this step. Returns the pause state ("requested", or "paused" if it
        already waits). Raises LookupError, SteerNotOwnerError."""
        chat = self._owned(request_id, client)
        if chat.release is not None:
            return "paused"
        if not chat.pause_requested:
            chat.pause_requested = True
            await self._audited("prompt.pause", request_id)
            self._send_pause(request_id, "requested", None)
        return "requested"

    async def continue_(self, request_id: str, client: Any) -> str:
        """A paused prompt goes on (one only asked to pause no longer will). Raises
        LookupError, SteerNotOwnerError, ValueError (it isn't paused)."""
        chat = self._owned(request_id, client)
        if chat.release is None and not chat.pause_requested:
            raise ValueError("Only a paused prompt can continue")
        await self._audited("prompt.continue", request_id)
        chat.pause_requested = False
        self._send_pause(request_id, "running", chat.paused_after)
        if chat.release is not None:
            chat.release.set()
        return "running"

    def _owned(self, request_id: str, client: Any) -> _Chat:
        chat = self._chats.get(request_id)
        if chat is None:
            raise LookupError(request_id)
        if getattr(chat.client, "address", None) != getattr(client, "address", object()):
            raise SteerNotOwnerError(request_id)
        return chat

    async def _gate(self, request_id: str, step: int) -> None:
        """Before each model call: wait here while the owner has this prompt paused."""
        chat = self._chats.get(request_id)
        if chat is None or not chat.pause_requested:
            return
        chat.pause_requested = False
        chat.paused_after = step - 1
        release = chat.release = asyncio.Event()
        self._send_pause(request_id, "paused", chat.paused_after)
        try:
            with exempt_from_prompt_timeout():
                await release.wait()  # Stop cancels this wait like any step
        finally:
            chat.release = None

    async def _audited(self, name: str, request_id: str) -> None:
        if self._audit is None:
            return
        try:
            await self._audit(name, {"request_id": request_id})
        except Exception as exc:  # the audit must not break the owner's control
            logger.warning("%s audit failed: %s", name, type(exc).__name__)

    def _send_pause(self, request_id: str, state: str, step: int | None) -> None:
        chat = self._chats.get(request_id)
        if chat is None:
            return
        message = SystemMessage.lifecycle_event(request_id, domain="steer", action="pause",
                                                payload={"state": state, "step": step})
        self._deliver(chat.client, request_id, message.to_bytes())

    def _deliver(self, client: Any, request_id: str, data: bytes) -> None:
        delivery: asyncio.Task[bool] = asyncio.get_running_loop().create_task(
            self._send(client, request_id, data))
        self._deliveries.add(delivery)
        delivery.add_done_callback(self._deliveries.discard)

    def _emit(self, request_id: str, kind: RunEventKind, payload: dict[str, Any]) -> None:
        # The app has the text it sent: only the status travels (R7 `step.correction`).
        if kind is not RunEventKind.STEER_STATUS:
            return
        chat = self._chats.get(request_id)
        if chat is None:
            return
        message = SystemMessage.lifecycle_event(request_id, domain="steer", action="status",
                                                payload=dict(payload))
        self._deliver(chat.client, request_id, message.to_bytes())
