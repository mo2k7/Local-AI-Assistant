"""Estimated model cost for run budgets and the board (USD per 1M tokens, list prices).

An estimate, not a bill: it is what the board shows and what ``max_cost_usd`` caps.
Thinking tokens bill as output. Unknown models use the ``default`` row.
"""

from __future__ import annotations

from collections.abc import Mapping
from typing import Final

from agent_host.contracts.types.usage import Usage

# (input, output) USD per 1M tokens. Matched by the longest prefix of the bare model id.
PRICE_TABLE: Final[Mapping[str, tuple[float, float]]] = {
    "gemini-2.5-pro": (1.25, 10.00),
    "gemini-2.5-flash-lite": (0.10, 0.40),
    "gemini-2.5-flash": (0.30, 2.50),
    "gemini-3-pro": (2.00, 12.00),
    "gemini-3-flash": (0.50, 3.00),
    "default": (0.30, 2.50),
}


def _row(model: str) -> tuple[float, float]:
    bare = model.rsplit("/", 1)[-1].strip().lower()
    matches = [key for key in PRICE_TABLE if key != "default" and bare.startswith(key)]
    return PRICE_TABLE[max(matches, key=len)] if matches else PRICE_TABLE["default"]


def estimate_cost_usd(model: str, tokens_in: int, tokens_out: int,
                      tokens_thinking: int) -> float:
    price_in, price_out = _row(model)
    billed_in = max(0, tokens_in)
    billed_out = max(0, tokens_out) + max(0, tokens_thinking)
    return (billed_in * price_in + billed_out * price_out) / 1_000_000


def run_tokens(usage: Usage) -> int:
    """Every token a run used: input + output + thinking (unreported counts are 0)."""
    return sum(count or 0 for count in (usage.tokens_in, usage.tokens_out, usage.tokens_thinking))
