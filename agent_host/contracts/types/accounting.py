"""Unified price catalog and usage ledger value types (Session 7, spec §18). Stdlib only.

Money is ``Decimal`` US dollars; never float arithmetic. Token counts are ints or ``None``
(unknown). An unknown count is never treated as zero: it makes the entry an estimate or unknown.
"""

from __future__ import annotations

import contextvars
from collections.abc import Iterator, Mapping
from contextlib import contextmanager
from dataclasses import dataclass, field
from datetime import date
from decimal import Decimal
from enum import StrEnum
from typing import Final

MILLION: Final = Decimal(1_000_000)
ZERO: Final = Decimal(0)


class UsageStatus(StrEnum):
    """How much of an entry's cost is measured (spec §3.4)."""

    ACTUAL = "actual"      # the provider reported every count the price needs, at a known rate
    ESTIMATE = "estimate"  # some counts or the rate were estimated (unknown model, partial counts)
    UNKNOWN = "unknown"    # no usable counts: the call may have been charged an unknown amount


class BilledOperation(StrEnum):
    """Why a model operation happened; maintenance and validation are billed like any other."""

    CHAT = "chat"
    RUN_STEP = "run_step"
    COMPUTER_USE = "computer_use"
    CLASSIFY = "classify"
    EMBEDDING = "embedding"
    COMPACTION = "compaction"
    VALIDATION = "validation"
    MAINTENANCE = "maintenance"
    PROCEDURE = "procedure"
    SPECULATIVE = "speculative"
    OTHER = "other"


class CallOutcome(StrEnum):
    COMPLETED = "completed"
    FAILED = "failed"            # the provider answered with an error
    CANCELLED = "cancelled"      # we cancelled; the provider may still have billed
    INDETERMINATE = "indeterminate"  # the response was lost; work may have happened


class Charged(StrEnum):
    YES = "yes"
    POSSIBLE = "possible"
    NO = "no"


def _check_rate(name: str, value: Decimal | None) -> None:
    if value is not None and (not isinstance(value, Decimal) or not value.is_finite()
                              or value < 0):
        raise ValueError(f"{name} must be a finite Decimal >= 0")


@dataclass(frozen=True)
class RateCard:
    """One dated price row. ``effective_until`` is exclusive; ``None`` means still in force."""

    provider: str
    model_prefix: str                      # matched against the normalized model id
    effective_from: date
    input_per_m: Decimal
    output_per_m: Decimal                  # output tokens, thinking included
    source_url: str
    verified_on: date
    endpoint: str = "generateContent"
    service_tier: str = "standard"
    currency: str = "USD"
    effective_until: date | None = None
    cached_input_per_m: Decimal | None = None
    cache_write_per_m: Decimal | None = None
    cache_storage_per_m_hour: Decimal | None = None
    long_threshold: int | None = None      # prompt tokens above this use the long rates
    long_input_per_m: Decimal | None = None
    long_output_per_m: Decimal | None = None
    long_cached_input_per_m: Decimal | None = None
    other_units: Mapping[str, Decimal] = field(default_factory=dict)
    note: str = ""

    def __post_init__(self) -> None:
        if not self.provider or not self.model_prefix:
            raise ValueError("provider and model_prefix are required")
        for name in ("input_per_m", "output_per_m", "cached_input_per_m", "cache_write_per_m",
                     "cache_storage_per_m_hour", "long_input_per_m", "long_output_per_m",
                     "long_cached_input_per_m"):
            _check_rate(name, getattr(self, name))
        if self.input_per_m is None or self.output_per_m is None:
            raise ValueError("input and output rates are required")
        if self.effective_until is not None and self.effective_until <= self.effective_from:
            raise ValueError("effective_until must be after effective_from")
        if self.long_threshold is not None and self.long_threshold <= 0:
            raise ValueError("long_threshold must be positive")
        for unit, rate in self.other_units.items():
            _check_rate(f"other_units[{unit}]", rate)

    @property
    def rate_version(self) -> str:
        """Stable id of this exact row, so an old call reprices identically."""
        return (f"{self.provider}/{self.model_prefix}/{self.endpoint}/{self.service_tier}/"
                f"{self.effective_from.isoformat()}")

    def in_force(self, day: date) -> bool:
        return self.effective_from <= day and (self.effective_until is None
                                               or day < self.effective_until)


