"""Today's model spend against the owner's daily limit.

``record`` is a usage observer: it runs on whatever thread made the model call, so it only
updates memory under a lock. ``flush`` (every ``flush_seconds`` while started) writes the
store off the event loop. The limit is kept across days; the total restarts each local day.
"""

from __future__ import annotations

import asyncio
import logging
import math
import threading
import time
from collections.abc import Callable
from typing import Final

from agent_host.contracts.ports.clock import Clock
from agent_host.contracts.ports.spend import SpendState, SpendStorePort
from agent_host.contracts.types.errors import AdapterError, SpendLimitReachedError
from agent_host.contracts.types.mission import SpendCheck, SpendStatus
from agent_host.contracts.types.usage import ModelCallUsage
from agent_host.core.mission.pricing import call_cost

MIN_LIMIT_USD: Final = 0.01
MAX_LIMIT_USD: Final = 10_000.0
_log = logging.getLogger(__name__)


def spend_limit_error_data(error: SpendLimitReachedError) -> dict[str, object]:
    """``error.data`` for a refused prompt, run or model call (reason ``spend_limit_reached``)."""
    return {"reason": "spend_limit_reached", "spent_usd": round(error.spent_usd, 6),
            "limit_usd": round(error.limit_usd, 6)}


def local_day_of(wall_ms: int) -> str:
    return time.strftime("%Y-%m-%d", time.localtime(wall_ms / 1000))


def validate_limit(limit_usd: object) -> float | None:
    if limit_usd is None:
        return None
    if isinstance(limit_usd, bool) or not isinstance(limit_usd, (int, float)):
        raise ValueError("limit_usd must be a number or null")
    value = float(limit_usd)
    if not math.isfinite(value) or not MIN_LIMIT_USD <= value <= MAX_LIMIT_USD:
        raise ValueError(f"limit_usd must be between {MIN_LIMIT_USD} and {MAX_LIMIT_USD}")
    return value


class SpendLedger:
    def __init__(self, store: SpendStorePort, clock: Clock, *,
                 local_day: Callable[[int], str] = local_day_of,
                 flush_seconds: float = 2.0) -> None:
        self._store, self._clock, self._local_day = store, clock, local_day
        self._flush_seconds = flush_seconds
        self._lock = threading.Lock()
        self._day = local_day(clock.wall_ms())
        self._spent = 0.0
        self._estimated = False
        self._limit: float | None = None
        self._reset = False
        self._dirty = False
        self._listeners: list[Callable[[SpendStatus], None]] = []
        self._task: asyncio.Task[None] | None = None

    # -- lifecycle -----------------------------------------------------------------------

    def load(self) -> None:
        try:
            state = self._store.load()
        except AdapterError:
            _log.warning("spend store unreadable; today's total restarts at 0")
            self._store.quarantine()
            with self._lock:
                self._reset = True
            return
        if state is None:
            return
        with self._lock:
            self._limit = state.limit_usd
            if state.day == self._day:
                self._spent, self._estimated = state.spent_usd, state.estimated

    async def start(self) -> None:
        await asyncio.to_thread(self.load)
        self._task = asyncio.create_task(self._flush_loop())

    async def stop(self) -> None:
        if self._task is not None:
            self._task.cancel()
            try:
                await self._task
            except asyncio.CancelledError:
                pass
            self._task = None
        await self.flush()

    async def _flush_loop(self) -> None:
        while True:
            await asyncio.sleep(self._flush_seconds)
            await self.flush()

    # -- recording -----------------------------------------------------------------------

    def record(self, call: ModelCallUsage) -> None:
        """Usage observer. Any thread; never blocks on I/O, never raises."""
        cost = call_cost(call)
        with self._lock:
            self._roll_locked()
            self._spent += cost.usd
            self._estimated = self._estimated or cost.estimated
            self._dirty = True

    def _roll_locked(self) -> None:
        today = self._local_day(self._clock.wall_ms())
        if today != self._day:
            self._day, self._spent, self._estimated = today, 0.0, False
            self._reset = False
            self._dirty = True

    # -- reading -------------------------------------------------------------------------

    def status(self) -> SpendStatus:
        with self._lock:
            self._roll_locked()
            return self._status_locked()

    def _status_locked(self) -> SpendStatus:
        blocked = self._limit is not None and self._spent >= self._limit
        return SpendStatus(self._day, self._spent, self._limit, blocked, self._estimated,
                           self._reset)

    def check(self) -> SpendCheck:
        status = self.status()
        return SpendCheck(not status.blocked, status)

    def guard(self) -> None:
        """The model-call guard: raises when the cap is reached."""
        status = self.status()
        if status.blocked and status.limit_usd is not None:
            raise SpendLimitReachedError(status.spent_usd, status.limit_usd)

    # -- the limit -----------------------------------------------------------------------

    def is_loosening(self, limit_usd: float | None) -> bool:
        """Raising the limit, or turning it off, needs owner authentication."""
        new = validate_limit(limit_usd)
        with self._lock:
            current = self._limit
        if current is None:
            return False
        return new is None or new > current

    def set_limit(self, limit_usd: float | None) -> SpendStatus:
        """Validate, store, then publish. Raises ``ValueError`` or ``AdapterError``."""
        new = validate_limit(limit_usd)
        with self._lock:
            self._roll_locked()
            state = SpendState(self._day, self._spent, self._estimated, new)
        self._store.save(state)
        with self._lock:
            self._limit = new
            self._dirty = False
            status = self._status_locked()
        self._notify(status)
        return status

    # -- persistence and listeners ---------------------------------------------------------

    def on_change(self, listener: Callable[[SpendStatus], None]) -> None:
        self._listeners.append(listener)

    def _notify(self, status: SpendStatus) -> None:
        for listener in tuple(self._listeners):
            try:
                listener(status)
            except Exception as exc:
                _log.warning("spend listener failed: %s", type(exc).__name__)

    async def flush(self) -> None:
        with self._lock:
            self._roll_locked()
            if not self._dirty:
                return
            state = SpendState(self._day, self._spent, self._estimated, self._limit)
            self._dirty = False
            status = self._status_locked()
        try:
            await asyncio.to_thread(self._store.save, state)
        except AdapterError:
            with self._lock:
                self._dirty = True
            _log.warning("spend store write failed; retrying on the next flush")
            return
        self._notify(status)
