"""The per-call usage journal: one entry per billed or possibly billed model operation
(Session 7, spec §18; ADR-0003). The second view of the one UsageLedger beside Session 6's
aggregates.

``observe`` is a usage observer (``contracts/types/usage.add_usage_observer``): it runs on the
model-call thread, keeps memory only, under a lock, and never raises. ``flush`` writes from the
event loop through a worker thread. Ingestion is idempotent on ``call_id``; a later, more
complete report for the same call replaces an unknown or estimated one (reconciliation).
"""

from __future__ import annotations

import asyncio
import logging
import threading
import time
import uuid
from collections.abc import Callable
from dataclasses import dataclass
from datetime import date
from decimal import Decimal
from typing import Any, Final

from agent_host.contracts.ports.memory_arch import UsageJournalStorePort
from agent_host.contracts.types.accounting import (
    ZERO, BilledOperation, BillingQuantities, CallOutcome, Charged, PricedCost, UsageEntry,
    UsageStatus, current_operation,
)
from agent_host.contracts.types.runs import run_id_of
from agent_host.core.accounting.normalize import envelope_from_call, quantities_from_call
from agent_host.core.accounting.price_catalog import PriceCatalog

logger = logging.getLogger(__name__)
MAX_PENDING: Final = 20_000
_RANK: Final = {UsageStatus.UNKNOWN: 0, UsageStatus.ESTIMATE: 1, UsageStatus.ACTUAL: 2}

Attribution = Callable[[], "tuple[str, str] | None"]


def local_day_of(at_ms: int) -> str:
    return time.strftime("%Y-%m-%d", time.localtime(at_ms / 1000))


def _default_attribution() -> tuple[str, str] | None:
    from agent_host.contracts.types import usage as usage_types

    current = getattr(usage_types, "current_usage_attribution", None)
    found = current() if callable(current) else None
    if found is None:
        return None
    return str(getattr(found, "session_id", "")), str(getattr(found, "request_id", ""))


@dataclass(frozen=True)
class JournalSummary:
    calls: int
    actual_usd: Decimal
    estimate_usd: Decimal
    unknown_calls: int
    possibly_charged_calls: int

    @property
    def total_usd(self) -> Decimal:
        return self.actual_usd + self.estimate_usd


class UsageJournal:
    def __init__(self, store: UsageJournalStorePort, catalog: PriceCatalog, *,
                 clock_ms: Callable[[], int] = lambda: time.time_ns() // 1_000_000,
                 local_day: Callable[[int], str] = local_day_of,
                 attribution: Attribution = _default_attribution,
                 provider: str = "gemini") -> None:
        self._store, self._catalog = store, catalog
        self._clock, self._local_day = clock_ms, local_day
        self._attribution, self._provider = attribution, provider
        self._lock = threading.Lock()
        self._pending: dict[str, UsageEntry] = {}
        self.dropped = 0

    # -- intake (any thread, never raises) ------------------------------------------

    def observe(self, call: Any) -> None:
        try:
            entry = self._entry_for_call(call)
        except Exception as exc:
            logger.warning("usage journal skipped a report: %s", type(exc).__name__)
            return
        self._enqueue(entry)

    def observe_attempt(self, call: Any) -> None:
        """An attempt observer (``contracts/types/usage.add_attempt_observer``): a call that
        ended without usage. Recorded as possibly charged, with its cost unknown."""
        outcome = CallOutcome.CANCELLED if getattr(call, "outcome", "") == "cancelled" \
            else CallOutcome.FAILED
        self.record_attempt(call_id=str(getattr(call, "call_id", "") or uuid.uuid4().hex),
                            model=str(getattr(call, "model", "") or "unknown"),
                            outcome=outcome, estimated_input_tokens=None)

    def record_attempt(self, *, call_id: str, model: str, outcome: CallOutcome,
                       estimated_input_tokens: int | None, charged: Charged = Charged.POSSIBLE,
                       operation: BilledOperation | None = None) -> None:
        """A call that produced no usage report: failed, cancelled or lost in transit. The
        provider may still have billed it, so it is recorded, never assumed free."""
        try:
            quantities = BillingQuantities(ordinary_input=estimated_input_tokens,
                                           prompt_total=estimated_input_tokens)
            entry = self._make_entry(call_id=call_id, model=model, quantities=quantities,
                                     reasons=("no_usage_reported",) if estimated_input_tokens
                                     is None else ("input_estimated_from_request",),
                                     outcome=outcome, charged=charged, operation=operation,
                                     extra={})
        except Exception as exc:
            logger.warning("usage journal skipped an attempt: %s", type(exc).__name__)
            return
        self._enqueue(entry)

    def _enqueue(self, entry: UsageEntry) -> None:
        with self._lock:
            known = self._pending.get(entry.call_id)
            if known is not None and _RANK[known.status] >= _RANK[entry.status]:
                return
            if known is None and len(self._pending) >= MAX_PENDING:
                self.dropped += 1
                return
            self._pending[entry.call_id] = entry

    def _entry_for_call(self, call: Any) -> UsageEntry:
        model = getattr(call, "model", None)
        if not isinstance(model, str) or not model.strip():
            raise ValueError("a usage report names its model")
        quantities, reasons = quantities_from_call(call)
        call_id = getattr(call, "call_id", None) or uuid.uuid4().hex
        return self._make_entry(
            call_id=str(call_id), model=model, quantities=quantities, reasons=reasons,
            outcome=CallOutcome.COMPLETED, charged=Charged.YES,
            operation=getattr(call, "operation", None),
            extra={"model_version": getattr(call, "model_version", None),
                   "provider_response_id": getattr(call, "response_id", None),
                   "service_tier": getattr(call, "service_tier", None) or "standard",
                   "reasoning": getattr(call, "reasoning", None) or "",
                   "raw": envelope_from_call(call)})

    def _make_entry(self, *, call_id: str, model: str, quantities: BillingQuantities,
                    reasons: tuple[str, ...], outcome: CallOutcome, charged: Charged,
                    operation: Any, extra: dict[str, Any]) -> UsageEntry:
        at_ms = self._clock()
        day = self._local_day(at_ms)
        tier = str(extra.get("service_tier") or "standard")
        cost = self._catalog.price(quantities, provider=self._provider, model=model,
                                   on=date.fromisoformat(day), tier=tier)
        if reasons:
            status = UsageStatus.UNKNOWN if cost.status == UsageStatus.UNKNOWN \
                else UsageStatus.ESTIMATE
            cost = PricedCost(cost.total, status, cost.rate_version, cost.components,
                              tuple(dict.fromkeys((*cost.reasons, *reasons))))
        attribution = self._attribution()
        session_id, request_id = attribution if attribution is not None else ("", "")
        run_id = run_id_of(request_id)
        kind = operation if isinstance(operation, BilledOperation) else current_operation()
        if kind is None:
            kind = (BilledOperation.RUN_STEP if run_id is not None
                    else BilledOperation.CHAT if request_id else BilledOperation.OTHER)
        raw = {k: v for k, v in (extra.get("raw") or {}).items() if isinstance(v, int)}
        return UsageEntry(
            call_id=call_id[:128], provider=self._provider, model=model.strip()[:120],
            operation=kind, outcome=outcome, charged=charged, status=cost.status, at_ms=at_ms,
            local_day=day, quantities=quantities, cost=cost,
            model_version=_text(extra.get("model_version")),
            provider_response_id=_text(extra.get("provider_response_id")),
            session_id=session_id[:128], request_id=request_id[:160], run_id=run_id,
            service_tier=tier, reasoning=str(extra.get("reasoning") or "")[:40],
            raw_envelope=raw)

    # -- persistence (event loop) -----------------------------------------------------

    def take_pending(self) -> list[UsageEntry]:
        with self._lock:
            pending, self._pending = list(self._pending.values()), {}
        return pending

    async def flush(self) -> int:
        pending = self.take_pending()
        if not pending:
            return 0
        return await asyncio.to_thread(self._write, pending)

    def _write(self, pending: list[UsageEntry]) -> int:
        stored = 0
        for entry in pending:
            try:
                stored += int(self._store.ingest(entry))
            except Exception as exc:
                logger.warning("usage journal write failed: %s", type(exc).__name__)
        return stored

    async def run(self, interval_s: float = 1.0) -> None:
        """The flush pump; cancel it at shutdown (a final flush runs first)."""
        try:
            while True:
                await asyncio.sleep(interval_s)
                await self.flush()
        finally:
            await asyncio.shield(self.flush())

    # -- reads ---------------------------------------------------------------------

    def entries(self, **filters: Any) -> list[UsageEntry]:
        return self._store.entries(**filters)

    def summary(self, **filters: Any) -> JournalSummary:
        return summarize(self._store.entries(limit=100_000, **filters))

    async def request_usage(self, request_id: str, *, session_id: str) -> dict[str, Any]:
        """One prompt's usage (Session 1's receipt, its Usage tab), pending calls included."""
        await self.flush()
        entries = await asyncio.to_thread(self._store.entries, session_id=session_id,
                                          limit=100_000)
        return request_usage_wire(request_id, entries)