@dataclass(frozen=True)
class BillingQuantities:
    """Disjoint billed quantities (spec §18). ``reasoning_subset`` is part of ``output``."""

    ordinary_input: int | None = None
    cache_read: int | None = None
    cache_write: int | None = None
    output: int | None = None
    reasoning_subset: int | None = None
    tool_use_input: int | None = None
    prompt_total: int | None = None        # what the provider calls the prompt (context tier)
    cache_storage_token_hours: Decimal | None = None
    other_units: Mapping[str, Decimal] = field(default_factory=dict)

    def __post_init__(self) -> None:
        for name in ("ordinary_input", "cache_read", "cache_write", "output",
                     "reasoning_subset", "tool_use_input", "prompt_total"):
            value = getattr(self, name)
            if value is not None and (isinstance(value, bool) or not isinstance(value, int)
                                      or value < 0):
                raise ValueError(f"{name} must be an int >= 0 or None")
        if (self.reasoning_subset is not None and self.output is not None
                and self.reasoning_subset > self.output):
            raise ValueError("reasoning_subset is part of output and can't exceed it")


@dataclass(frozen=True)
class PricedCost:
    total: Decimal
    status: UsageStatus
    rate_version: str
    components: Mapping[str, Decimal] = field(default_factory=dict)
    reasons: tuple[str, ...] = ()


@dataclass(frozen=True)
class UsageEntry:
    """One billed (or possibly billed) model operation in the per-call journal."""

    call_id: str                     # one per HTTP attempt; the idempotency key
    provider: str
    model: str
    operation: BilledOperation
    outcome: CallOutcome
    charged: Charged
    status: UsageStatus
    at_ms: int
    local_day: str                   # YYYY-MM-DD, local time (Session 3's rollover)
    quantities: BillingQuantities
    cost: PricedCost
    attempt: int = 1
    model_version: str | None = None         # the snapshot the provider served, when it says
    provider_response_id: str | None = None
    session_id: str = ""
    request_id: str = ""
    run_id: str | None = None
    node_id: str | None = None
    service_tier: str = "standard"
    reasoning: str = ""                       # e.g. "level:high", "budget:12288", "default"
    raw_envelope: Mapping[str, int] = field(default_factory=dict)  # counts only
    local_estimates: Mapping[str, Decimal] = field(default_factory=dict)

    def __post_init__(self) -> None:
        if not self.call_id or len(self.call_id) > 128:
            raise ValueError("call_id must be 1-128 characters")
        if self.attempt < 1:
            raise ValueError("attempt starts at 1")
        if len(self.local_day) != 10:
            raise ValueError("local_day must be YYYY-MM-DD")


# Which kind of billed operation the code running in this context performs. Maintenance and
# validation callers bind it so their model calls are never mistaken for the owner's chat.
_OPERATION: contextvars.ContextVar[BilledOperation | None] = contextvars.ContextVar(
    "billed_operation", default=None)


@contextmanager
def billed_operation(kind: BilledOperation) -> Iterator[None]:
    token = _OPERATION.set(kind)
    try:
        yield
    finally:
        _OPERATION.reset(token)


def current_operation() -> BilledOperation | None:
    return _OPERATION.get()


@dataclass(frozen=True)
class PromptIdentity:
    """Who a running prompt is for and how it thinks: the chat, its memory scope, the selected
    model and reasoning setting. Bound by the orchestrator for the prompt's whole life, so tools
    and services in it key semantic reuse to the exact selected configuration (spec §3.2)."""

    session_id: str
    model: str
    reasoning: str = "default"
    scope: str = "general"
    memory_mode: str = "on"      # "off": a temporary chat; nothing of it is written to disk


_PROMPT_IDENTITY: contextvars.ContextVar[PromptIdentity | None] = contextvars.ContextVar(
    "prompt_identity", default=None)


def bind_prompt_identity(identity: PromptIdentity) -> contextvars.Token[PromptIdentity | None]:
    return _PROMPT_IDENTITY.set(identity)


def reset_prompt_identity(token: contextvars.Token[PromptIdentity | None]) -> None:
    _PROMPT_IDENTITY.reset(token)


def current_prompt_identity() -> PromptIdentity | None:
    return _PROMPT_IDENTITY.get()
