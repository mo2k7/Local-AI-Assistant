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

@pytest.mark.asyncio
@pytest.mark.parametrize('second_path', ['/shared', '/disjoint'])
async def test_overlapping_runs_namespace_identical_public_ids(second_path):
    scheduler = ToolScheduler()
    first_entered, second_entered, release = asyncio.Event(), asyncio.Event(), asyncio.Event()
    events = []
    async def job(entered, value):
        entered.set()
        await release.wait()
        return value
    first = asyncio.create_task(scheduler.run([
        (inv('browse_web#0', ToolKind.FILES, path('/shared')), lambda: job(first_entered, 'first'))],
        on_event=lambda c, s, d: events.append((c, s, d))))
    second = None
    try:
        await asyncio.wait_for(first_entered.wait(), 1)
        second = asyncio.create_task(scheduler.run([
            (inv('browse_web#0', ToolKind.FILES, path(second_path)),
             lambda: job(second_entered, 'second'))],
            on_event=lambda c, s, d: events.append((c, s, d))))
        await asyncio.wait_for(second_entered.wait(), .1)
        release.set()
        left, right = await asyncio.gather(first, second)
        assert left[0].call_id == right[0].call_id == 'browse_web#0'
        assert left[0].value == 'first' and right[0].value == 'second'
        assert all(call == 'browse_web#0' for call, _, _ in events)
        assert scheduler.locks.holders == ()
    finally:
        release.set()
        await asyncio.gather(*(t for t in (first, second) if t), return_exceptions=True)


@pytest.mark.asyncio
@pytest.mark.parametrize('dedupe', ['', 'same-read'])
async def test_duplicate_ids_within_run_refused_before_factory(dedupe):
    tracker = Tracker()
    scheduler = ToolScheduler()
    with pytest.raises(ValueError, match='Duplicate'):
        await scheduler.run([
            (inv('same', ToolKind.FILES, dedupe_key=dedupe), tracker.job('one')),
            (inv('same', ToolKind.FILES, dedupe_key=dedupe), tracker.job('two')),
        ])
    assert not tracker.log and scheduler.locks.holders == ()


@pytest.mark.asyncio
@pytest.mark.parametrize('constraint', ['weight', 'host', 'path'])
async def test_overlapping_runs_share_caps_and_conflicting_path_locks(constraint):
    scheduler = ToolScheduler(ConcurrencyGovernor(GovernorConfig(baseline=1)), per_host_limit=1)
    first_entered, second_entered, release = asyncio.Event(), asyncio.Event(), asyncio.Event()
    if constraint == 'weight':
        kind, claims = ToolKind.SHELL, ()
    elif constraint == 'host':
        kind, claims = ToolKind.WEB, (ResourceClaim(ClaimKind.HOST, 'example.com'),)
    else:
        kind, claims = ToolKind.FILES, (path('/shared', ClaimMode.WRITE),)
    events = []
    async def job(entered):
        entered.set()
        await release.wait()
    first = asyncio.create_task(scheduler.run([(inv('first', kind, *claims),
                                               lambda: job(first_entered))]))
    second = None
    try:
        await asyncio.wait_for(first_entered.wait(), 1)
        second = asyncio.create_task(scheduler.run([(inv('second', kind, *claims),
                                                    lambda: job(second_entered))],
            on_event=lambda c, s, d: events.append((c, s, d))))
        await asyncio.sleep(.01)
        assert not second_entered.is_set() and not second.done()
        release.set()
        await asyncio.wait_for(asyncio.gather(first, second), 1)
        assert second_entered.is_set() and not scheduler.locks.holders
        if constraint == 'path':
            assert ('second', 'waiting_lock', {'blocked_by': ['first']}) in events
    finally:
        release.set()
        await asyncio.gather(*(t for t in (first, second) if t), return_exceptions=True)

