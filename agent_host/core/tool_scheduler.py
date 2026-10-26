"""Parallel tool scheduler: path locks, weighted slots and an auto-adjusting governor.

Every call in a batch starts as soon as (1) the governor has room for its weight and
(2) it can take ALL its resource claims at once. All-or-nothing acquisition means no
call ever holds one lock while waiting for another, so there is no deadlock. Results
come back in input order; one failure never cancels the others.
"""

from __future__ import annotations

import asyncio
import itertools
import posixpath
import time
from collections.abc import Awaitable, Callable, Sequence
from dataclasses import dataclass, field
from typing import Any

from agent_host.contracts.types.agent_environment import (
    ClaimKind,
    ClaimMode,
    MemoryPressure,
    ResourceClaim,
    ResourceSample,
    ToolInvocation,
    ToolKind,
)

SLOT_WEIGHTS: dict[ToolKind, float] = {
    ToolKind.WEB: 0.25,
    ToolKind.MEMORY: 0.25,
    ToolKind.FILES: 0.25,
    ToolKind.SHELL: 1.0,
    ToolKind.MAC: 2.0,
    ToolKind.COMPUTER_USE: 1.0,
    ToolKind.OTHER: 1.0,
}


def _norm(path: str) -> str:
    cleaned = posixpath.normpath(path or "/")
    return "/" if cleaned in ("", ".") else cleaned.rstrip("/") or "/"


def _overlaps(a: ResourceClaim, b: ResourceClaim) -> bool:
    if a.kind is not b.kind:
        return False
    if a.kind is ClaimKind.SCREEN:
        return True
    if a.kind is not ClaimKind.PATH:
        return a.key == b.key
    x, y = _norm(a.key), _norm(b.key)
    return x == y or x == "/" or y == "/" or y.startswith(x + "/") or x.startswith(y + "/")


def _conflicts(a: ResourceClaim, b: ResourceClaim) -> bool:
    return (a.mode is ClaimMode.WRITE or b.mode is ClaimMode.WRITE) and _overlaps(a, b)


class PathLockTable:
    """Hierarchical read/write locks with all-or-nothing acquisition."""

    def __init__(self) -> None:
        self._held: dict[str, tuple[ResourceClaim, ...]] = {}

    def blockers(self, claims: Sequence[ResourceClaim]) -> list[str]:
        return [owner for owner, held in self._held.items()
                if any(_conflicts(c, h) for c in claims for h in held)]

    def try_acquire(self, call_id: str, claims: Sequence[ResourceClaim]) -> bool:
        if call_id in self._held:
            raise ValueError(f"{call_id} already holds locks")
        if self.blockers(claims):
            return False
        self._held[call_id] = tuple(claims)
        return True

    def release(self, call_id: str) -> None:
        self._held.pop(call_id, None)

    @property
    def holders(self) -> tuple[str, ...]:
        return tuple(self._held)


@dataclass(frozen=True)
class GovernorConfig:
    baseline: float = 6.0
    floor: float = 2.0
    ceiling: float = 16.0
    owner_reserve: float = 1.0
    raise_interval_s: float = 2.0
    step: float = 1.0
    busy_cpu: float = 0.7


@dataclass(frozen=True)
class GovernorChange:
    old: float
    new: float
    reason: str


class ConcurrencyGovernor:
    """AIMD limit on concurrent slot weight: +step while there's headroom and work waits,
    halve on memory pressure or heat, never below the floor."""

    def __init__(self, config: GovernorConfig | None = None,
                 clock: Callable[[], float] = time.monotonic) -> None:
        self.config = config or GovernorConfig()
        self._clock = clock
        self._limit = self.config.baseline
        self._last_change = clock()
        self._last_decrease = float("-inf")

    @property
    def limit(self) -> float:
        return self._limit

    def fits(self, in_use: float, weight: float, *, owner: bool = False) -> bool:
        cap = self._limit + (self.config.owner_reserve if owner else 0.0)
        return in_use <= 0 or in_use + weight <= cap + 1e-9

    def observe(self, sample: ResourceSample, *, waiting: bool) -> GovernorChange | None:
        cfg, now, old = self.config, self._clock(), self._limit
        cooled = now - self._last_change >= cfg.raise_interval_s
        if sample.memory_pressure is not MemoryPressure.NORMAL or sample.thermal_serious:
            # Halve at once, then at most once per interval while the pressure lasts.
            if now - self._last_decrease < cfg.raise_interval_s:
                return None
            self._last_decrease = now
            new, why = max(cfg.floor, old / 2), (
                "memory pressure" if sample.memory_pressure is not MemoryPressure.NORMAL
                else "thermal")
        elif sample.low_power and old > max(cfg.floor, cfg.baseline / 2):
            new, why = max(cfg.floor, cfg.baseline / 2), "low power"
        elif waiting and cooled and sample.cpu_load < cfg.busy_cpu and not sample.low_power:
            new, why = min(cfg.ceiling, old + cfg.step), "headroom"
        else:
            return None
        if new == old:
            return None
        self._limit, self._last_change = new, now
        return GovernorChange(old, new, why)


