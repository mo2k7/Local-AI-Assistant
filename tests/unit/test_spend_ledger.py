"""Session 3: the daily spend ledger, its cap and the model-call guard."""

import math
import threading

import pytest

from agent_host.contracts.ports.spend import SpendState
from agent_host.contracts.types.errors import AdapterError, SpendLimitReachedError
from agent_host.contracts.types.usage import (
    ModelCallUsage, check_model_call, install_model_call_guard,
)
from agent_host.core.mission.spend import MAX_LIMIT_USD, SpendLedger

PRO_150 = ModelCallUsage("gemini-2.5-pro", 400_000, 50_000, 0)   # 400k*2.5e-6 + 50k*15e-6 = $1.75


class Clock:
    def __init__(self, ms: int = 1_000_000) -> None:
        self.ms = ms

    def wall_ms(self) -> int:
        return self.ms

    def monotonic_ms(self) -> int:
        return self.ms


class MemoryStore:
    def __init__(self, state: SpendState | None = None, broken: bool = False) -> None:
        self.state, self.broken, self.saves = state, broken, 0

    def load(self) -> SpendState | None:
        if self.broken:
            raise AdapterError("corrupt", source="test")
        return self.state

    def save(self, state: SpendState) -> None:
        self.state, self.saves = state, self.saves + 1

    def quarantine(self) -> None:
        self.quarantined = True


def day_of(ms: int) -> str:
    """A fake local calendar: each day is 1,000,000 ms long."""
    return f"day-{ms // 1_000_000}"


def make_ledger(*, limit=None, store=None, clock=None) -> SpendLedger:
    store = store or MemoryStore(SpendState("day-1", 0.0, False, limit))
    ledger = SpendLedger(store, clock or Clock(), local_day=day_of)
    ledger.load()
    return ledger


def test_spend_limit_blocks_new_runs():
    ledger = make_ledger(limit=1.00)
    assert ledger.check().allowed
    ledger.record(PRO_150)
    check = ledger.check()
    assert not check.allowed and check.status.blocked
    assert check.status.spent_usd == pytest.approx(1.75)
    with pytest.raises(SpendLimitReachedError) as caught:
        ledger.guard()
    assert caught.value.limit_usd == 1.00 and caught.value.spent_usd == pytest.approx(1.75)


def test_no_limit_never_blocks():
    ledger = make_ledger()
    for _ in range(50):
        ledger.record(PRO_150)
    assert ledger.check().allowed
    ledger.guard()


def test_spend_rolls_over_at_local_midnight():
    clock = Clock(1_999_999)                       # last ms of day-1
    ledger = make_ledger(limit=1.00, clock=clock)
    ledger.record(PRO_150)
    assert ledger.status().day == "day-1" and ledger.status().blocked
    clock.ms = 2_000_001                           # day-2
    status = ledger.status()
    assert status.day == "day-2" and status.spent_usd == 0 and not status.blocked
    assert status.limit_usd == 1.00                # the limit carries over
    ledger.record(ModelCallUsage("gemini-2.5-flash", 1_000, 0, 0))
    assert ledger.status().spent_usd == pytest.approx(0.0003)


def test_lowering_is_not_loosening_and_raising_unblocks():
    ledger = make_ledger(limit=1.00)
    ledger.record(PRO_150)
    assert not ledger.is_loosening(0.5)
    assert ledger.is_loosening(5.0) and ledger.is_loosening(None)
    ledger.set_limit(5.0)
    assert ledger.check().allowed


def test_setting_first_limit_is_not_loosening():
    ledger = make_ledger()
    assert not ledger.is_loosening(2.0)
    assert not ledger.is_loosening(None)            # off -> off changes nothing


@pytest.mark.parametrize("bad", [0, -1, 1e9, math.nan, math.inf, True, "5"])
def test_limit_bounds_rejected(bad):
    with pytest.raises(ValueError):
        make_ledger().set_limit(bad)
    assert MAX_LIMIT_USD == 10_000.0


def test_set_limit_saves_immediately():
    store = MemoryStore(SpendState("day-1", 0.0, False, None))
    ledger = make_ledger(store=store)
    ledger.set_limit(3.0)
    assert store.saves == 1 and store.state.limit_usd == 3.0


def test_corrupt_store_resets_spend_but_flags_it():
    store = MemoryStore(broken=True)
    ledger = make_ledger(store=store)
    status = ledger.status()
    assert status.reset and status.spent_usd == 0 and status.limit_usd is None
    assert store.quarantined


def test_stored_spend_for_today_is_restored():
    ledger = make_ledger(store=MemoryStore(SpendState("day-1", 0.75, True, 1.0)))
    status = ledger.status()
    assert status.spent_usd == 0.75 and status.estimated and not status.reset


def test_stored_spend_from_yesterday_is_dropped():
    ledger = make_ledger(store=MemoryStore(SpendState("day-0", 9.0, False, 1.0)))
    assert ledger.status().spent_usd == 0 and ledger.status().limit_usd == 1.0


def test_unknown_model_marks_status_estimated():
    ledger = make_ledger()
    ledger.record(ModelCallUsage("gemini-9-ultra", 10, 10, 0))
    assert ledger.status().estimated


def test_record_is_thread_safe():
    ledger = make_ledger()
    call = ModelCallUsage("gemini-2.5-flash", 1_000_000, 0, 0)   # $0.30
    threads = [threading.Thread(target=lambda: [ledger.record(call) for _ in range(100)])
               for _ in range(8)]
    for thread in threads:
        thread.start()
    for thread in threads:
        thread.join()
    assert ledger.status().spent_usd == pytest.approx(800 * 0.30)


@pytest.mark.asyncio
async def test_flush_writes_only_when_dirty():
    store = MemoryStore(SpendState("day-1", 0.0, False, None))
    ledger = make_ledger(store=store)
    await ledger.flush()
    assert store.saves == 0
    ledger.record(PRO_150)
    await ledger.flush()
    assert store.saves == 1 and store.state.spent_usd == pytest.approx(1.75)
    await ledger.flush()
    assert store.saves == 1


@pytest.mark.asyncio
async def test_on_change_fires_after_record_and_limit_changes():
    ledger = make_ledger(limit=1.0)
    seen = []
    ledger.on_change(seen.append)
    ledger.record(PRO_150)
    await ledger.flush()
    ledger.set_limit(4.0)
    assert [s.blocked for s in seen] == [True, False]


@pytest.mark.asyncio
async def test_start_and_stop_flush_on_exit():
    store = MemoryStore(SpendState("day-1", 0.0, False, None))
    ledger = SpendLedger(store, Clock(), local_day=day_of, flush_seconds=60)
    await ledger.start()
    ledger.record(PRO_150)
    await ledger.stop()
    assert store.state.spent_usd == pytest.approx(1.75)


def test_model_call_guard_raises_when_installed_and_blocked():
    ledger = make_ledger(limit=1.0)
    install_model_call_guard(ledger.guard)
    try:
        check_model_call()
        ledger.record(PRO_150)
        with pytest.raises(SpendLimitReachedError):
            check_model_call()
    finally:
        install_model_call_guard(None)
    check_model_call()   # no guard: no-op


def test_guard_failure_other_than_limit_never_blocks_a_call():
    def broken() -> None:
        raise RuntimeError("bug")

    install_model_call_guard(broken)
    try:
        check_model_call()
    finally:
        install_model_call_guard(None)
