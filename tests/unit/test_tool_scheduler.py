"""Parallel scheduler: real concurrency, path locks, governor limits, dedupe, failures."""

from __future__ import annotations

import asyncio
from collections.abc import Awaitable, Callable
from typing import Any

import pytest

from agent_host.contracts.types.agent_environment import (
    ClaimKind,
    ClaimMode,
    MemoryPressure,
    ResourceClaim,
    ResourceSample,
    ToolInvocation,
    ToolKind,
)
from agent_host.core.tool_scheduler import (
    ConcurrencyGovernor,
    CostModel,
    GovernorConfig,
    PathLockTable,
    ToolScheduler,
)


def path(key: str, mode: ClaimMode = ClaimMode.READ) -> ResourceClaim:
    return ResourceClaim(ClaimKind.PATH, key, mode)


class Tracker:
    def __init__(self) -> None:
        self.active = 0
        self.peak = 0
        self.log: list[str] = []

    def job(self, name: str, seconds: float = 0.02, *, fail: bool = False,
            ) -> Callable[[], Awaitable[Any]]:
        async def run() -> str:
            self.active += 1
            self.peak = max(self.peak, self.active)
            self.log.append(f"start {name}")
            try:
                await asyncio.sleep(seconds)
                if fail:
                    raise RuntimeError(f"{name} failed")
                return name
            finally:
                self.active -= 1
                self.log.append(f"end {name}")
        return run


def inv(call_id: str, kind: ToolKind = ToolKind.SHELL, *claims: ResourceClaim, **kw: Any,
        ) -> ToolInvocation:
    return ToolInvocation(call_id, kind, tuple(claims), **kw)


def test_independent_calls_run_together_and_keep_input_order() -> None:
    t = Tracker()
    jobs = [(inv(f"c{i}", ToolKind.WEB), t.job(f"c{i}", 0.05)) for i in range(6)]
    results = asyncio.run(ToolScheduler().run(jobs))
    assert [r.call_id for r in results] == [f"c{i}" for i in range(6)]
    assert all(r.ok for r in results)
    assert t.peak == 6


def test_write_lock_serialises_overlapping_paths() -> None:
    t = Tracker()
    jobs = [
        (inv("build", ToolKind.SHELL, path("/work/site", ClaimMode.WRITE)), t.job("build")),
        (inv("read", ToolKind.FILES, path("/work/site/index.html")), t.job("read")),
        (inv("other", ToolKind.FILES, path("/work/docs")), t.job("other")),
    ]
    asyncio.run(ToolScheduler().run(jobs))
    assert t.log.index("end build") < t.log.index("start read")
    assert t.log.index("start other") < t.log.index("end build")


def test_reads_share() -> None:
    t = Tracker()
    jobs = [(inv(f"r{i}", ToolKind.FILES, path("/work/a")), t.job(f"r{i}")) for i in range(4)]
    asyncio.run(ToolScheduler().run(jobs))
    assert t.peak == 4


def test_screen_is_exclusive() -> None:
    t = Tracker()
    screen = ResourceClaim(ClaimKind.SCREEN, "screen", ClaimMode.WRITE)
    jobs = [(inv(f"cu{i}", ToolKind.COMPUTER_USE, screen), t.job(f"cu{i}")) for i in range(3)]
    asyncio.run(ToolScheduler().run(jobs))
    assert t.peak == 1


def test_governor_limit_caps_weighted_slots() -> None:
    t = Tracker()
    gov = ConcurrencyGovernor(GovernorConfig(baseline=2.0))
    jobs = [(inv(f"s{i}"), t.job(f"s{i}")) for i in range(5)]
    asyncio.run(ToolScheduler(gov).run(jobs))
    assert t.peak == 2


def test_light_calls_pack_into_one_slot() -> None:
    t = Tracker()
    gov = ConcurrencyGovernor(GovernorConfig(baseline=1.0))
    jobs = [(inv(f"w{i}", ToolKind.WEB), t.job(f"w{i}")) for i in range(4)]
    asyncio.run(ToolScheduler(gov).run(jobs))
    assert t.peak == 4


def test_per_host_limit() -> None:
    t = Tracker()
    host = ResourceClaim(ClaimKind.HOST, "example.com")
    jobs = [(inv(f"h{i}", ToolKind.WEB, host), t.job(f"h{i}")) for i in range(6)]
    asyncio.run(ToolScheduler(per_host_limit=2).run(jobs))
    assert t.peak == 2


