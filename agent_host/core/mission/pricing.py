"""Model prices for cost estimates and the daily spend cap: a float facade over the one
PriceCatalog (Session 7, ADR-0003; ``core/accounting/price_catalog.py``).

The run board's cost (Session 1), the daily cap (Session 3) and the usage meter (Session 6) call
``call_cost``; every rate lives in ``core/accounting/gemini_rates.py`` as a dated Decimal row
with its source. Thinking tokens bill at the output rate. A model the catalog doesn't know is
priced at the highest rates in force and marked estimated: an unknown or renamed model must
never count as free against the owner's limit.
"""

from __future__ import annotations

from dataclasses import dataclass
from datetime import date
from typing import Final

from agent_host.contracts.types.accounting import UsageStatus
from agent_host.contracts.types.usage import ModelCallUsage
from agent_host.core.accounting.normalize import quantities_from_call
from agent_host.core.accounting.price_catalog import DEFAULT_CATALOG

PRICES_AS_OF: Final = "2026-10-26"          # Session 3's first rows
CACHED_PRICES_AS_OF: Final = "2026-10-27"   # Session 6's cached input rates
CATALOG_VERIFIED_ON: Final = DEFAULT_CATALOG.verified_on.isoformat()


@dataclass(frozen=True)
class CallCost:
    usd: float
    estimated: bool


def call_cost(call: ModelCallUsage, *, on: date | None = None) -> CallCost:
    """The cost of one model call on its local day (today by default). Never raises."""
    try:
        quantities, reasons = quantities_from_call(call)
        priced = DEFAULT_CATALOG.price(quantities, provider="gemini", model=call.model,
                                       on=on or date.today())
    except Exception:  # pricing must never break a model call or the cap
        return CallCost(0.0, True)
    # Session 6: a suspect cached count (a reason) or speculative work is never "actual".
    return CallCost(float(priced.total), priced.status != UsageStatus.ACTUAL or bool(reasons)
                    or bool(getattr(call, "speculative", False)))
