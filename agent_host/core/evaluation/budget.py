"""M11's hard benchmark budget (owner-authorized, owner-supervised; runbook "Owner-supervised M11
run").

A model call may start only if what is already spent, what calls in flight have reserved and
this call's worst-case cost all fit under the cap. The reservation is atomic (concurrent calls
can't each squeeze in), it is settled to the real cost when the call returns, and a call whose
cost can't be read back is charged at its full worst case. Unlike the app's daily book
(``core/accounting/reservations.py``, which fails open so a broken book never blocks the owner),
this one fails closed: anything it can't account for doesn't run.
"""

from __future__ import annotations

import secrets
import threading
from dataclasses import dataclass, field
from datetime import date
from decimal import Decimal
from typing import Final

from agent_host.core.accounting.price_catalog import DEFAULT_CATALOG

ZERO: Final = Decimal(0)
_PER_M: Final = Decimal(1_000_000)


class BudgetExhausted(RuntimeError):
    """The next call can't start: it would (or might) take the run past its cap."""


@dataclass(frozen=True)
class Ticket:
    token: str
    amount: Decimal
    label: str


@dataclass(frozen=True)
class BudgetStatus:
    cap: Decimal
    spent: Decimal
    reserved: Decimal
    open_calls: int
    calls: int
    refused: int
    overshoot_notes: tuple[str, ...] = ()
    unknown_cost_calls: int = 0          # settled at their worst case: usage never arrived

    @property
    def remaining(self) -> Decimal:
        return self.cap - self.spent - self.reserved


@dataclass(frozen=True)
class WorstCase:
    amount: Decimal
    estimated: bool          # the model isn't in the catalog: highest rates in force


@dataclass
class HardBudget:
    cap: Decimal
    ceiling: Decimal | None = None          # what the owner authorized; the cap can't exceed it
    _lock: threading.Lock = field(default_factory=threading.Lock, repr=False)
    _open: dict[str, Ticket] = field(default_factory=dict, repr=False)
    _spent: Decimal = ZERO
    _calls: int = 0
    _refused: int = 0
    _unknown: int = 0
    _notes: list[str] = field(default_factory=list, repr=False)

    def __post_init__(self) -> None:
        if not isinstance(self.cap, Decimal) or not self.cap.is_finite() or self.cap <= 0:
            raise ValueError("the budget cap must be a positive amount of dollars")
        if self.ceiling is not None and self.cap > self.ceiling:
            raise ValueError(f"the cap ${self.cap} is above the authorized ${self.ceiling}")

    def reserve(self, worst: Decimal, *, label: str) -> Ticket:
        """Hold ``worst`` dollars for one call, or refuse it (BudgetExhausted)."""
        if not isinstance(worst, Decimal) or not worst.is_finite() or worst < 0:
            with self._lock:
                self._refused += 1
            raise BudgetExhausted(f"{label}: no usable cost estimate, so it doesn't run")
        with self._lock:
            reserved = sum((t.amount for t in self._open.values()), ZERO)
            if self._spent + reserved + worst > self.cap:
                self._refused += 1
                raise BudgetExhausted(
                    f"{label} could cost up to ${worst:.2f}: ${self._spent:.2f} spent and "
                    f"${reserved:.2f} reserved leave ${self.cap - self._spent - reserved:.2f} "
                    f"of the ${self.cap:.2f} cap")
            ticket = Ticket(secrets.token_hex(8), worst, label)
            self._open[ticket.token] = ticket
            return ticket

    def settle(self, ticket: Ticket, actual: Decimal | None) -> None:
        """The call returned: its real cost replaces the reservation. Unknown cost (no usage
        came back) is charged at the reserved worst case."""
        with self._lock:
            if self._open.pop(ticket.token, None) is None:
                raise ValueError("that reservation is already closed")
            unknown = actual is None or not actual.is_finite() or actual < 0
            cost = ticket.amount if unknown or actual is None else actual
            self._unknown += int(unknown)
            if cost > ticket.amount:
                self._notes.append(f"{ticket.label} cost ${cost:.2f}, more than its "
                                   f"${ticket.amount:.2f} worst-case estimate")
            self._spent += cost
            self._calls += 1

    def release(self, ticket: Ticket) -> None:
        """The call never reached the provider (refused or failed locally first)."""
        with self._lock:
            if self._open.pop(ticket.token, None) is None:
                raise ValueError("that reservation is already closed")

    def status(self) -> BudgetStatus:
        with self._lock:
            reserved = sum((t.amount for t in self._open.values()), ZERO)
            return BudgetStatus(self.cap, self._spent, reserved, len(self._open), self._calls,
                                self._refused, tuple(self._notes), self._unknown)


def worst_case_cost(model: str, *, input_tokens: int, output_tokens: int,
                    on: date | None = None) -> WorstCase:
    """The most one call can cost: every input token uncached at the highest input rate the
    model has (long-context included), and the whole output limit (thinking included) at its
    highest output rate. A model the catalog doesn't know uses the highest rates in force."""
    day = on or date.today()
    card, _ = DEFAULT_CATALOG.rate_for("gemini", model, on=day)
    estimated = card is None
    if card is None:
        card = DEFAULT_CATALOG.fallback_rates("gemini", model, on=day)
    input_rate = max(card.input_per_m, card.long_input_per_m or ZERO)
    output_rate = max(card.output_per_m, card.long_output_per_m or ZERO)
    amount = (Decimal(max(0, input_tokens)) * input_rate
              + Decimal(max(0, output_tokens)) * output_rate) / _PER_M
    return WorstCase(amount, estimated)