def summarize(entries: list[UsageEntry]) -> JournalSummary:
    actual = estimate = ZERO
    unknown = possible = 0
    for entry in entries:
        if entry.status == UsageStatus.ACTUAL:
            actual += entry.cost.total
        elif entry.status == UsageStatus.ESTIMATE:
            estimate += entry.cost.total
        else:
            unknown += 1
        possible += int(entry.charged == Charged.POSSIBLE)
    return JournalSummary(calls=len(entries), actual_usd=actual, estimate_usd=estimate,
                          unknown_calls=unknown, possibly_charged_calls=possible)


def run_usage_wire(run_id: str, entries: list[UsageEntry]) -> dict[str, Any]:
    """A run's usage for its inspector (spec §21.2): counts, model names and amounts only.
    Measured (the provider's own report) and estimated stay apart; a call whose cost isn't
    known is counted as unpriced, never as $0, and one that may have been charged says so."""
    summary = summarize(entries)
    models: dict[str, list[Any]] = {}
    unpriced = 0
    for entry in entries:
        slot = models.setdefault(entry.model[:64], [0, ZERO])
        slot[0] += 1
        if entry.status in (UsageStatus.ACTUAL, UsageStatus.ESTIMATE):
            slot[1] += entry.cost.total
        else:
            unpriced += 1
    ranked = sorted(models.items(), key=lambda item: (-item[1][1], -item[1][0], item[0]))
    return {"run_id": run_id, "calls": summary.calls,
            "measured_usd": format(summary.actual_usd, "f"),
            "estimated_usd": format(summary.estimate_usd, "f"),
            "possibly_charged_calls": summary.possibly_charged_calls,
            "unpriced_calls": unpriced,
            "models": [{"model": name, "calls": calls, "usd": format(usd, "f")}
                       for name, (calls, usd) in ranked[:8]]}


def request_usage_wire(request_id: str, entries: list[UsageEntry]) -> dict[str, Any]:
    """``run_usage_wire``'s shape for one prompt (``request_id`` instead of ``run_id``)."""
    wire = run_usage_wire("", [entry for entry in entries if entry.request_id == request_id])
    del wire["run_id"]
    return {"request_id": request_id, **wire}


def _text(value: object) -> str | None:
    return value[:200] if isinstance(value, str) and value else None
