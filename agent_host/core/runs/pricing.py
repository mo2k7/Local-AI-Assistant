"""Estimated model cost of a run: mission control's price table (one table, one truth).

The board's per-run cost and the daily spend cap (Session 3, ``core/mission/pricing.py``) use
the same prices, so a run can't look cheap on its card and still hit the cap. Unknown models
are priced at the highest rates there.
"""

from __future__ import annotations

from typing import Final

from agent_host.contracts.types.usage import MAX_MODEL_ID_CHARS, ModelCallUsage, Usage
from agent_host.core.mission.pricing import call_cost

_UNKNOWN_MODEL: Final = "unknown"


def estimate_cost_usd(model: str, tokens_in: int, tokens_out: int,
                      tokens_thinking: int, tokens_cached: int = 0) -> float:
    """USD for these counts (a delta of a run's usage, folded in before each model call).
    ``tokens_cached`` is the part of ``tokens_in`` served from the provider's cache (Session 6:
    the same cached rates as the usage meter and the daily cap)."""
    counts = [max(0, value) for value in (tokens_in, tokens_out, tokens_thinking)]
    if not any(counts):
        return 0.0
    name = (model or "").strip()[:MAX_MODEL_ID_CHARS] or _UNKNOWN_MODEL
    cached = min(max(0, tokens_cached), counts[0])
    return float(call_cost(ModelCallUsage(name, prompt_tokens=counts[0],
                                          candidates_tokens=counts[1],
                                          thoughts_tokens=counts[2],
                                          cached_tokens=cached or None)).usd)


def run_tokens(usage: Usage) -> int:
    """Every token a run used: input + output + thinking (unreported counts are 0)."""
    return sum(count or 0 for count in (usage.tokens_in, usage.tokens_out, usage.tokens_thinking))
