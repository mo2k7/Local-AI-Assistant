"""Provider capability registry: Gemini through google-genai 1.62.0 GenerateContent (Session 7).

Every value comes from Google's docs as read on 2026-10-27 (page dates below) or from the
installed SDK. Anything not verified is ``UNKNOWN``. OpenAI and Anthropic have no adapter in
this app, so they are recorded as unsupported (spec §7: no compatibility claimed from mocks).
Context and output limits come from the live model catalog (``GeminiClient.list_models``) and
are filled in by ``with_catalog``.
"""

from __future__ import annotations

from collections.abc import Iterable, Mapping
from dataclasses import replace
from datetime import date
from typing import Any, Final

from agent_host.contracts.types.provider import (
    ContinuationFormat, DocRef, ProviderCapabilities, Support,
)

VERIFIED: Final = date(2026, 10, 27)
DOCS: Final = (
    DocRef("https://ai.google.dev/gemini-api/docs/generate-content/thought-signatures",
           date(2026, 10, 13), VERIFIED),
    DocRef("https://ai.google.dev/gemini-api/docs/caching", date(2026, 10, 23), VERIFIED),
    DocRef("https://ai.google.dev/gemini-api/docs/pricing", date(2026, 10, 27), VERIFIED),
    DocRef("https://ai.google.dev/gemini-api/docs/optimization", date(2026, 10, 13), VERIFIED),
    DocRef("https://ai.google.dev/gemini-api/docs/interactions-overview", date(2026, 10, 15),
           VERIFIED),
)
_SDK: Final = "google-genai 1.62.0 (models.generate_content / generate_content_stream)"
_STREAMING_USAGE: Final = ("usage_metadata on stream chunks (running counts); the final chunk's "
                           "counts are authoritative; a broken stream may have been billed")
_CANCELLATION: Final = ("client closes the stream; the server may still finish and bill the "
                        "request, so a cancelled call is recorded as possibly charged")
_CACHE_CHARGING: Final = ("implicit: cached input billed at the model's cached rate, automatic, "
                          "no storage charge; explicit caches (not used here) bill storage per "
                          "M tokens per hour")
_RETENTION: Final = ("GenerateContent keeps no conversation state; the paid tier does not train "
                     "on prompts; Interactions API storage (55 days) is not used")
_COMPACTION_NOTE: Final = ("no native compaction endpoint; structural compaction must keep each "
                           "function_call part (and its signature) and pair every call with a "
                           "response after all calls of the turn")


def _gemini(prefix: str, *, reasoning: str, min_cache: int | None,
            explicit: Support = Support.NOT_USED, notes: str = "") -> ProviderCapabilities:
    return ProviderCapabilities(
        provider="gemini", model_prefix=prefix, endpoint="generateContent", sdk=_SDK,
        supported=True, context_input_limit=None, output_limit=None,
        token_counting=Support.SUPPORTED, reasoning_config=reasoning,
        continuation_format=ContinuationFormat.GEMINI_CONTENTS,
        signatures_validated_on="current_turn",
        native_compaction=Support.UNSUPPORTED, compaction_restrictions=_COMPACTION_NOTE,
        implicit_caching=Support.SUPPORTED if min_cache is not None else Support.UNKNOWN,
        implicit_cache_min_tokens=min_cache, explicit_caching=explicit,
        explicit_cache_min_tokens=None, cache_charging=_CACHE_CHARGING,
        retention_controls=_RETENTION, response_recovery=Support.UNSUPPORTED,
        idempotency=Support.UNSUPPORTED, streaming_usage=_STREAMING_USAGE,
        cancellation=_CANCELLATION,
        # The installed SDK's GenerateContentConfig has no service_tier field: Flex/Priority
        # are not reachable from this adapter.
        service_tiers=("standard",), docs=DOCS, notes=notes)


