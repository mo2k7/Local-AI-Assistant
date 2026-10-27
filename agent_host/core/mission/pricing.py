"""Model prices for cost estimates and the daily spend cap.

Prices are US dollars per million tokens, as published for the Gemini API on
``PRICES_AS_OF``. Thinking tokens bill at the output rate. A model the table doesn't know
is priced at the table's highest rates and marked estimated: an unknown or renamed model
must never count as free against the owner's limit.
"""

from __future__ import annotations

from dataclasses import dataclass
from typing import Final

from agent_host.contracts.types.usage import ModelCallUsage

PRICES_AS_OF: Final = "2026-10-26"
_PER_TOKEN: Final = 1e-6


@dataclass(frozen=True)
class ModelPrice:
    prefix: str
    input_per_m: float
    output_per_m: float
    long_input_per_m: float | None = None
    long_output_per_m: float | None = None
    long_threshold: int | None = None      # prompt tokens above this use the long rates


@dataclass(frozen=True)
class CallCost:
    usd: float
    estimated: bool


_LONG = 200_000
PRICES: Final[tuple[ModelPrice, ...]] = (
    ModelPrice("gemini-3.1-pro", 2.00, 12.00, 4.00, 18.00, _LONG),
    ModelPrice("gemini-3-pro", 2.00, 12.00, 4.00, 18.00, _LONG),
    ModelPrice("gemini-3.5-flash", 1.50, 9.00),
    ModelPrice("gemini-3-flash", 0.50, 3.00),
    ModelPrice("gemini-3.1-flash-lite", 0.25, 1.50),
    ModelPrice("gemini-2.5-pro", 1.25, 10.00, 2.50, 15.00, _LONG),
    ModelPrice("gemini-2.5-flash-lite", 0.10, 0.40),
    ModelPrice("gemini-2.5-flash", 0.30, 2.50),
)
# Longest prefix first, so "gemini-2.5-flash-lite" never matches "gemini-2.5-flash".
_BY_PREFIX: Final = tuple(sorted(PRICES, key=lambda price: len(price.prefix), reverse=True))
_FALLBACK: Final = ModelPrice(
    "unknown",
    max(max(p.input_per_m, p.long_input_per_m or 0.0) for p in PRICES),
    max(max(p.output_per_m, p.long_output_per_m or 0.0) for p in PRICES),
)


def price_for(model: str) -> ModelPrice | None:
    name = model.strip().lower().removeprefix("models/")
    return next((price for price in _BY_PREFIX if name.startswith(price.prefix)), None)


def call_cost(call: ModelCallUsage) -> CallCost:
    """The cost of one model call. Never raises."""
    known = price_for(call.model)
    price = known or _FALLBACK
    prompt = call.prompt_tokens or 0
    output = (call.candidates_tokens or 0) + (call.thoughts_tokens or 0)
    long_context = price.long_threshold is not None and prompt > price.long_threshold
    input_rate = price.long_input_per_m if long_context else price.input_per_m
    output_rate = price.long_output_per_m if long_context else price.output_per_m
    usd = (prompt * (input_rate or price.input_per_m)
           + output * (output_rate or price.output_per_m)) * _PER_TOKEN
    unreported = call.prompt_tokens is None or call.candidates_tokens is None
    return CallCost(usd, known is None or unreported)
