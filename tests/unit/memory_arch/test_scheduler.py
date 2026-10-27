"""The execution scheduler (spec §17; test matrix §23G concurrency)."""

from __future__ import annotations

import asyncio

import pytest

from agent_host.core.execution.scheduler import ExecutionScheduler, QueueFull


class Clock:
    now = 0

    def __call__(self) -> int:
        return self.now


async def _order(scheduler: ExecutionScheduler, requests, *, release_each=True) -> list[str]:
    served: list[str] = []
    await scheduler.acquire(run_id="busy", prefix_id="P0")        # occupy the only slot

    async def one(name: str, run_id: str, prefix: str, deadline: int) -> None:
        await scheduler.acquire(run_id=run_id, prefix_id=prefix, deadline_ms=deadline)
        served.append(name)
        await asyncio.sleep(0)
        scheduler.release()

    tasks = [asyncio.create_task(one(*r)) for r in requests]
    await asyncio.sleep(0)
    scheduler.release()
    await asyncio.gather(*tasks)
    return served


def test_fairness_alternates_runs_instead_of_draining_one():
    clock = Clock()
    s = ExecutionScheduler(slots=1, clock_ms=clock)
    order = asyncio.run(_order(s, [("a1", "A", "", 100), ("a2", "A", "", 100),
                                   ("a3", "A", "", 100), ("b1", "B", "", 100)]))
    assert order.index("b1") <= 1          # B isn't starved behind A's queue


def test_a_due_deadline_goes_first():
    clock = Clock()
    clock.now = 50
    s = ExecutionScheduler(slots=1, clock_ms=clock)
    order = asyncio.run(_order(s, [("bg", "A", "", 10_000), ("owner", "B", "", 10)]))
    assert order[0] == "owner" and s.stats.deadline_first >= 1


def test_prefix_affinity_only_breaks_ties():
    clock = Clock()
    s = ExecutionScheduler(slots=1, clock_ms=clock)
    order = asyncio.run(_order(s, [("x", "X", "Q", 100), ("y", "Y", "P0", 100)]))
    assert order == ["y", "x"]             # same fairness: the call sharing the prefix goes first
    off = ExecutionScheduler(slots=1, clock_ms=clock, prefix_scheduling=False)
    assert asyncio.run(_order(off, [("x", "X", "Q", 100), ("y", "Y", "P0", 100)])) == ["x", "y"]


def test_a_runs_own_calls_keep_their_order():
    clock = Clock()
    s = ExecutionScheduler(slots=1, clock_ms=clock)
    order = asyncio.run(_order(s, [("a1", "A", "Z", 100), ("a2", "A", "P0", 100)]))
    assert order == ["a1", "a2"]           # affinity never reorders one conversation


def test_the_queue_is_bounded():
    async def main() -> None:
        s = ExecutionScheduler(slots=1, max_waiting=2)
        await s.acquire(run_id="r")
        waiters = [asyncio.create_task(s.acquire(run_id=f"w{n}")) for n in range(2)]
        await asyncio.sleep(0)
        with pytest.raises(QueueFull):
            await s.acquire(run_id="extra")
        for task in waiters:
            task.cancel()
        await asyncio.gather(*waiters, return_exceptions=True)
        assert s.waiting == 0
    asyncio.run(main())


def test_single_flight_joins_identical_reusable_work_only():
    async def main() -> None:
        s = ExecutionScheduler(slots=4)
        calls = 0

        async def work() -> str:
            nonlocal calls
            calls += 1
            await asyncio.sleep(0.01)
            return "label"

        shared = await asyncio.gather(*(s.single_flight("k", work, reusable=True)
                                        for _ in range(5)))
        assert shared == ["label"] * 5 and calls == 1 and s.stats.joined == 4
        independent = await asyncio.gather(*(s.single_flight("k", work, reusable=False)
                                             for _ in range(3)))
        assert independent == ["label"] * 3 and calls == 4     # Best-of-N stays independent
    asyncio.run(main())


def test_a_failed_single_flight_reaches_every_joiner_and_nothing_is_cached():
    async def main() -> None:
        s = ExecutionScheduler(slots=2)

        async def boom() -> str:
            await asyncio.sleep(0.01)
            raise RuntimeError("provider error")

        results = await asyncio.gather(*(s.single_flight("k", boom, reusable=True)
                                         for _ in range(3)), return_exceptions=True)
        assert all(isinstance(r, RuntimeError) for r in results)

        async def ok() -> str:
            return "fine"
        assert await s.single_flight("k", ok, reusable=True) == "fine"
    asyncio.run(main())
