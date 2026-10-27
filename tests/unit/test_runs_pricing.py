"""Run cost estimates from the model price table."""

from __future__ import annotations

import pytest

from agent_host.contracts.types.usage import Usage
from agent_host.core.runs.pricing import PRICE_TABLE, estimate_cost_usd, run_tokens


def test_cost_uses_longest_prefix_row():
    # gemini-2.5-flash-lite must not be priced as gemini-2.5-flash.
    assert estimate_cost_usd("gemini-2.5-flash-lite-preview", 1_000_000, 0, 0) == pytest.approx(0.10)
    assert estimate_cost_usd("gemini-2.5-flash", 1_000_000, 0, 0) == pytest.approx(0.30)
    assert estimate_cost_usd("models/gemini-2.5-pro", 0, 1_000_000, 0) == pytest.approx(10.00)
    assert estimate_cost_usd("gemini-3-pro-preview", 1_000_000, 1_000_000, 0) == pytest.approx(14.0)


def test_thinking_tokens_bill_as_output():
    assert estimate_cost_usd("gemini-2.5-pro", 0, 0, 1_000_000) == pytest.approx(10.00)


def test_unknown_model_uses_default_row():
    assert estimate_cost_usd("some-new-model", 1_000_000, 1_000_000, 0) == pytest.approx(
        sum(PRICE_TABLE["default"]))


def test_unreported_counts_are_zero():
    usage = Usage(model_calls=2, calls_reported=1, models=("gemini-2.5-flash",),
                  tokens_in=1200, tokens_out=None, tokens_thinking=300, duration_ms=5,
                  mode="direct", deep_think=False)
    assert run_tokens(usage) == 1500
    assert estimate_cost_usd("gemini-2.5-flash", -5, 0, 0) == 0.0
