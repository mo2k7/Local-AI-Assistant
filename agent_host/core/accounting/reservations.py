"""Atomic spend reservations across concurrent runs (Session 7, spec §18; Session 3's rules).

Only when the owner has set a daily limit. Before a model call, its estimated cost is reserved
against ``limit − spent − already reserved``; a call that doesn't fit is refused before it
starts, so concurrent calls can't each overshoot. Every exit path settles or releases its
reservation (a context manager does both), and a new local day clears whatever is left.
The book is fail-safe: if it breaks, it logs and allows the call (only the guard's own refusal
blocks), and it never lowers a model, effort or output limit to make a call fit.
"""

from __future__ import annotations

import logging
import secrets
import threading
from collections.abc import Callable, Iterator
from contextlib import contextmanager
from dataclasses import dataclass
from decimal import Decimal
from typing import Final

from agent_host.contracts.types.errors import SpendLimitReachedError

logger = logging.getLogger(__name__)
ZERO: Final = Decimal(0)


@dataclass(frozen=True)
class Reservation:
    token: str
    amount: Decimal
    day: str


@dataclass(frozen=True)
class BookStatus:
    day: str
    reserved: Decimal
    open_reservations: int


class ReservationBook:
    def __init__(self, *, limit_usd: Callable[[], float | None],
                 spent_usd: Callable[[], float], day: Callable[[], str]) -> None:
        self._limit, self._spent, self._day = limit_usd, spent_usd, day
        self._lock = threading.Lock()
        self._open: dict[str, Reservation] = {}
        self._book_day = ""

    def _roll_locked(self, today: str) -> None:
        if today != self._book_day:
            if self._open:
                logger.info("spend reservations: %d left over cleared at rollover",
                            len(self._open))
            self._open.clear()
            self._book_day = today

    def reserve(self, estimate_usd: Decimal) -> Reservation | None:
        """None when no limit is set (nothing to reserve against). Raises
        ``SpendLimitReachedError`` when the call doesn't fit."""
        if estimate_usd < 0:
            estimate_usd = ZERO
        limit = self._limit()
        if limit is None:
            return None
        spent = Decimal(str(self._spent()))
        today = self._day()
        with self._lock:
            self._roll_locked(today)
            reserved = sum((r.amount for r in self._open.values()), ZERO)
            cap = Decimal(str(limit))
            # As before, one call may start while today's spend is under the limit. What the
            # book adds: a further concurrent call that would push past it is refused.
            over_now = spent >= cap
            crowded = bool(self._open) and spent + reserved + estimate_usd > cap
            if over_now or crowded:
                raise SpendLimitReachedError(float(spent + reserved), float(limit))
            reservation = Reservation(secrets.token_hex(8), estimate_usd, today)
            self._open[reservation.token] = reservation
            return reservation

    def release(self, reservation: Reservation | None) -> None:
        """The call ended (actual usage is recorded by the ledger itself)."""
        if reservation is None:
            return
        with self._lock:
            self._open.pop(reservation.token, None)

    def status(self) -> BookStatus:
        with self._lock:
            self._roll_locked(self._day())
            return BookStatus(self._book_day, sum((r.amount for r in self._open.values()), ZERO),
                              len(self._open))

    @contextmanager
    def hold(self, estimate_usd: Decimal) -> Iterator[Reservation | None]:
        """Reserve for the duration of one call; released on every exit path (success, error,
        cancellation, timeout, the guard's own refusal further down)."""
        try:
            reservation = self.reserve(estimate_usd)
        except SpendLimitReachedError:
            raise
        except Exception as exc:       # a broken book never blocks a call
            logger.warning("spend reservation failed open: %s", type(exc).__name__)
            reservation = None
        try:
            yield reservation
        finally:
            self.release(reservation)


def overshoot_note(open_reservations: int) -> str:
    """Why spend can pass the limit a little (spec §18): calls already sent finish and bill."""
    if open_reservations <= 0:
        return ""
    return (f"{open_reservations} request(s) were already on their way when the limit was "
            "reached; they finish and are billed, so today's total can end slightly above it.")
