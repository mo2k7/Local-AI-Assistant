"""Gemini API rate rows, Standard paid tier unless a row says otherwise (Session 7).

Source: https://ai.google.dev/gemini-api/docs/pricing (page "Last updated 2026-10-27 UTC"),
read 2026-10-27. Rows Session 3 entered on 2026-10-26 and Session 6's cached rates (2026-10-27)
are kept with their own dates. A model Google no longer lists keeps its last listed (higher)
rates so the daily cap never undercounts; its note says so.

Thinking tokens bill at the output rate. Flex prices equal Batch prices (50 % of Standard input
and output, per the page); cached input on Flex is billed at the Flex input rate here because the
page lists a Flex cached rate only for 3.1 Pro.
"""

from __future__ import annotations

from datetime import date
from decimal import Decimal as D
from typing import Final

from agent_host.contracts.types.accounting import RateCard

PRICING_URL: Final = "https://ai.google.dev/gemini-api/docs/pricing"
EMBEDDINGS_URL: Final = "https://ai.google.dev/gemini-api/docs/embeddings"
CHECKED: Final = date(2026, 10, 27)
SESSION3_CHECKED: Final = date(2026, 10, 26)
_LONG: Final = 200_000


def _row(prefix: str, inp: str, out: str, *, cached: str | None = None,
         storage: str | None = None, long_in: str | None = None, long_out: str | None = None,
         long_cached: str | None = None, start: date = CHECKED, until: date | None = None,
         verified: date = CHECKED, tier: str = "standard", note: str = "",
         url: str = PRICING_URL) -> RateCard:
    return RateCard(
        provider="gemini", model_prefix=prefix, effective_from=start, effective_until=until,
        input_per_m=D(inp), output_per_m=D(out), source_url=url, verified_on=verified,
        service_tier=tier,
        cached_input_per_m=D(cached) if cached is not None else None,
        cache_storage_per_m_hour=D(storage) if storage is not None else None,
        long_threshold=_LONG if long_in is not None else None,
        long_input_per_m=D(long_in) if long_in is not None else None,
        long_output_per_m=D(long_out) if long_out is not None else None,
        long_cached_input_per_m=D(long_cached) if long_cached is not None else None,
        note=note)


_DEC_1_2026: Final = date(2026, 12, 1)
_JAN_1_2027: Final = date(2027, 1, 1)

STANDARD_ROWS: Final[tuple[RateCard, ...]] = (
    # Gemini 4 Argon: implicit caching only (no storage price); prices double on 2026-12-01.
    _row("gemini-4-argon", "2.00", "10.00", cached="0.10", until=_DEC_1_2026,
         note="implicit caching only"),
    _row("gemini-4-argon", "4.00", "20.00", cached="0.20", start=_DEC_1_2026,
         note="implicit caching only"),
    # Gemini 3.8 / 3.6 Flash: prices double on 2027-01-01.
    _row("gemini-3.8-flash", "0.75", "3.75", cached="0.075", storage="0.50", until=_JAN_1_2027),
    _row("gemini-3.8-flash", "1.50", "7.50", cached="0.15", storage="1.00", start=_JAN_1_2027),
    _row("gemini-3.6-flash", "0.75", "3.75", cached="0.075", storage="0.50", until=_JAN_1_2027),
    _row("gemini-3.6-flash", "1.50", "7.50", cached="0.15", storage="1.00", start=_JAN_1_2027),
    _row("gemini-3.5-flash-lite", "0.30", "2.50", cached="0.03", storage="1.00"),
    _row("gemini-3.5-flash", "1.50", "9.00", start=SESSION3_CHECKED, verified=SESSION3_CHECKED,
         note="not listed on the 2026-10-27 page (requests are routed to gemini-3.6-flash); "
              "kept at its last listed, higher rates so the cap never undercounts"),
    _row("gemini-3.1-pro", "2.00", "12.00", cached="0.20", storage="4.50", long_in="4.00",
         long_out="18.00", long_cached="0.40", start=SESSION3_CHECKED),
    _row("gemini-3-pro", "2.00", "12.00", long_in="4.00", long_out="18.00",
         start=SESSION3_CHECKED, verified=SESSION3_CHECKED,
         note="gemini-3-pro-preview shut down 2026-03-09; no cached rate was ever listed"),
    _row("gemini-3.1-flash-lite", "0.25", "1.50", cached="0.025", storage="1.00",
         start=SESSION3_CHECKED),
    _row("gemini-3-flash", "0.50", "3.00", cached="0.05", storage="1.00", start=SESSION3_CHECKED),
    _row("gemini-2.5-pro", "1.25", "10.00", cached="0.125", storage="4.50", long_in="2.50",
         long_out="15.00", long_cached="0.25", start=SESSION3_CHECKED),
    _row("gemini-2.5-flash-lite", "0.10", "0.40", cached="0.01", storage="1.00",
         start=SESSION3_CHECKED),
    _row("gemini-2.5-flash", "0.30", "2.50", cached="0.03", storage="1.00",
         start=SESSION3_CHECKED),
    # Embeddings (input only). gemini-embedding-001 is no longer listed: it falls back to the
    # highest listed embedding rate as an estimate.
    _row("gemini-embedding-2", "0.20", "0", note="text input"),
)


def _flex(card: RateCard) -> RateCard:
    half = D("0.5")
    return RateCard(
        provider=card.provider, model_prefix=card.model_prefix,
        effective_from=card.effective_from, effective_until=card.effective_until,
        input_per_m=card.input_per_m * half, output_per_m=card.output_per_m * half,
        source_url=card.source_url, verified_on=card.verified_on, service_tier="flex",
        long_threshold=card.long_threshold,
        long_input_per_m=card.long_input_per_m * half if card.long_input_per_m else None,
        long_output_per_m=card.long_output_per_m * half if card.long_output_per_m else None,
        note="Flex = Batch = 50 % of Standard input/output; cached input at the Flex input rate")


FLEX_ROWS: Final[tuple[RateCard, ...]] = tuple(
    _flex(card) for card in STANDARD_ROWS if "embedding" not in card.model_prefix)

ALL_ROWS: Final[tuple[RateCard, ...]] = STANDARD_ROWS + FLEX_ROWS
