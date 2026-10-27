"""Run cost estimates use mission control's price table, so the board and the daily cap agree."""

from __future__ import annotations

import pytest

from agent_host.contracts.types.usage import ModelCallUsage, Usage
from agent_host.core.mission.pricing import call_cost
from agent_host.core.runs.pricing import estimate_cost_usd, run_tokens


@pytest.mark.parametrize("model", ["gemini-2.5-flash", "gemini-2.5-flash-lite", "gemini-2.5-pro",
                                   "gemini-3-pro-preview", "some-new-model"])
def test_cost_is_the_mission_price_of_the_same_counts(model):
    expected = call_cost(ModelCallUsage(model, prompt_tokens=120_000, candidates_tokens=8_000,
                                        thoughts_tokens=2_000)).usd
    assert estimate_cost_usd(model, 120_000, 8_000, 2_000) == pytest.approx(expected)


def test_unknown_models_are_never_cheaper_than_flash():
    assert estimate_cost_usd("some-new-model", 1_000_000, 1_000_000, 0) >= estimate_cost_usd(
        "gemini-2.5-flash", 1_000_000, 1_000_000, 0)


def test_unreported_counts_are_zero():
    usage = Usage(model_calls=2, calls_reported=1, models=("gemini-2.5-flash",),
                  tokens_in=1200, tokens_out=None, tokens_thinking=300, duration_ms=5,
                  mode="direct", deep_think=False)
    assert run_tokens(usage) == 1500
    assert estimate_cost_usd("gemini-2.5-flash", -5, 0, 0) == 0.0
    assert estimate_cost_usd("", 0, 0, 0) == 0.0