def test_failure_is_isolated() -> None:
    t = Tracker()
    jobs = [(inv("bad"), t.job("bad", fail=True)), (inv("good"), t.job("good"))]
    bad, good = asyncio.run(ToolScheduler().run(jobs))
    assert not bad.ok and isinstance(bad.error, RuntimeError)
    assert good.ok and good.value == "good"


def test_identical_read_only_calls_run_once() -> None:
    t = Tracker()
    jobs = [(inv(f"f{i}", ToolKind.WEB, dedupe_key="fetch:x"), t.job(f"f{i}")) for i in range(3)]
    results = asyncio.run(ToolScheduler().run(jobs))
    assert sum(1 for line in t.log if line.startswith("start")) == 1
    assert [r.value for r in results] == ["f0"] * 3
    assert results[1].shared_from == "f0"


def test_events_report_lock_waits() -> None:
    t = Tracker()
    events: list[tuple[str, str]] = []
    jobs = [
        (inv("a", ToolKind.SHELL, path("/x", ClaimMode.WRITE)), t.job("a")),
        (inv("b", ToolKind.SHELL, path("/x", ClaimMode.WRITE)), t.job("b")),
    ]
    asyncio.run(ToolScheduler().run(jobs, on_event=lambda c, s, _d: events.append((c, s))))
    assert ("b", "waiting_lock") in events
    assert events[-1][1] == "done"


def test_cancel_stops_running_calls_and_releases_locks() -> None:
    scheduler = ToolScheduler()

    async def main() -> None:
        t = Tracker()
        task = asyncio.ensure_future(scheduler.run(
            [(inv("long", ToolKind.SHELL, path("/x", ClaimMode.WRITE)), t.job("long", 5))]))
        await asyncio.sleep(0.05)
        task.cancel()
        with pytest.raises(asyncio.CancelledError):
            await task
        assert t.active == 0

    asyncio.run(main())
    assert scheduler.locks.holders == ()


def test_lock_table_all_or_nothing() -> None:
    table = PathLockTable()
    assert table.try_acquire("a", [path("/a/b", ClaimMode.WRITE)])
    assert not table.try_acquire("b", [path("/c"), path("/a", ClaimMode.READ)])
    assert table.holders == ("a",)
    table.release("a")
    assert table.try_acquire("b", [path("/c"), path("/a")])


def test_governor_aimd() -> None:
    now = [0.0]
    gov = ConcurrencyGovernor(GovernorConfig(baseline=6.0, raise_interval_s=2.0),
                              clock=lambda: now[0])
    calm = ResourceSample(cpu_load=0.3)
    assert gov.observe(calm, waiting=True) is None  # not cooled yet
    now[0] = 2.0
    change = gov.observe(calm, waiting=True)
    assert change is not None and change.new == 7.0 and change.reason == "headroom"
    now[0] = 2.5
    hot = ResourceSample(memory_pressure=MemoryPressure.WARNING)
    assert gov.observe(hot, waiting=True).new == 3.5
    assert gov.observe(hot, waiting=True) is None  # one halving per interval
    now[0] = 5.0
    assert gov.observe(hot, waiting=True).new == 2.0  # floor
    now[0] = 9.0
    assert gov.observe(hot, waiting=True) is None  # stays at floor
    assert gov.observe(ResourceSample(cpu_load=0.95), waiting=True) is None  # busy CPU


def test_governor_low_power_and_owner_reserve() -> None:
    gov = ConcurrencyGovernor(GovernorConfig(baseline=6.0))
    change = gov.observe(ResourceSample(low_power=True), waiting=True)
    assert change is not None and change.new == 3.0
    assert not gov.fits(3.0, 1.0)
    assert gov.fits(3.0, 1.0, owner=True)
    assert gov.fits(0.0, 10.0)  # one call always fits


def test_scheduler_samples_and_raises_limit_past_baseline() -> None:
    now = [0.0]

    def clock() -> float:
        now[0] += 1.0
        return now[0]

    gov = ConcurrencyGovernor(GovernorConfig(baseline=1.0, raise_interval_s=1.0), clock=clock)
    t = Tracker()
    events: list[str] = []
    jobs = [(inv(f"s{i}"), t.job(f"s{i}", 0.01)) for i in range(4)]
    asyncio.run(ToolScheduler(gov, sampler=lambda: ResourceSample(cpu_load=0.1), clock=clock)
                .run(jobs, on_event=lambda c, s, _d: events.append(s)))
    assert "limit" in events
    assert gov.limit > 1.0


def test_cost_model_learns() -> None:
    model = CostModel(alpha=0.5, default_s=5.0)
    assert model.expected("npm build") == 5.0
    model.record("npm build", 40.0)
    model.record("npm build", 20.0)
    assert model.expected("npm build") == 30.0