class CostModel:
    """Learned expected duration per call shape (exponentially weighted)."""

    def __init__(self, alpha: float = 0.3, default_s: float = 5.0) -> None:
        self._alpha, self._default = alpha, default_s
        self._seconds: dict[str, float] = {}

    def expected(self, cost_key: str) -> float:
        return self._seconds.get(cost_key, self._default)

    def record(self, cost_key: str, seconds: float) -> None:
        if not cost_key:
            return
        prev = self._seconds.get(cost_key)
        self._seconds[cost_key] = seconds if prev is None else (
            self._alpha * seconds + (1 - self._alpha) * prev)


@dataclass(frozen=True)
class ScheduledResult:
    call_id: str
    ok: bool
    value: Any = None
    error: BaseException | None = None
    waited_s: float = 0.0
    ran_s: float = 0.0
    shared_from: str | None = None


EventSink = Callable[[str, str, dict[str, Any]], None]
Job = tuple[ToolInvocation, Callable[[], Awaitable[Any]]]


@dataclass
class _Pending:
    index: int
    inv: ToolInvocation
    lock_id: str
    factory: Callable[[], Awaitable[Any]]
    queued_at: float
    reported_wait: bool = field(default=False)


class ToolScheduler:
    """Runs a batch of tool calls concurrently under locks, weights and the governor."""

    def __init__(
        self,
        governor: ConcurrencyGovernor | None = None,
        *,
        sampler: Callable[[], ResourceSample] | None = None,
        cost_model: CostModel | None = None,
        clock: Callable[[], float] = time.monotonic,
        per_host_limit: int = 4,
        aging: float = 1.0,
    ) -> None:
        self.governor = governor or ConcurrencyGovernor(clock=clock)
        self.cost_model = cost_model or CostModel()
        self.locks = PathLockTable()
        self._sampler = sampler
        self._clock = clock
        self._per_host_limit = per_host_limit
        self._aging = aging
        self._run_ids = itertools.count(1)
        self._in_use = 0.0
        self._hosts: dict[str, int] = {}
        self._public_lock_ids: dict[str, str] = {}
        self._changed = asyncio.Event()

    async def run(self, jobs: Sequence[Job], *, on_event: EventSink | None = None,
                  ) -> list[ScheduledResult]:
        call_ids = [inv.call_id for inv, _ in jobs]
        if len(set(call_ids)) != len(call_ids):
            raise ValueError("Duplicate invocation IDs within one scheduler run")
        run_id = next(self._run_ids)
        emit = on_event or (lambda _c, _s, _d: None)
        now = self._clock()
        results: list[ScheduledResult | None] = [None] * len(jobs)
        pending: list[_Pending] = []
        leaders: dict[str, int] = {}
        followers: dict[int, list[int]] = {}
        for index, (inv, factory) in enumerate(jobs):
            leader = leaders.get(inv.dedupe_key) if inv.dedupe_key else None
            if leader is not None and all(c.mode is ClaimMode.READ for c in inv.claims):
                followers.setdefault(leader, []).append(index)
                continue
            if inv.dedupe_key:
                leaders[inv.dedupe_key] = index
            pending.append(_Pending(index, inv, f"{run_id}:{inv.call_id}", factory, now))
            emit(inv.call_id, "queued", {"kind": inv.kind.value})
        running: dict[asyncio.Task[Any], _Pending] = {}
        started: dict[int, float] = {}

        def release(item: _Pending) -> None:
            self._in_use -= SLOT_WEIGHTS[item.inv.kind]
            self.locks.release(item.lock_id)
            self._public_lock_ids.pop(item.lock_id, None)
            for claim in item.inv.claims:
                if claim.kind is ClaimKind.HOST:
                    remaining = self._hosts[claim.key] - 1
                    if remaining:
                        self._hosts[claim.key] = remaining
                    else:
                        self._hosts.pop(claim.key)
            self._changed.set()

        def finish(item: _Pending, task: asyncio.Task[Any]) -> None:
            ran = self._clock() - started[item.index]
            waited = started[item.index] - item.queued_at
            release(item)
            error: BaseException | None = (
                asyncio.CancelledError() if task.cancelled() else task.exception())
            value = None if error is not None else task.result()
            if error is None:
                self.cost_model.record(item.inv.cost_key, ran)
            results[item.index] = ScheduledResult(
                item.inv.call_id, error is None, value, error, waited, ran)
            emit(item.inv.call_id, "failed" if error else "done", {"ran_s": ran})
            for follower in followers.get(item.index, []):
                inv = jobs[follower][0]
                results[follower] = ScheduledResult(
                    inv.call_id, error is None, value, error, waited, 0.0,
                    shared_from=item.inv.call_id)
                emit(inv.call_id, "failed" if error else "done", {"shared_from": item.inv.call_id})

        try:
            while pending or running:
                self._changed.clear()
                if self._sampler is not None:
                    change = self.governor.observe(self._sampler(), waiting=bool(pending))
                    if change is not None:
                        emit("governor", "limit", {"old": change.old, "new": change.new,
                                                   "reason": change.reason})
                now = self._clock()
                # Shortest expected first; every second waited counts against the
                # estimate (aging), so a long build can't starve behind quick lookups.
                pending.sort(key=lambda p: (
                    self.cost_model.expected(p.inv.cost_key) - (now - p.queued_at) * self._aging,
                    p.index))
                for item in list(pending):
                    weight = SLOT_WEIGHTS[item.inv.kind]
                    if not self.governor.fits(self._in_use, weight, owner=item.inv.owner):
                        continue
                    if any(self._hosts.get(c.key, 0) >= self._per_host_limit
                           for c in item.inv.claims if c.kind is ClaimKind.HOST):
                        continue
                    if not self.locks.try_acquire(item.lock_id, item.inv.claims):
                        if not item.reported_wait:
                            item.reported_wait = True
                            emit(item.inv.call_id, "waiting_lock",
                                 {"blocked_by": [self._public_lock_ids.get(owner, owner)
                                                 for owner in self.locks.blockers(item.inv.claims)]})
                        continue
                    self._public_lock_ids[item.lock_id] = item.inv.call_id
                    for claim in item.inv.claims:
                        if claim.kind is ClaimKind.HOST:
                            self._hosts[claim.key] = self._hosts.get(claim.key, 0) + 1
                    self._in_use += weight
                    pending.remove(item)
                    started[item.index] = self._clock()
                    try:
                        task = asyncio.ensure_future(item.factory())
                    except BaseException:
                        release(item)
                        raise
                    running[task] = item
                    emit(item.inv.call_id, "running", {"limit": self.governor.limit})
                if not running and self._in_use <= 0 and not self.locks.holders:
                    raise RuntimeError("scheduler stalled with nothing running")
                # Another run may own every resource this batch needs. Its
                # release wakes us without polling or claiming its tasks.
                changed = asyncio.create_task(self._changed.wait())
                try:
                    done, _ = await asyncio.wait(
                        [*running, changed], timeout=self.governor.config.raise_interval_s,
                        return_when=asyncio.FIRST_COMPLETED)
                finally:
                    changed.cancel()
                    await asyncio.gather(changed, return_exceptions=True)
                done.discard(changed)
                for task in done:
                    finish(running.pop(task), task)
                if done:
                    # Give already-waiting runs a turn before this batch refills
                    # all shared slots; per-batch cost/aging ordering stays intact.
                    await asyncio.sleep(0)
        except BaseException:
            for task in running:
                task.cancel()
            cleanup = asyncio.gather(*running, return_exceptions=True)
            while True:
                try:
                    await asyncio.shield(cleanup)
                    break
                except asyncio.CancelledError:
                    if cleanup.cancelled():
                        raise
            for item in running.values():
                release(item)
            raise
        return [r for r in results if r is not None]
