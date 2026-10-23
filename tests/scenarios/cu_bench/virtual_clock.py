"""Run a coroutine on an event loop whose clock is virtual.

``loop.time()`` starts at 0 and only moves when every task is waiting on a timer: then it
jumps straight to the earliest one. So ``asyncio.sleep(2.5)`` and a 300 ms settle wait cost
no real time, ``asyncio.wait_for`` timeouts still fire in the right order, and the virtual
time a run took is exactly the sum of the modelled latencies on its critical path.

Work handed to a thread (``asyncio.to_thread``: the session's checkpoint writes) is waited
on for real, never skipped over: the clock does not advance while any is outstanding.
``time.monotonic()`` is NOT virtual: the session's own budget clocks (agent seconds) see
real, tiny durations, which only makes them more lenient here.
"""

from __future__ import annotations

import asyncio
import selectors
from collections.abc import Coroutine
from typing import Any, TypeVar

T = TypeVar("T")

#: How long one real wait for a worker thread may block before the loop looks again.
_THREAD_POLL_S = 1.0


class VirtualDeadlock(RuntimeError):
    """Every task is waiting on something no timer, thread or I/O will ever resolve."""


class VirtualClock:
    def __init__(self) -> None:
        self.now = 0.0
        self.pending_threads = 0
        #: Set while the loop shuts down: waits are real again (executor joins).
        self.real = False

    def time(self) -> float:
        return self.now


def _install(loop: asyncio.AbstractEventLoop, clock: VirtualClock) -> None:
    selector: selectors.BaseSelector = loop._selector  # type: ignore[attr-defined]
    real_select = selector.select
    real_run_in_executor = loop.run_in_executor

    def select(timeout: float | None = None) -> list[Any]:
        if clock.real or timeout == 0:
            return real_select(timeout)  # callbacks are ready: never block or advance
        if clock.pending_threads:
            # A worker thread will post its result through the self-pipe: wait for it.
            return real_select(_THREAD_POLL_S)
        events = real_select(0)
        if events:
            return events
        if timeout is None:
            raise VirtualDeadlock("no timer, thread or I/O can wake the loop")
        clock.now += timeout  # jump to the earliest timer
        return []

    def run_in_executor(executor: Any, func: Any, *args: Any) -> asyncio.Future[Any]:
        future = real_run_in_executor(executor, func, *args)
        clock.pending_threads += 1

        def finished(_: asyncio.Future[Any]) -> None:
            clock.pending_threads -= 1

        future.add_done_callback(finished)
        return future

    selector.select = select  # type: ignore[method-assign]
    loop.time = clock.time  # type: ignore[method-assign]
    loop.run_in_executor = run_in_executor  # type: ignore[method-assign]


def run_virtual(coro: Coroutine[Any, Any, T]) -> tuple[T, float]:
    """Run ``coro`` to completion on a fresh virtual-clock loop.

    Returns its result and the virtual seconds it took.
    """
    loop = asyncio.new_event_loop()
    clock = VirtualClock()
    _install(loop, clock)
    try:
        result = loop.run_until_complete(coro)
        return result, clock.now
    finally:
        clock.real = True
        try:
            loop.run_until_complete(loop.shutdown_asyncgens())
            loop.run_until_complete(loop.shutdown_default_executor())
        finally:
            loop.close()


def virtual_now() -> float:
    """The running loop's (virtual) time."""
    return asyncio.get_running_loop().time()
