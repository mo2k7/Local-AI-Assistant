"""Bounded, FIFO transport ownership. Enqueueing is never a delivery acknowledgement."""
from __future__ import annotations

import asyncio
import time
from collections import deque
from collections.abc import Awaitable, Callable
from contextvars import ContextVar
from dataclasses import dataclass

# Set by dispatch, not by a peer-provided flag. Children inherit the same lane.
control_delivery: ContextVar[bool] = ContextVar("ipc_control_delivery", default=False)


@dataclass
class _PendingSend:
    data: bytes
    delivered: asyncio.Future[None]
    control: bool
    deadline: float


class BoundedWriter:
    """Single transport writer with budgets including the frame currently sending.

    Control traffic can use reserved capacity but cannot overtake earlier frames.
    Exceeding capacity or a delivery deadline fails the connection explicitly;
    critical frames are never silently discarded or acknowledged on admission.
    """

    def __init__(
        self, send: Callable[[bytes], Awaitable[None]], close: Callable[[], Awaitable[None]],
        failed: Callable[[], None], *, max_messages: int, max_bytes: int,
        reserved_messages: int, reserved_bytes: int, timeout: float,
    ) -> None:
        self._send = send
        self._close = close
        self._failed = failed
        self._max_messages = max_messages
        self._max_bytes = max_bytes
        self._reserved_messages = reserved_messages
        self._reserved_bytes = reserved_bytes
        self._timeout = timeout
        self._queue: deque[_PendingSend] = deque()
        self._task: asyncio.Task[None] | None = None
        self._current: _PendingSend | None = None
        self._messages = self._bytes = 0
        self._ordinary_messages = self._ordinary_bytes = 0
        self._failure: str | None = None
        self._closing_task: asyncio.Task[None] | None = None

    async def send(self, data: bytes) -> None:
        delivery = self.enqueue(data)
        try:
            await delivery
        except ConnectionError:
            if self._closing_task is not None:
                await asyncio.shield(self._closing_task)
            raise

    def enqueue(self, data: bytes) -> asyncio.Future[None]:
        """Admit synchronously in FIFO order; the future acknowledges real delivery.

        Best-effort fanout may release its ordering lock after this call. The
        writer owns the bounded payload and transport until delivery or failure.
        """
        if self._failure is not None:
            raise ConnectionError(self._failure)
        control = control_delivery.get()
        if (self._messages + 1 > self._max_messages + self._reserved_messages
                or self._bytes + len(data) > self._max_bytes + self._reserved_bytes
                or (not control and (
                    self._ordinary_messages + 1 > self._max_messages
                    or self._ordinary_bytes + len(data) > self._max_bytes))):
            self._abort("IPC slow client: outbound capacity exceeded")
            if self._closing_task is None:
                self._closing_task = asyncio.create_task(self.aclose(), name="ipc-writer-close")
            rejected: asyncio.Future[None] = asyncio.get_running_loop().create_future()
            rejected.set_exception(ConnectionError(self._failure))
            return rejected
        item = _PendingSend(data, asyncio.get_running_loop().create_future(), control,
                            time.monotonic() + self._timeout)
        self._messages += 1
        self._bytes += len(data)
        if not control:
            self._ordinary_messages += 1
            self._ordinary_bytes += len(data)
        self._queue.append(item)
        if self._task is None or self._task.done():
            self._task = asyncio.create_task(self._drain(), name="ipc-client-writer")
        # Cancellation cancels this delivery future. An unsent cancelled entry is
        # skipped by the drain; it cannot later act as a successful critical send.
        return item.delivered

    def _release(self, item: _PendingSend) -> None:
        self._messages -= 1
        self._bytes -= len(item.data)
        if not item.control:
            self._ordinary_messages -= 1
            self._ordinary_bytes -= len(item.data)

    def _abort(self, message: str) -> None:
        if self._failure is None:
            self._failure = message
            self._failed()
        if self._current is not None and not self._current.delivered.done():
            self._current.delivered.set_exception(ConnectionError(self._failure))
        while self._queue:
            item = self._queue.popleft()
            if not item.delivered.done():
                item.delivered.set_exception(ConnectionError(self._failure))
            self._release(item)

    async def _close_transport(self) -> None:
        try:
            await asyncio.wait_for(self._close(), timeout=1.0)
        except (TimeoutError, ConnectionError, OSError):
            pass

    async def _drain(self) -> None:
        try:
            while self._queue:
                item = self._queue.popleft()
                self._current = item
                try:
                    if item.delivered.cancelled():
                        continue
                    remaining = item.deadline - time.monotonic()
                    if remaining <= 0:
                        raise TimeoutError
                    await asyncio.wait_for(self._send(item.data), timeout=remaining)
                    if not item.delivered.done():
                        item.delivered.set_result(None)
                finally:
                    self._release(item)
                    self._current = None
        except asyncio.CancelledError:
            raise
        except Exception as exc:
            message = ("IPC slow client: send deadline exceeded" if isinstance(exc, TimeoutError)
                       else "IPC connection closed during send")
            # The current item is released in finally above, but its waiter still
            # needs the same explicit failure as every queued send.
            if not item.delivered.done():
                item.delivered.set_exception(ConnectionError(message))
            self._abort(message)
            await self._close_transport()

    async def aclose(self, message: str = "IPC connection closed") -> None:
        self._abort(message)
        task = self._task
        if task is not None and task is not asyncio.current_task():
            task.cancel()
            await asyncio.gather(task, return_exceptions=True)
        await self._close_transport()
