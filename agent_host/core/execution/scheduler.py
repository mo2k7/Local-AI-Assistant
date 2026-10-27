"""ExecutionScheduler: which waiting model call goes next (Session 7, spec §17; ADR-0007).

A bounded queue in front of the model lane. Order of precedence when a slot frees up:
1. a call whose latency deadline is due (the owner is waiting) goes first;
2. fairness: the run served least recently goes next (no run starves another);
3. only as a tie-breaker, a call sharing the cache prefix of the call just sent, so requests with
   the same prefix reach the provider close together (Google: "send requests with similar prefix
   in a short amount of time") without delaying anything to improve a cache statistic.
Calls of one conversation are never reordered: each run submits its next call only after the
previous one returns, and the queue keeps per-run FIFO order.

Single-flight deduplication joins only truly identical reusable work (same exact key, flagged
reusable); Best-of-N variants, independent verification and creative samples are never joined.
"""

from __future__ import annotations

import asyncio
import itertools
import time
from collections.abc import Awaitable, Callable
from dataclasses import dataclass, field
from typing import Any, Final, TypeVar

T = TypeVar("T")
MAX_WAITING: Final = 256


class QueueFull(RuntimeError):
    """Too many calls are waiting; the caller should back off instead of piling on."""


@dataclass(eq=False)          # identity: each waiting call is its own entry
class _Waiting:
    run_id: str
    prefix_id: str
    deadline_ms: int
    seq: int
    future: asyncio.Future[None] = field(repr=False)


@dataclass
class SchedulerStats:
    dispatched: int = 0
    prefix_followers: int = 0         # dispatched right after a call with the same prefix
    deadline_first: int = 0
    joined: int = 0                   # single-flight joins (identical reusable work)
    refused_full: int = 0


class ExecutionScheduler:
    def __init__(self, *, slots: int, clock_ms: Callable[[], int] = lambda: time.monotonic_ns()
                 // 1_000_000, max_waiting: int = MAX_WAITING, prefix_scheduling: bool = True
                 ) -> None:
        if slots < 1:
            raise ValueError("at least one slot")
        self._slots, self._clock, self._max = slots, clock_ms, max_waiting
        self._prefix = prefix_scheduling
        self._busy = 0
        self._waiting: list[_Waiting] = []
        self._served: dict[str, int] = {}
        self._last_prefix = ""
        self._seq = itertools.count()
        self._inflight: dict[str, asyncio.Future[Any]] = {}
        self.stats = SchedulerStats()

    async def acquire(self, *, run_id: str, prefix_id: str = "", deadline_ms: int = 0) -> None:
        if self._busy < self._slots and not self._waiting:
            self._dispatch(run_id, prefix_id, due=False)
            return
        if len(self._waiting) >= self._max:
            self.stats.refused_full += 1
            raise QueueFull("too many model calls are waiting")
        future: asyncio.Future[None] = asyncio.get_running_loop().create_future()
        waiting = _Waiting(run_id=run_id, prefix_id=prefix_id,
                           deadline_ms=deadline_ms or self._clock() + 60_000,
                           seq=next(self._seq), future=future)
        self._waiting.append(waiting)
        try:
            await future
        except asyncio.CancelledError:
            if waiting in self._waiting:
                self._waiting.remove(waiting)
            elif future.done() and not future.cancelled():
                self.release()          # it had been granted: hand the slot on
            raise

    def release(self) -> None:
        self._busy = max(0, self._busy - 1)
        while self._busy < self._slots and self._waiting:
            nxt = self._pick()
            self._waiting.remove(nxt)
            if nxt.future.done():
                continue
            due = nxt.deadline_ms <= self._clock()
            self._dispatch(nxt.run_id, nxt.prefix_id, due=due)
            nxt.future.set_result(None)

    def _pick(self) -> _Waiting:
        now = self._clock()
        due = [w for w in self._waiting if w.deadline_ms <= now]
        pool = due or self._waiting
        # Per-run FIFO: only each run's oldest waiting call is eligible.
        heads: dict[str, _Waiting] = {}
        for waiting in sorted(pool, key=lambda w: w.seq):
            heads.setdefault(waiting.run_id, waiting)
        candidates = list(heads.values())

        def key(w: _Waiting) -> tuple[Any, ...]:
            fairness = self._served.get(w.run_id, -1)
            affinity = 0 if (self._prefix and w.prefix_id and w.prefix_id == self._last_prefix) \
                else 1
            return (w.deadline_ms if due else 0, fairness, affinity, w.seq)

        return min(candidates, key=key)

    def _dispatch(self, run_id: str, prefix_id: str, *, due: bool) -> None:
        self._busy += 1
        self.stats.dispatched += 1
        if due:
            self.stats.deadline_first += 1
        if prefix_id and prefix_id == self._last_prefix:
            self.stats.prefix_followers += 1
        self._served[run_id] = self.stats.dispatched
        if prefix_id:
            self._last_prefix = prefix_id

    @property
    def waiting(self) -> int:
        return len(self._waiting)

    async def single_flight(self, key: str, work: Callable[[], Awaitable[T]], *,
                            reusable: bool) -> T:
        """Run ``work`` once for concurrent identical requests, only when ``reusable``.
        Independent samples (Best-of-N, verification, creative) pass ``reusable=False``."""
        if not reusable:
            return await work()
        running = self._inflight.get(key)
        if running is not None:
            self.stats.joined += 1
            return await asyncio.shield(running)
        future: asyncio.Future[T] = asyncio.get_running_loop().create_future()
        self._inflight[key] = future
        try:
            result = await work()
            future.set_result(result)
            return result
        except BaseException as exc:
            if not future.done():
                future.set_exception(exc)
                future.exception()      # mark retrieved: joiners re-raise it themselves
            raise
        finally:
            self._inflight.pop(key, None)