GEMINI_CAPABILITIES: Final[tuple[ProviderCapabilities, ...]] = (
    _gemini("gemini-4-argon", reasoning="thinking_level", min_cache=4096,
            explicit=Support.UNSUPPORTED,
            notes="a whole previous request is cached only when the new request adds >= 2,050 "
                  "tokens (Google, 2026-10-23)"),
    _gemini("gemini-3.8-flash", reasoning="thinking_level", min_cache=4096),
    _gemini("gemini-3.6-flash", reasoning="thinking_level", min_cache=4096),
    _gemini("gemini-3.5-flash-lite", reasoning="thinking_level", min_cache=None),
    _gemini("gemini-3.5-flash", reasoning="thinking_level", min_cache=None,
            notes="deprecated; requests are routed to gemini-3.6-flash"),
    _gemini("gemini-3.1-pro", reasoning="thinking_level", min_cache=4096),
    _gemini("gemini-3.1-flash-lite", reasoning="thinking_level", min_cache=None),
    _gemini("gemini-3-flash", reasoning="thinking_level", min_cache=None),
    _gemini("gemini-3-pro", reasoning="thinking_level", min_cache=None,
            notes="gemini-3-pro-preview shut down 2026-03-09"),
    _gemini("gemini-2.5-pro", reasoning="thinking_budget", min_cache=2048),
    _gemini("gemini-2.5-flash-lite", reasoning="thinking_budget", min_cache=None),
    _gemini("gemini-2.5-flash", reasoning="thinking_budget", min_cache=2048),
)

_GENERIC_GEMINI: Final = replace(
    _gemini("gemini", reasoning="thinking_level", min_cache=None),
    notes="not in the verified list: caching thresholds unknown")


def _unsupported(provider: str) -> ProviderCapabilities:
    return ProviderCapabilities(
        provider=provider, model_prefix="*", endpoint="none", sdk="none", supported=False,
        context_input_limit=None, output_limit=None, token_counting=Support.UNSUPPORTED,
        reasoning_config="none", continuation_format=ContinuationFormat.NONE,
        signatures_validated_on="none", native_compaction=Support.UNSUPPORTED,
        compaction_restrictions="no adapter", implicit_caching=Support.UNSUPPORTED,
        implicit_cache_min_tokens=None, explicit_caching=Support.UNSUPPORTED,
        explicit_cache_min_tokens=None, cache_charging="no adapter",
        retention_controls="no adapter", response_recovery=Support.UNSUPPORTED,
        idempotency=Support.UNSUPPORTED, streaming_usage="no adapter", cancellation="no adapter",
        service_tiers=(), notes="no adapter exists in this app; its native continuation and "
                                "compaction rules are not implemented")


UNSUPPORTED_PROVIDERS: Final = (_unsupported("openai"), _unsupported("anthropic"))
_BY_PREFIX: Final = tuple(sorted(GEMINI_CAPABILITIES, key=lambda c: len(c.model_prefix),
                                 reverse=True))


def capabilities_for(provider: str, model: str) -> ProviderCapabilities:
    if provider != "gemini":
        return next((c for c in UNSUPPORTED_PROVIDERS if c.provider == provider),
                    _unsupported(provider))
    name = (model or "").strip().lower().removeprefix("models/")
    return next((c for c in _BY_PREFIX if name.startswith(c.model_prefix)), _GENERIC_GEMINI)


def with_catalog(caps: ProviderCapabilities, catalog: Iterable[Mapping[str, Any]],
                 model: str) -> ProviderCapabilities:
    """The capability record with the live catalog's token limits for ``model``."""
    name = (model or "").strip().lower().removeprefix("models/")
    entry = next((m for m in catalog if str(m.get("name", "")).lower() == name), None)
    if entry is None:
        return caps
    limit_in = int(entry.get("input_token_limit") or 0) or None
    limit_out = int(entry.get("output_token_limit") or 0) or None
    return replace(caps, context_input_limit=limit_in, output_limit=limit_out)
