"""Isolated blocking lanes with bounded admission and real-lifetime ownership."""
from __future__ import annotations

import asyncio
import contextvars
from concurrent.futures import ThreadPoolExecutor
from functools import partial
from typing import Any, Callable, TypeVar

_T = TypeVar('_T')


class WorkerCapacityError(RuntimeError):
    """The bounded waiting room is full; callers may retry after recovery."""


class BlockingWorkers:
    """No shared default executor and no submitted queue behind timed-out work.

    Cancelling a caller never releases a running function's slot. The bounded
    waiting room is cancellable and admission consumes the caller's timeout.
    Threads remain cooperative; close refuses new work without killing calls.
    """

    def __init__(self, *, capacity: int, max_waiters: int, name: str) -> None:
        if capacity < 1 or max_waiters < 0:
            raise ValueError('Invalid blocking worker capacity')
        self._slots = asyncio.Semaphore(capacity)
        self._max_waiters = max_waiters
        self._waiters = 0
        self._running: set[asyncio.Future[Any]] = set()
        self._executor = ThreadPoolExecutor(max_workers=capacity, thread_name_prefix=name)
        self._closed = False

    async def run(self, func: Callable[..., _T], *args: Any, **kwargs: Any) -> _T:
        if self._closed:
            raise WorkerCapacityError('Worker lane closed')
        waiting = self._slots.locked()
        if waiting and self._waiters >= self._max_waiters:
            raise WorkerCapacityError('Worker waiting capacity exceeded')
        if waiting:
            self._waiters += 1
        try:
            await self._slots.acquire()
        finally:
            if waiting:
                self._waiters -= 1
        try:
            if self._closed:
                raise WorkerCapacityError('Worker lane closed')
            context = contextvars.copy_context()
            call = partial(func, *args, **kwargs)
            worker = asyncio.get_running_loop().run_in_executor(self._executor, context.run, call)
        except BaseException:
            self._slots.release()
            raise
        self._running.add(worker)

        def completed(future: asyncio.Future[Any]) -> None:
            self._running.discard(future)
            self._slots.release()
            if not future.cancelled():
                future.exception()

        worker.add_done_callback(completed)
        return await asyncio.shield(worker)

    def close(self) -> None:
        self._closed = True
        self._executor.shutdown(wait=False, cancel_futures=True)
