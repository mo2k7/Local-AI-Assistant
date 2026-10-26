"""Process-wide admission for synchronous browser work, with no queued overflow."""
from __future__ import annotations

import concurrent.futures
import threading
from typing import Any, Callable, TypeVar

_T = TypeVar("_T")


class BoundedExecutor:
    """Slots belong to submitted futures until real completion or queued cancellation."""

    def __init__(self, capacity: int, *, name: str) -> None:
        self._slots = threading.BoundedSemaphore(capacity)
        self._pool = concurrent.futures.ThreadPoolExecutor(
            max_workers=capacity, thread_name_prefix=name,
        )

    def submit(self, func: Callable[..., _T], *args: Any, **kwargs: Any
               ) -> concurrent.futures.Future[_T]:
        if not self._slots.acquire(blocking=False):
            raise RuntimeError("Browser worker capacity exhausted; retry after active work finishes")
        try:
            future = self._pool.submit(func, *args, **kwargs)
        except BaseException:
            self._slots.release()
            raise
        future.add_done_callback(lambda _: self._slots.release())
        return future
