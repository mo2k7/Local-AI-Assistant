"""Spend reservations (spec §18; Session 3's rules: every exit path releases, rollover clears,
fail-safe, cap off by default; test matrix §23G "budget race between runs")."""

from __future__ import annotations

import threading
from decimal import Decimal

import pytest

from agent_host.contracts.types.errors import SpendLimitReachedError
from agent_host.core.accounting.reservations import ReservationBook, overshoot_note


class Ledger:
    def __init__(self, limit=None, spent=0.0, day="2026-10-27"):
        self.limit, self.spent, self.day = limit, spent, day


def book(ledger: Ledger) -> ReservationBook:
    return ReservationBook(limit_usd=lambda: ledger.limit, spent_usd=lambda: ledger.spent,
                           day=lambda: ledger.day)


def test_no_limit_means_nothing_is_reserved_or_refused():
    b = book(Ledger(limit=None))
    assert b.reserve(Decimal("1000")) is None and b.status().open_reservations == 0


def test_a_lone_call_under_the_limit_still_runs_as_before():
    b = book(Ledger(limit=1.0, spent=0.95))
    assert b.reserve(Decimal("0.20")) is not None        # today's rule: one call may overshoot


def test_concurrent_calls_cannot_jointly_overshoot():
    ledger = Ledger(limit=1.0, spent=0.50)
    b = book(ledger)
    first = b.reserve(Decimal("0.30"))
    second = b.reserve(Decimal("0.15"))                 # 0.50 + 0.30 + 0.15 = 0.95 fits
    with pytest.raises(SpendLimitReachedError):
        b.reserve(Decimal("0.10"))                       # 1.05 would pass the limit
    b.release(first)
    assert b.reserve(Decimal("0.10")) is not None        # room again after release
    b.release(second)


def test_over_the_limit_nothing_starts():
    with pytest.raises(SpendLimitReachedError):
        book(Ledger(limit=1.0, spent=1.0)).reserve(Decimal("0"))


@pytest.mark.parametrize("failure", [RuntimeError("model error"), TimeoutError(),
                                     KeyboardInterrupt()])
def test_every_exit_path_releases(failure):
    b = book(Ledger(limit=1.0, spent=0.0))
    with pytest.raises(type(failure)):
        with b.hold(Decimal("0.40")):
            assert b.status().open_reservations == 1
            raise failure
    assert b.status().open_reservations == 0


def test_a_cancelled_reserved_call_leaves_room_for_the_next():
    import asyncio

    ledger = Ledger(limit=1.0, spent=0.0)
    b = book(ledger)

    async def call() -> None:
        with b.hold(Decimal("0.80")):
            await asyncio.sleep(10)

    async def main() -> None:
        task = asyncio.create_task(call())
        await asyncio.sleep(0)
        with pytest.raises(SpendLimitReachedError):
            b.reserve(Decimal("0.30"))                   # blocked while the big call runs
        task.cancel()
        await asyncio.gather(task, return_exceptions=True)
        assert b.reserve(Decimal("0.30")) is not None     # the cancelled call let go

    asyncio.run(main())


def test_the_day_rollover_clears_stale_reservations():
    ledger = Ledger(limit=1.0, spent=0.0)
    b = book(ledger)
    b.reserve(Decimal("0.90"))
    ledger.day = "2026-10-28"
    assert b.status().open_reservations == 0
    assert b.reserve(Decimal("0.90")) is not None


def test_a_broken_book_fails_open():
    def boom() -> float:
        raise OSError("ledger store gone")

    b = ReservationBook(limit_usd=lambda: 1.0, spent_usd=boom, day=lambda: "d")
    with b.hold(Decimal("0.5")) as reservation:
        assert reservation is None                       # the call goes on


def test_a_race_between_runs_reserves_atomically():
    ledger = Ledger(limit=1.0, spent=0.0)
    b = book(ledger)
    granted, refused = [], []

    def worker() -> None:
        try:
            granted.append(b.reserve(Decimal("0.25")))
        except SpendLimitReachedError:
            refused.append(1)

    threads = [threading.Thread(target=worker) for _ in range(12)]
    for thread in threads:
        thread.start()
    for thread in threads:
        thread.join()
    assert len(granted) == 4 and len(refused) == 8       # 4 × 0.25 = the limit, exactly


def test_overshoot_is_explained_in_plain_words():
    assert overshoot_note(0) == ""
    assert "already on their way" in overshoot_note(2)
