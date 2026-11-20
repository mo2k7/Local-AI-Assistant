"""What a best-of-N group may cost, shown before it starts (Session 3, landing 2).

From the owner's own recent ended runs on that model when there are at least three (n × the
25th percentile, median and highest), else from a typical run priced through
``pricing.call_cost`` (60,000 tokens in, 4,000 out: half to three times that). Always an
estimate; the daily cap and each run's budget still apply.
"""

from __future__ import annotations

import statistics
from collections.abc import Sequence
from dataclasses import dataclass
from typing import Any, Final, Literal

from agent_host.contracts.types.mission import usd
from agent_host.contracts.types.usage import ModelCallUsage
from agent_host.core.mission.pricing import call_cost

MIN_RECENT: Final = 3
TYPICAL_PROMPT_TOKENS: Final = 60_000
TYPICAL_OUTPUT_TOKENS: Final = 4_000
DEFAULT_MODEL: Final = "gemini-2.5-pro"


@dataclass(frozen=True)
class Estimate:
    low: float
    typical: float
    high: float
    basis: Literal["recent", "typical"]

    def to_wire(self) -> dict[str, Any]:
        return {"low_usd": self.low, "typical_usd": self.typical, "high_usd": self.high,
                "basis": self.basis}


def estimate_variants(n: int, model: str | None, recent_costs: Sequence[float]) -> Estimate:
    costs = sorted(c for c in recent_costs if c >= 0)
    if len(costs) >= MIN_RECENT:
        low = costs[int(0.25 * (len(costs) - 1))]
        return Estimate(usd(n * low), usd(n * statistics.median(costs)), usd(n * costs[-1]),
                        "recent")
    one = call_cost(ModelCallUsage(model or DEFAULT_MODEL, TYPICAL_PROMPT_TOKENS,
                                   TYPICAL_OUTPUT_TOKENS, 0)).usd
    return Estimate(usd(n * one / 2), usd(n * one), usd(n * one * 3), "typical")