@pytest.mark.asyncio
async def test_cancelling_waiting_run_preserves_other_run_resources():
    scheduler = ToolScheduler(ConcurrencyGovernor(GovernorConfig(baseline=1)))
    entered, release, second_entered = asyncio.Event(), asyncio.Event(), asyncio.Event()
    async def first_job():
        entered.set()
        await release.wait()
    async def second_job():
        second_entered.set()
    first = asyncio.create_task(scheduler.run([(inv('same'), first_job)]))
    await entered.wait()
    second = asyncio.create_task(scheduler.run([(inv('same'), second_job)]))
    try:
        await asyncio.sleep(.01)
        second.cancel()
        with pytest.raises(asyncio.CancelledError):
            await second
        assert not second_entered.is_set()
        assert scheduler._in_use == 1 and len(scheduler.locks.holders) == 1
        release.set()
        await first
        assert scheduler._in_use == 0 and not scheduler.locks.holders
        assert (await scheduler.run([(inv('same'), second_job)]))[0].ok
    finally:
        release.set()
        await asyncio.gather(first, second, return_exceptions=True)


@pytest.mark.asyncio
async def test_repeated_cancel_retains_resources_until_resistant_job_finishes():
    scheduler = ToolScheduler(ConcurrencyGovernor(GovernorConfig(baseline=1)))
    entered, cancelled, release = asyncio.Event(), asyncio.Event(), asyncio.Event()
    async def resistant():
        entered.set()
        try:
            await asyncio.Event().wait()
        except asyncio.CancelledError:
            cancelled.set()
            await release.wait()
    task = asyncio.create_task(scheduler.run([(inv('same'), resistant)]))
    try:
        await entered.wait()
        task.cancel()
        await cancelled.wait()
        task.cancel()
        await asyncio.sleep(0)
        assert not task.done() and scheduler._in_use == 1
        release.set()
        with pytest.raises(asyncio.CancelledError):
            await task
        assert scheduler._in_use == 0 and not scheduler.locks.holders
    finally:
        release.set()
        await asyncio.gather(task, return_exceptions=True)


@pytest.mark.asyncio
async def test_factory_error_rolls_back_shared_resources():
    scheduler = ToolScheduler()
    def broken():
        raise RuntimeError('factory failed')
    with pytest.raises(RuntimeError, match='factory failed'):
        await scheduler.run([(inv('same', ToolKind.SHELL,
            path('/shared', ClaimMode.WRITE), ResourceClaim(ClaimKind.HOST, 'example.com')), broken)])
    assert scheduler._in_use == 0 and not scheduler._hosts
    assert not scheduler.locks.holders and not scheduler._public_lock_ids

@pytest.mark.asyncio
async def test_cancel_one_same_id_run_does_not_release_other_runs_lock():
    scheduler = ToolScheduler()
    first_entered, second_entered, release = asyncio.Event(), asyncio.Event(), asyncio.Event()
    async def job(entered):
        entered.set()
        await release.wait()
    invocation = inv('same', ToolKind.FILES, path('/shared'))
    first = asyncio.create_task(scheduler.run([(invocation, lambda: job(first_entered))]))
    await first_entered.wait()
    second = asyncio.create_task(scheduler.run([(invocation, lambda: job(second_entered))]))
    try:
        await asyncio.wait_for(second_entered.wait(), .1)
        first.cancel()
        with pytest.raises(asyncio.CancelledError):
            await first
        assert scheduler._in_use == .25 and len(scheduler.locks.holders) == 1
        release.set()
        assert (await second)[0].ok
        assert scheduler._in_use == 0 and not scheduler.locks.holders
    finally:
        release.set()
        await asyncio.gather(first, second, return_exceptions=True)


@pytest.mark.asyncio
async def test_cross_run_equal_cost_waiters_keep_arrival_order():
    scheduler = ToolScheduler(ConcurrencyGovernor(GovernorConfig(baseline=1)))
    entered, release = asyncio.Event(), asyncio.Event()
    order = []
    async def hold():
        entered.set()
        await release.wait()
    async def record(name):
        order.append(name)
    first = asyncio.create_task(scheduler.run([(inv('first'), hold)]))
    await entered.wait()
    second = asyncio.create_task(scheduler.run([(inv('second'), lambda: record('second'))]))
    await asyncio.sleep(0)
    third = asyncio.create_task(scheduler.run([(inv('third'), lambda: record('third'))]))
    try:
        await asyncio.sleep(.01)
        release.set()
        await asyncio.wait_for(asyncio.gather(first, second, third), 1)
        assert order == ['second', 'third']
    finally:
        release.set()
        await asyncio.gather(first, second, third, return_exceptions=True)
