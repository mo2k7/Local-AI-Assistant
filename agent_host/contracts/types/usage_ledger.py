"""The usage ledger's value types (Session 6, the usage meter). Stdlib only.

Counts and dollars per local day, per model and per chat (a chat is a conversation session;
an agent run's thread is one too). Counts only: no prompt, answer, title or model text.
"""

from __future__ import annotations

import math
from collections.abc import Mapping
from dataclasses import dataclass, field
from typing import Any

_COUNT_KEYS = ("calls", "tokens_in", "tokens_out", "tokens_thinking", "tokens_cached")


@dataclass(frozen=True)
class UsageTotals:
    calls: int = 0
    tokens_in: int = 0          # every input token, cached ones included
    tokens_out: int = 0
    tokens_thinking: int = 0
    tokens_cached: int = 0      # the part of tokens_in served from the provider's cache
    cost_usd: float = 0.0       # priced by core/mission/pricing.py
    estimated: bool = False     # an unknown model, an unreported count or a bad cached count

    def __post_init__(self) -> None:
        for key in _COUNT_KEYS:
            value = getattr(self, key)
            if isinstance(value, bool) or not isinstance(value, int) or value < 0:
                raise ValueError(f"{key} must be an int >= 0")
        if (isinstance(self.cost_usd, bool) or not isinstance(self.cost_usd, (int, float))
                or not math.isfinite(self.cost_usd) or self.cost_usd < 0):
            raise ValueError("cost_usd must be a finite number >= 0")
        if not isinstance(self.estimated, bool):
            raise ValueError("estimated must be a bool")

    def plus(self, other: UsageTotals) -> UsageTotals:
        return UsageTotals(self.calls + other.calls, self.tokens_in + other.tokens_in,
                           self.tokens_out + other.tokens_out,
                           self.tokens_thinking + other.tokens_thinking,
                           self.tokens_cached + other.tokens_cached,
                           self.cost_usd + other.cost_usd, self.estimated or other.estimated)

    def to_wire(self) -> dict[str, Any]:
        return {"calls": self.calls, "tokens_in": self.tokens_in, "tokens_out": self.tokens_out,
                "tokens_thinking": self.tokens_thinking, "tokens_cached": self.tokens_cached,
                "cost_usd": round(self.cost_usd, 6), "estimated": self.estimated}

    @classmethod
    def from_wire(cls, value: object) -> UsageTotals:
        if not isinstance(value, Mapping):
            raise ValueError("usage totals must be an object")
        unknown = set(value) - {*_COUNT_KEYS, "cost_usd", "estimated"}
        if unknown:
            raise ValueError("unknown usage totals keys")
        return cls(calls=value.get("calls", 0), tokens_in=value.get("tokens_in", 0),
                   tokens_out=value.get("tokens_out", 0),
                   tokens_thinking=value.get("tokens_thinking", 0),
                   tokens_cached=value.get("tokens_cached", 0),
                   cost_usd=value.get("cost_usd", 0.0), estimated=value.get("estimated", False))


@dataclass(frozen=True)
class UsageDay:
    """One local calendar day (``YYYY-MM-DD``)."""
    day: str
    by_model: Mapping[str, UsageTotals] = field(default_factory=dict)
    by_chat: Mapping[str, UsageTotals] = field(default_factory=dict)
    # The part spent preparing drafts while the owner typed (speculative recall).
    speculative: UsageTotals = field(default_factory=UsageTotals)


@dataclass(frozen=True)
class UsageLedgerState:
    """What the store keeps: the newest days, and each chat's lifetime total."""
    days: tuple[UsageDay, ...] = ()
    chats: Mapping[str, UsageTotals] = field(default_factory=dict)
