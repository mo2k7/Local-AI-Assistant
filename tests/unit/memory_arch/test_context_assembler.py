"""L1 Active Context assembly: a manifest per decision, mandatory items verbatim, no silent
truncation, selection by priority but output in source order (spec §5 L1, §8, §23A)."""

from __future__ import annotations

import pytest

from agent_host.contracts.types.memory_arch import ContextSection, InclusionReason
from agent_host.core.context.assembler import (
    POLICY_VERSION, ContextCandidate, ContextPolicy, ContextTooLarge, TokenEstimator, assemble,
)

S, R = ContextSection, InclusionReason


def cand(item_id: str, text: str, section: ContextSection = S.D_EVIDENCE,
         reason: InclusionReason = R.OPTIONAL, priority: int = 0,
         label: str = "item") -> ContextCandidate:
    return ContextCandidate(item_id=item_id, section=section, reason=reason, label=label,
                            text=text, source_id=f"src:{item_id}", source_version="v1",
                            priority=priority)


def render(items: list[ContextCandidate]) -> str:
    return "\n".join(f"<{item.item_id}>{item.text}" for item in items)


def test_mandatory_items_are_kept_verbatim_and_recorded_with_reasons():
    request = "Keep ALL of this:\n  - start\n  - middle with   spaces\n  - end (do NOT drop)"
    text, manifest = assemble(
        [cand("policy", "P", S.A_POLICY, R.MANDATORY_INSTRUCTION),
         cand("req", request, S.E_REQUEST, R.MANDATORY_INSTRUCTION)],
        ContextPolicy(input_limit_tokens=10_000), TokenEstimator(), render=render)
    assert request in text                      # byte-exact, whitespace kept
    assert manifest.mandatory_ids == ("policy", "req")
    assert {item.item_id: item.reason for item in manifest.items} == {
        "policy": R.MANDATORY_INSTRUCTION, "req": R.MANDATORY_INSTRUCTION}
    assert all(item.verbatim for item in manifest.items)
    assert manifest.policy_version == POLICY_VERSION and manifest.coverage == "complete"


def test_output_keeps_source_order_even_when_priorities_differ():
    text, _ = assemble([cand("old", "a", priority=1), cand("mid", "b", priority=9),
                        cand("new", "c", priority=5)],
                       ContextPolicy(input_limit_tokens=10_000), TokenEstimator(), render=render)
    assert text == "<old>a\n<mid>b\n<new>c"


def test_optional_items_beyond_the_budget_are_omitted_by_priority_and_explained():
    est = TokenEstimator(chars_per_token=1.0)
    text, manifest = assemble(
        [cand("req", "x" * 50, S.E_REQUEST, R.MANDATORY_INSTRUCTION),
         cand("low", "l" * 40, priority=1), cand("high", "h" * 40, priority=5)],
        ContextPolicy(input_limit_tokens=100, safety_ratio=0.0), est, render=render)
    assert "<high>" in text and "<low>" not in text
    [omitted] = manifest.omitted
    assert omitted.item_id == "low" and omitted.why == "over_budget"
    assert manifest.coverage == "complete"     # only optional context was left out


def test_mandatory_context_that_cannot_fit_is_surfaced_never_truncated():
    est = TokenEstimator(chars_per_token=1.0)
    with pytest.raises(ContextTooLarge) as caught:
        assemble([cand("req", "x" * 500, S.E_REQUEST, R.MANDATORY_INSTRUCTION)],
                 ContextPolicy(input_limit_tokens=100, safety_ratio=0.0), est, render=render)
    assert caught.value.needed_tokens == 500 and caught.value.available_tokens == 100
    assert caught.value.mandatory_ids == ("req",)


def test_reserved_tool_room_and_safety_margin_reduce_capacity():
    est = TokenEstimator(chars_per_token=1.0)
    policy = ContextPolicy(input_limit_tokens=1000, reserve_tool_tokens=300, safety_ratio=0.1)
    assert policy.available_tokens() == 600       # 1000 − 300 − 10 % of 1000
    with pytest.raises(ContextTooLarge):
        assemble([cand("req", "x" * 601, S.E_REQUEST, R.MANDATORY_INSTRUCTION)], policy, est,
                 render=render)


def test_direct_evidence_that_does_not_fit_makes_coverage_partial():
    est = TokenEstimator(chars_per_token=1.0)
    _, manifest = assemble(
        [cand("req", "x" * 60, S.E_REQUEST, R.MANDATORY_INSTRUCTION),
         cand("doc", "d" * 60, reason=R.DIRECT_EVIDENCE)],
        ContextPolicy(input_limit_tokens=100, safety_ratio=0.0), est, render=render)
    assert manifest.coverage == "partial"
    assert manifest.evidence_gaps == ("doc: over_budget",)


def test_declared_gaps_and_duplicates_are_recorded():
    _, manifest = assemble(
        [cand("req", "q", S.E_REQUEST, R.MANDATORY_INSTRUCTION),
         ContextCandidate(item_id="sum", section=S.B_TASK, reason=R.OPTIONAL, label="summary",
                          text="dup", omit_reason="duplicate_of_recent_turns")],
        ContextPolicy(input_limit_tokens=1000), TokenEstimator(), render=render,
        gaps=("semantic recall unavailable: lexical only",))
    assert manifest.omitted[0].why == "duplicate_of_recent_turns"
    assert manifest.coverage == "partial"
    assert manifest.evidence_gaps == ("semantic recall unavailable: lexical only",)


def test_cache_prefix_identity_covers_only_the_stable_sections():
    def run(evidence: str) -> str:
        _, manifest = assemble(
            [cand("policy", "P", S.A_POLICY, R.MANDATORY_INSTRUCTION),
             cand("task", "T", S.B_TASK, R.OPTIONAL),
             cand("ev", evidence), cand("req", "Q", S.E_REQUEST, R.MANDATORY_INSTRUCTION)],
            ContextPolicy(input_limit_tokens=1000), TokenEstimator(), render=render)
        return manifest.cache_prefix_id
    assert run("first") == run("second")          # new evidence never moves the prefix id


def test_estimates_carry_uncertainty_and_calibrate_from_reported_counts():
    est = TokenEstimator()
    assert est.estimate("x" * 400) == 100
    assert est.uncertainty(100) == 25
    for _ in range(20):
        est.observe(estimated=100, actual=150)
    assert est.estimate("x" * 400) == pytest.approx(150, abs=3)
    assert est.uncertainty(150) < 25 * 1.5      # calibrated: tighter relative band
    est.observe(estimated=100, actual=10_000)   # an outlier is clamped, never trusted blindly
    assert est.estimate("x" * 400) < 400


def test_without_a_known_limit_nothing_is_omitted_and_the_manifest_says_so():
    _, manifest = assemble([cand("a", "x" * 10_000), cand("req", "q", S.E_REQUEST,
                                                          R.MANDATORY_INSTRUCTION)],
                           ContextPolicy(input_limit_tokens=None), TokenEstimator(), render=render)
    assert manifest.omitted == () and "limit_unknown" in manifest.native_dependencies
