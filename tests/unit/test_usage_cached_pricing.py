"""Cached input tokens: counted from the provider and billed at each model's cached rate.

Session 6 (usage meter). Exact values from the price table (Google's paid tier, text input,
checked 2026-10-27); the daily cap must never undercount (Session 3's conditions)."""
from __future__ import annotations

from types import SimpleNamespace

import pytest

from agent_host.contracts.types.usage import (
    ModelCallUsage,
    add_usage_observer,
    remove_usage_observer,
)
from agent_host.core.mission.pricing import CACHED_PRICES_AS_OF, call_cost


def _cost(model: str, prompt: int, cached: int | None, out: int, thoughts: int = 0):
    return call_cost(ModelCallUsage.from_counters(model, prompt, out, thoughts, cached=cached))


def test_gemini_3_flash_bills_cached_input_at_its_cached_rate():
    # 400k fresh × $0.50 + 600k cached × $0.05 + 100k out × $3.00 (per million)
    cost = _cost("gemini-3-flash-preview", 1_000_000, 600_000, 100_000)
    assert cost.usd == pytest.approx(0.2 + 0.03 + 0.3, abs=1e-12)
    assert not cost.estimated


def test_gemini_2_5_flash_cached_rate_and_thinking_at_output_rate():
    # 50k × $0.30 + 150k × $0.03 + (10k + 5k) × $2.50
    cost = _cost("gemini-2.5-flash", 200_000, 150_000, 10_000, 5_000)
    assert cost.usd == pytest.approx(0.015 + 0.0045 + 0.0375, abs=1e-12)


def test_long_context_uses_the_long_cached_rate():
    # 3.1 Pro over 200k: 50k × $4.00 + 250k × $0.40 + 20k × $18.00
    cost = _cost("gemini-3.1-pro-preview", 300_000, 250_000, 20_000)
    assert cost.usd == pytest.approx(0.2 + 0.1 + 0.36, abs=1e-12)
    # 2.5 Pro over 200k: 10k × $2.50 + 240k × $0.25 + 1k × $15.00
    cost = _cost("gemini-2.5-pro", 250_000, 240_000, 1_000)
    assert cost.usd == pytest.approx(0.025 + 0.06 + 0.015, abs=1e-12)


def test_a_row_without_a_cached_rate_bills_cached_tokens_at_full_input():
    # gemini-3-pro has no published cached rate in the table: all 100k input at $2.00.
    cost = _cost("gemini-3-pro-preview", 100_000, 80_000, 1_000)
    assert cost.usd == pytest.approx(0.2 + 0.012, abs=1e-12)


def test_an_unknown_model_bills_every_input_token_at_the_highest_full_rate():
    with_cache = _cost("gemini-9-ultra", 100_000, 90_000, 0)
    without = _cost("gemini-9-ultra", 100_000, None, 0)
    assert with_cache.usd == without.usd == pytest.approx(0.4, abs=1e-12)  # 100k × $4.00
    assert with_cache.estimated and without.estimated


def test_no_cached_count_prices_exactly_as_before():
    assert _cost("gemini-3-flash-preview", 1_000_000, None, 100_000).usd == pytest.approx(0.8)
    assert _cost("gemini-3-flash-preview", 1_000_000, 0, 100_000).usd == pytest.approx(0.8)


@pytest.mark.parametrize("cached", [1_000_001, -5, True, "600"])
def test_a_bad_cached_count_is_treated_as_zero_and_marked_estimated(cached):
    call = ModelCallUsage.from_counters("gemini-3-flash-preview", 1_000_000, 100_000, 0,
                                        cached=cached)
    cost = call_cost(call)
    assert cost.usd == pytest.approx(0.8, abs=1e-12)  # nothing discounted
    assert cost.estimated


def test_cached_prices_are_dated():
    assert CACHED_PRICES_AS_OF == "2026-10-27"


def test_the_provider_reports_cached_tokens_to_observers():
    from agent_host.gemini_client import GeminiClient

    seen: list[ModelCallUsage] = []
    add_usage_observer(seen.append)
    try:
        client = GeminiClient.__new__(GeminiClient)
        metadata = SimpleNamespace(prompt_token_count=1200, candidates_token_count=300,
                                   thoughts_token_count=40, cached_content_token_count=1024)
        client._report_usage("gemini-3-flash-preview", SimpleNamespace(usage_metadata=metadata))
    finally:
        remove_usage_observer(seen.append)
    assert [(c.prompt_tokens, c.candidates_tokens, c.thoughts_tokens, c.cached_tokens)
            for c in seen] == [(1200, 300, 40, 1024)]


def test_a_prompts_usage_counts_its_cached_tokens():
    from agent_host.core.services.usage_meter import UsageMeter

    meter = UsageMeter(key="r1", mode="direct", deep_think=False, monotonic_ms=lambda: 0)
    meter.record(ModelCallUsage.from_counters("gemini-3-flash-preview", 1000, 50, 0, cached=600))
    meter.record(ModelCallUsage.from_counters("gemini-3-flash-preview", 1400, 80, 10, cached=900))
    wire = meter.freeze().to_wire()
    assert (wire["tokens_in"], wire["tokens_out"], wire["tokens_thinking"], wire["tokens_cached"]) \
        == (2400, 130, 10, 1500)
    plain = UsageMeter(key="r2", mode="direct", deep_think=False, monotonic_ms=lambda: 0)
    plain.record(ModelCallUsage.from_counters("gemini-3-flash-preview", 10, 5, 0))
    assert "tokens_cached" not in plain.freeze().to_wire(), "unknown stays absent"


def test_a_runs_cost_on_the_board_matches_the_meter_with_cached_tokens():
    """One price for one call: the run card's cost (Session 1) uses the cached rate too."""
    from agent_host.core.runs.pricing import estimate_cost_usd

    assert estimate_cost_usd("gemini-3-flash-preview", 1_000_000, 100_000, 0, 600_000) \
        == pytest.approx(0.53)
    assert estimate_cost_usd("gemini-3-flash-preview", 1_000_000, 100_000, 0) \
        == pytest.approx(0.8), "no cached count: priced as before"
