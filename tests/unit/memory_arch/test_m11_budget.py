"""M11's hard budget (owner: "up to $15", supervised): a call starts only if everything already
spent, everything reserved by calls in flight and this call's worst case all fit under the cap.
Fail-closed: a broken estimate or an unreviewed client method never spends."""

from __future__ import annotations

import threading
from datetime import date
from decimal import Decimal

import pytest

from agent_host.core.evaluation.budget import (
    BudgetExhausted, HardBudget, worst_case_cost,
)

ON = date(2026, 10, 27)


def test_a_call_that_would_cross_the_cap_never_starts():
    budget = HardBudget(Decimal("1.00"))
    first = budget.reserve(Decimal("0.60"), label="case-1")
    with pytest.raises(BudgetExhausted, match="0.60 reserved"):
        budget.reserve(Decimal("0.41"), label="case-2")      # 0.60 + 0.41 > 1.00
    second = budget.reserve(Decimal("0.40"), label="case-2")  # exactly fits
    budget.settle(first, Decimal("0.25"))                     # real cost was lower
    budget.settle(second, Decimal("0.10"))
    status = budget.status()
    assert (status.spent, status.reserved, status.open_calls) == (Decimal("0.35"), 0, 0)
    assert budget.reserve(Decimal("0.65"), label="case-3")   # the room comes back after settle


def test_concurrent_calls_cannot_jointly_overshoot():
    budget = HardBudget(Decimal("15"))
    started: list[object] = []
    refused: list[str] = []
    barrier = threading.Barrier(40)

    def attempt(n: int) -> None:
        barrier.wait()
        try:
            started.append(budget.reserve(Decimal("0.50"), label=f"call-{n}"))
        except BudgetExhausted:
            refused.append(f"call-{n}")

    threads = [threading.Thread(target=attempt, args=(n,)) for n in range(40)]
    for thread in threads:
        thread.start()
    for thread in threads:
        thread.join()
    assert len(started) == 30 and len(refused) == 10           # 30 x 0.50 = 15.00 exactly
    assert budget.status().reserved == Decimal("15.00")


def test_an_actual_cost_above_the_reservation_is_counted_and_stops_the_next_call():
    budget = HardBudget(Decimal("1.00"))
    ticket = budget.reserve(Decimal("0.30"), label="case-1")
    budget.settle(ticket, Decimal("0.95"))                    # the provider billed more
    assert budget.status().spent == Decimal("0.95")
    assert budget.status().overshoot_notes == (
        "case-1 cost $0.95, more than its $0.30 worst-case estimate",)
    with pytest.raises(BudgetExhausted):
        budget.reserve(Decimal("0.06"), label="case-2")


def test_a_failed_call_releases_its_reservation_but_unknown_cost_is_charged_in_full():
    budget = HardBudget(Decimal("1.00"))
    ticket = budget.reserve(Decimal("0.40"), label="case-1")
    budget.settle(ticket, None)               # no usage came back: charged at its worst case
    assert budget.status().spent == Decimal("0.40")
    assert budget.status().unknown_cost_calls == 1     # the report keeps these out of comparisons
    released = budget.reserve(Decimal("0.20"), label="case-2")
    budget.release(released)                  # refused locally before any network call
    assert budget.status().spent == Decimal("0.40") and budget.status().reserved == 0


def test_a_settled_or_released_ticket_cannot_be_used_twice():
    budget = HardBudget(Decimal("1.00"))
    ticket = budget.reserve(Decimal("0.10"), label="case-1")
    budget.settle(ticket, Decimal("0.05"))
    with pytest.raises(ValueError, match="already closed"):
        budget.settle(ticket, Decimal("0.05"))
    with pytest.raises(ValueError, match="already closed"):
        budget.release(ticket)


@pytest.mark.parametrize("bad", [Decimal("-0.01"), Decimal("NaN"), Decimal("Infinity")])
def test_an_impossible_estimate_is_refused(bad):
    budget = HardBudget(Decimal("15"))
    with pytest.raises(BudgetExhausted, match="estimate"):
        budget.reserve(bad, label="case-1")


def test_the_cap_itself_must_be_a_positive_finite_amount_at_most_what_the_owner_allowed():
    with pytest.raises(ValueError):
        HardBudget(Decimal("0"))
    with pytest.raises(ValueError):
        HardBudget(Decimal("15.01"), ceiling=Decimal("15"))
    assert HardBudget(Decimal("15"), ceiling=Decimal("15")).status().cap == Decimal("15")


def test_the_worst_case_uses_the_highest_applicable_rate_and_the_full_output_limit():
    # gemini-3.6-flash: no long-context tier in the catalog; output at its output rate.
    small = worst_case_cost("gemini-3.6-flash", input_tokens=10_000, output_tokens=8_192, on=ON)
    assert small.amount > 0 and small.estimated is False
    # More input never costs less, and a longer output limit never costs less.
    assert worst_case_cost("gemini-3.6-flash", input_tokens=20_000, output_tokens=8_192,
                           on=ON).amount > small.amount
    assert worst_case_cost("gemini-3.6-flash", input_tokens=10_000, output_tokens=16_384,
                           on=ON).amount > small.amount
    # A model the catalog doesn't know is priced at the highest rates in force, marked estimated.
    unknown = worst_case_cost("mystery-model", input_tokens=10_000, output_tokens=8_192, on=ON)
    assert unknown.estimated is True and unknown.amount >= small.amount
