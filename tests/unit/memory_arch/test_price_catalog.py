"""The unified PriceCatalog (spec §18, test matrix §23I). Exact Decimal values from Google's
pricing page as read on 2026-10-27; every rate change keeps its history."""

from __future__ import annotations

from datetime import date
from decimal import Decimal

import pytest

from agent_host.contracts.types.accounting import BillingQuantities, RateCard, UsageStatus
from agent_host.core.accounting.price_catalog import (
    DEFAULT_CATALOG, PriceCatalog, quantize_usd,
)

TODAY = date(2026, 10, 27)


def q(**kw: object) -> BillingQuantities:
    return BillingQuantities(**kw)  # type: ignore[arg-type]


def price(model: str, quantities: BillingQuantities, on: date = TODAY, tier: str = "standard"):
    return DEFAULT_CATALOG.price(quantities, provider="gemini", model=model, on=on, tier=tier)


def test_cache_hit_miss_and_reasoning_are_priced_disjointly():
    # gemini-3.6-flash before 2027: in $0.75, cached $0.075, out (thinking incl.) $3.75 per M.
    cost = price("gemini-3.6-flash", q(ordinary_input=400_000, cache_read=600_000,
                                       output=150_000, reasoning_subset=50_000,
                                       prompt_total=1_000_000))
    # 0.4×0.75 + 0.6×0.075 + 0.15×3.75; reasoning is inside output, never added again.
    assert cost.total == Decimal("0.3") + Decimal("0.045") + Decimal("0.5625")
    assert cost.status == UsageStatus.ACTUAL
    assert cost.components["cache_read"] == Decimal("0.045")
    assert "reasoning" not in cost.components


def test_cache_miss_bills_everything_at_the_input_rate():
    cost = price("gemini-3.6-flash", q(ordinary_input=1_000_000, cache_read=0, output=0,
                                       prompt_total=1_000_000))
    assert cost.total == Decimal("0.75") and cost.status == UsageStatus.ACTUAL


def test_explicit_cache_write_and_storage_hours():
    # 3.8 Flash: a 100k-token cache written once (input rate, no separate write price) and kept
    # 2 hours at $0.50 per M tokens per hour.
    cost = price("gemini-3.8-flash", q(ordinary_input=0, cache_write=100_000, output=0,
                                       cache_storage_token_hours=Decimal(200_000)))
    assert cost.components["cache_write"] == Decimal("0.075")
    assert cost.components["cache_storage"] == Decimal("0.1")
    assert cost.total == Decimal("0.175")


def test_storage_on_a_model_without_a_storage_price_is_an_estimate():
    # Gemini 4 Argon supports implicit caching only: no storage price exists.
    cost = price("gemini-4-argon", q(ordinary_input=10, output=0,
                                     cache_storage_token_hours=Decimal(1_000)))
    assert cost.status == UsageStatus.ESTIMATE
    assert "no_storage_rate" in cost.reasons


def test_context_threshold_switches_every_input_part_to_the_long_rates():
    # 3.1 Pro above 200k prompt tokens: in $4.00, cached $0.40, out $18.00.
    cost = price("gemini-3.1-pro-preview", q(ordinary_input=50_000, cache_read=250_000,
                                             output=20_000, prompt_total=300_000))
    assert cost.total == Decimal("0.2") + Decimal("0.1") + Decimal("0.36")
    # Exactly at the threshold the base rates apply.
    at = price("gemini-3.1-pro-preview", q(ordinary_input=200_000, output=0,
                                           prompt_total=200_000))
    assert at.total == Decimal("0.4")


def test_rate_changes_over_time_keep_history():
    nov = price("gemini-4-argon", q(ordinary_input=1_000_000, output=1_000_000),
                on=date(2026, 11, 30))
    dec = price("gemini-4-argon", q(ordinary_input=1_000_000, output=1_000_000),
                on=date(2026, 12, 1))
    assert nov.total == Decimal("12.00") and dec.total == Decimal("24.00")
    assert nov.rate_version != dec.rate_version
    assert nov.rate_version.endswith("2026-10-27") and dec.rate_version.endswith("2026-12-01")
    flash_2027 = price("gemini-3.8-flash", q(ordinary_input=1_000_000, output=0),
                       on=date(2027, 1, 1))
    assert flash_2027.total == Decimal("1.50")


