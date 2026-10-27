"""Usage normalization into disjoint billed quantities (spec §18, §23I)."""

from __future__ import annotations


import pytest

from agent_host.contracts.types.accounting import BilledOperation, billed_operation, current_operation
from agent_host.contracts.types.usage import ModelCallUsage
from agent_host.core.accounting.normalize import gemini_quantities, quantities_from_call

def test_gemini_envelope_becomes_disjoint_quantities():
    quantities, reasons, raw = gemini_quantities({
        "prompt_token_count": 1000, "cached_content_token_count": 600,
        "candidates_token_count": 100, "thoughts_token_count": 50,
        "tool_use_prompt_token_count": 20, "total_token_count": 1170})
    assert (quantities.ordinary_input, quantities.cache_read, quantities.output,
            quantities.reasoning_subset, quantities.tool_use_input,
            quantities.prompt_total) == (400, 600, 150, 50, 20, 1000)
    assert reasons == ()
    assert raw == {"prompt_token_count": 1000, "cached_content_token_count": 600,
                   "candidates_token_count": 100, "thoughts_token_count": 50,
                   "tool_use_prompt_token_count": 20, "total_token_count": 1170}


def test_fields_are_not_assumed_exclusive_a_total_mismatch_is_flagged():
    _, reasons, _ = gemini_quantities({"prompt_token_count": 10, "candidates_token_count": 5,
                                       "total_token_count": 99})
    assert reasons == ("total_mismatch",)


def test_impossible_cached_counts_are_dropped_and_flagged():
    quantities, reasons, _ = gemini_quantities({"prompt_token_count": 100,
                                                "cached_content_token_count": 500,
                                                "candidates_token_count": 1})
    assert quantities.cache_read == 0 and quantities.ordinary_input == 100
    assert "suspect_cached_count" in reasons


@pytest.mark.parametrize("value", [-1, True, "5", 2.5])
def test_non_integer_counts_are_unknown(value):
    quantities, _, raw = gemini_quantities({"prompt_token_count": value,
                                            "candidates_token_count": 3})
    assert quantities.ordinary_input is None and "prompt_token_count" not in raw


def test_missing_candidates_leave_output_unknown_and_no_thoughts_means_none():
    quantities, _, _ = gemini_quantities({"prompt_token_count": 10, "thoughts_token_count": 4})
    assert quantities.output is None and quantities.reasoning_subset == 4
    plain, _, _ = gemini_quantities({"prompt_token_count": 10, "candidates_token_count": 4})
    assert plain.output == 4 and plain.reasoning_subset is None


def test_model_call_usage_maps_to_the_same_quantities():
    call = ModelCallUsage("gemini-2.5-flash", prompt_tokens=200, candidates_tokens=10,
                          thoughts_tokens=5)
    quantities, reasons = quantities_from_call(call)
    assert (quantities.ordinary_input, quantities.output, quantities.reasoning_subset) == \
        (200, 15, 5)
    assert reasons == ()


def test_billed_operation_context_is_scoped():
    assert current_operation() is None
    with billed_operation(BilledOperation.COMPACTION):
        assert current_operation() == BilledOperation.COMPACTION
        with billed_operation(BilledOperation.VALIDATION):
            assert current_operation() == BilledOperation.VALIDATION
        assert current_operation() == BilledOperation.COMPACTION
    assert current_operation() is None
