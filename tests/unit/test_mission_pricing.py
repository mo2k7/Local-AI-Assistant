"""Session 3: the model price table behind cost estimates and the daily cap."""

import pytest

from agent_host.contracts.types.usage import ModelCallUsage
from agent_host.core.mission.pricing import PRICES_AS_OF, CallCost, call_cost


def test_flash_lite_not_billed_as_flash():
    c = call_cost(ModelCallUsage("gemini-2.5-flash-lite", 1_000_000, 1_000_000, 0))
    assert c.estimated is False and c.usd == pytest.approx(0.50)


def test_flash_rates():
    c = call_cost(ModelCallUsage("gemini-2.5-flash", 1_000_000, 1_000_000, 0))
    assert c == CallCost(pytest.approx(2.80), False)


def test_pro_long_context_and_thinking_at_output_rate():
    c = call_cost(ModelCallUsage("models/gemini-2.5-pro", 300_000, 10_000, 5_000))
    assert c.estimated is False
    assert c.usd == pytest.approx(300_000 * 2.50e-6 + 15_000 * 15.00e-6)


def test_pro_short_context_uses_base_rate():
    c = call_cost(ModelCallUsage("gemini-2.5-pro", 200_000, 0, 0))
    assert c.usd == pytest.approx(200_000 * 1.25e-6)


def test_versioned_and_preview_ids_match_their_family():
    c = call_cost(ModelCallUsage("gemini-3.1-pro-preview-0925", 100_000, 0, 0))
    assert c.usd == pytest.approx(0.20) and not c.estimated
    assert call_cost(ModelCallUsage("Gemini-3-Flash", 1_000_000, 0, 0)).usd == pytest.approx(0.50)


def test_unknown_model_counts_conservatively():
    c = call_cost(ModelCallUsage("gemini-9-ultra", 1_000_000, 0, 0))
    assert c.estimated and c.usd == pytest.approx(4.00)   # the highest input rate known


def test_unreported_counts_are_estimated_not_free():
    c = call_cost(ModelCallUsage("gemini-2.5-flash", None, 10, None))
    assert c.estimated and c.usd == pytest.approx(10 * 2.50e-6)


def test_prices_are_dated():
    assert PRICES_AS_OF == "2026-10-26"