def test_unknown_model_bills_at_the_highest_rates_in_force_and_is_an_estimate():
    cost = price("gemini-9-ultra", q(ordinary_input=100_000, cache_read=900_000, output=0,
                                     prompt_total=1_000_000))
    # Every input token at the highest full input rate in force ($4.00), cached included.
    assert cost.total == Decimal("4.00")
    assert cost.status == UsageStatus.ESTIMATE and "unknown_model" in cost.reasons
    later = price("gemini-9-ultra", q(ordinary_input=0, output=1_000_000),
                  on=date(2026, 12, 1))
    assert later.total == Decimal("20.00")   # Argon's December output rate is now the highest


def test_missing_counts_are_unknown_or_estimate_never_free():
    nothing = price("gemini-2.5-flash", q())
    assert nothing.status == UsageStatus.UNKNOWN and nothing.total == Decimal(0)
    partial = price("gemini-2.5-flash", q(ordinary_input=None, output=10))
    assert partial.status == UsageStatus.ESTIMATE and "missing_input" in partial.reasons
    assert partial.total == Decimal("0.000025")


def test_a_cached_count_without_a_cached_rate_bills_at_the_input_rate():
    cost = price("gemini-3-pro-preview", q(ordinary_input=20_000, cache_read=80_000,
                                           output=1_000, prompt_total=100_000))
    assert cost.total == Decimal("0.2") + Decimal("0.012")
    assert cost.status == UsageStatus.ESTIMATE and "no_cached_rate" in cost.reasons


def test_tool_use_prompt_tokens_bill_as_input():
    cost = price("gemini-2.5-flash", q(ordinary_input=1_000, tool_use_input=1_000, output=0))
    assert cost.total == Decimal("0.0006")


def test_flash_lite_prefix_never_matches_flash():
    lite = price("gemini-3.5-flash-lite", q(ordinary_input=1_000_000, output=0))
    flash = price("gemini-3.5-flash", q(ordinary_input=1_000_000, output=0))
    assert lite.total == Decimal("0.30") and flash.total == Decimal("1.50")


def test_flex_tier_is_priced_separately_and_never_stacks():
    standard = price("gemini-2.5-flash", q(ordinary_input=1_000_000, output=1_000_000))
    flex = price("gemini-2.5-flash", q(ordinary_input=1_000_000, output=1_000_000), tier="flex")
    assert standard.total == Decimal("2.80") and flex.total == Decimal("1.40")
    assert "/flex/" in flex.rate_version


def test_decimal_rounding_is_exact_and_half_even_at_the_edge():
    one_token = price("gemini-2.5-flash-lite", q(ordinary_input=1, output=1))
    assert one_token.total == Decimal("0.0000005")      # 0.1e-6 + 0.4e-6, no float drift
    assert quantize_usd(Decimal("0.0000005")) == Decimal("0.000000")   # half-even
    assert quantize_usd(Decimal("0.0000015")) == Decimal("0.000002")
    many = sum((price("gemini-2.5-flash-lite", q(ordinary_input=1, output=0)).total
                for _ in range(10)), Decimal(0))
    assert many == Decimal("0.000001")


def test_embedding_models_have_their_own_rows():
    two = price("gemini-embedding-2", q(ordinary_input=1_000_000, output=0))
    assert two.total == Decimal("0.20") and two.status == UsageStatus.ACTUAL
    legacy = price("gemini-embedding-001", q(ordinary_input=1_000_000, output=0))
    # Not on the 2026-10-27 page: priced at the highest listed embedding rate, marked estimate.
    assert legacy.total == Decimal("0.20") and legacy.status == UsageStatus.ESTIMATE


def test_every_row_is_sourced_and_dated():
    for card in DEFAULT_CATALOG.cards:
        assert card.source_url.startswith("https://")
        assert card.verified_on >= date(2026, 10, 26)
        assert card.currency == "USD"


def test_overlapping_rows_are_refused():
    base = RateCard(provider="gemini", model_prefix="m", effective_from=date(2026, 1, 1),
                    input_per_m=Decimal(1), output_per_m=Decimal(1),
                    source_url="https://x", verified_on=TODAY)
    clash = RateCard(provider="gemini", model_prefix="m", effective_from=date(2026, 6, 1),
                     input_per_m=Decimal(2), output_per_m=Decimal(2),
                     source_url="https://x", verified_on=TODAY)
    with pytest.raises(ValueError, match="overlap"):
        PriceCatalog([base, clash])


def test_history_lists_every_version_of_a_model():
    versions = DEFAULT_CATALOG.history("gemini", "gemini-4-argon")
    assert [card.effective_from for card in versions] == [date(2026, 10, 27), date(2026, 12, 1)]
