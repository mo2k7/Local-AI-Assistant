"""Explicit model-provider capabilities (Session 7, spec §7). Stdlib only.

A capability the adapter has not verified is ``UNKNOWN`` or ``UNSUPPORTED``, never assumed.
Optimizations consult these records and fail explicitly when a capability is missing.
"""

from __future__ import annotations

from dataclasses import dataclass
from datetime import date
from enum import StrEnum


class Support(StrEnum):
    SUPPORTED = "supported"
    UNSUPPORTED = "unsupported"
    NOT_USED = "not_used"     # the provider offers it; this app deliberately doesn't use it
    UNKNOWN = "unknown"


class ContinuationFormat(StrEnum):
    GEMINI_CONTENTS = "gemini.contents.v1"   # complete types.Content list, signatures intact
    NONE = "none"


@dataclass(frozen=True)
class DocRef:
    url: str
    page_updated: date | None
    verified_on: date


@dataclass(frozen=True)
class ProviderCapabilities:
    provider: str
    model_prefix: str
    endpoint: str
    sdk: str
    supported: bool                              # an implemented, tested adapter exists
    context_input_limit: int | None              # from the live catalog when known
    output_limit: int | None
    token_counting: Support
    reasoning_config: str                        # "thinking_level" | "thinking_budget" | "none"
    continuation_format: ContinuationFormat
    signatures_validated_on: str                 # "current_turn" | "none"
    native_compaction: Support
    compaction_restrictions: str
    implicit_caching: Support
    implicit_cache_min_tokens: int | None
    explicit_caching: Support
    explicit_cache_min_tokens: int | None
    cache_charging: str
    retention_controls: str
    response_recovery: Support                   # fetch a lost response by id
    idempotency: Support
    streaming_usage: str
    cancellation: str
    service_tiers: tuple[str, ...]
    docs: tuple[DocRef, ...] = ()
    notes: str = ""

    @property
    def key(self) -> str:
        return f"{self.provider}/{self.model_prefix}/{self.endpoint}"
