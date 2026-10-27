"""M11's cases, runner and report, offline: graders are deterministic, the runner pairs arms and
stops cleanly at the cap, and the report follows spec §24's cost-reporting rules."""

from __future__ import annotations

import asyncio
import json
from decimal import Decimal
from pathlib import Path

from agent_host.core.evaluation.budget import BudgetExhausted, HardBudget
from agent_host.core.evaluation.cases import CASE_BY_ID, CASES, FAMILIES, sales_totals
from agent_host.core.evaluation.report import render_markdown, summarize
from agent_host.core.evaluation.runner import CaseOutcome, build_plan, run_plan


def test_every_family_has_a_case_and_ids_are_unique():
    assert {case.family for case in CASES} == set(FAMILIES)
    assert len(CASE_BY_ID) == len(CASES)


def test_graders_accept_right_answers_in_any_spelling_and_reject_wrong_ones():
    heron = CASE_BY_ID["document-heron"]
    assert heron.grade("Launch: 2027-03-14. Budget €418 250. Lead: Dana Okafor.").passed
    wrong = heron.grade("Launch: 14 March 2026, budget 418,250 EUR, lead Dana Okafor")
    assert not wrong.passed and wrong.coverage == 2 / 3
    temps = CASE_BY_ID["workflow-temps"]
    assert temps.grade("Warmest: day 9 at 25°C. Coldest: day 6 at 9°C.").passed
    assert not temps.grade("Warmest: day 4 at 23°C. Coldest: day 6 at 9°C.").passed
    assert CASE_BY_ID["recovered-temps"].grade("The average is 16.7°C.").passed
    totals = sales_totals()
    table = "\n".join(f"| {r} | {t:,} |" for r, t in totals.items())
    assert CASE_BY_ID["report-cold"].grade(table).passed
    assert not CASE_BY_ID["report-changed"].grade(table).passed     # stale totals fail
    changed = "\n".join(f"| {r} | {t} |" for r, t in sales_totals(changed=True).items())
    assert CASE_BY_ID["report-changed"].grade(changed).passed


def test_the_plan_pairs_every_case_with_every_arm_and_estimates_from_the_catalog():
    plan = build_plan(model="gemini-3.6-flash", trials=2, arms=("A", "B", "C"))
    assert len(plan.runs) == len(CASES) * 3 * 2
    # One fresh backend per (trial, arm) runs every case in order (warm cases follow their cold
    # one); a trial's arms run back to back, rotating the order per trial.
    block = plan.runs[:len(CASES)]
    assert {r.arm for r in block} == {"A"} and {r.trial for r in block} == {1}
    assert [r.case.case_id for r in block] == [case.case_id for case in CASES]
    order = [plan.runs[i * len(CASES)].arm for i in range(6)]
    assert order == ["A", "B", "C", "B", "C", "A"]
    assert plan.estimated_usd > 0 and plan.worst_case_usd > plan.estimated_usd
    assert set(plan.arm_flags) == {"A", "B", "C"}
    assert plan.arm_flags["C"]["semantic_reuse"] is True
    assert all(value is False for value in plan.arm_flags["A"].values())


def _outcome(case_id: str, arm: str, trial: int, answer: str, cost: str) -> CaseOutcome:
    return CaseOutcome(case_id=case_id, arm=arm, trial=trial, answer=answer,
                       cost_usd=Decimal(cost), latency_s=1.5 + trial, input_tokens=5_000,
                       cached_tokens=1_000 if arm == "C" else 0, output_tokens=400, calls=3)


def test_the_runner_stops_at_the_cap_and_records_what_never_ran():
    plan = build_plan(model="gemini-3.6-flash", trials=1, arms=("B", "C"),
                      case_ids=("reasoning-train", "followup-porto"))
    budget = HardBudget(Decimal("1.00"))
    seen: list[tuple[str, str]] = []

    async def execute(run, budget):
        seen.append((run.case.case_id, run.arm))
        if len(seen) == 3:
            raise BudgetExhausted("generate could cost up to $0.40")
        budget.settle(budget.reserve(Decimal("0.30"), label="call"), Decimal("0.30"))
        return _outcome(run.case.case_id, run.arm, run.trial, "16:20 May", "0.30")

    result = asyncio.run(run_plan(plan, execute, budget))
    assert len(result.outcomes) == 2 and result.stopped_by_budget
    assert result.stop_reason.startswith("generate could cost up to $0.40")
    assert [(r.case.case_id, r.arm) for r in result.not_run] == [("followup-porto", "C")]
    assert seen[2] == ("reasoning-train", "C")          # the stopped one is counted, not graded


def test_the_report_keeps_measured_and_modeled_apart_and_compares_only_preserved_quality(
        tmp_path: Path):
    outcomes = []
    for trial in (1, 2):
        outcomes += [_outcome("reasoning-train", "A", trial, "16:20", "0.050"),
                     _outcome("reasoning-train", "B", trial, "16:20", "0.040"),
                     _outcome("reasoning-train", "C", trial, "16:20", "0.020")]
        outcomes += [_outcome("followup-porto", "B", trial, "May", "0.030"),
                     _outcome("followup-porto", "C", trial, "June" if trial == 2 else "May",
                              "0.010")]
    summary = summarize(outcomes, model="gemini-3.6-flash", cap=Decimal("15"),
                        spent=Decimal("0.39"), arms=("A", "B", "C"))
    reasoning = summary["families"]["novel_reasoning"]
    assert reasoning["arms"]["C"]["passed"] == 2 and reasoning["arms"]["C"]["trials"] == 2
    assert reasoning["arms"]["B"]["cost_per_completed_usd"] == "0.040"
    assert reasoning["c_vs_b"]["comparable"] is True
    assert reasoning["c_vs_b"]["ratio_median"] == "0.500"            # 0.020 / 0.040
    assert reasoning["c_vs_b"]["ratio_range"] == ["0.500", "0.500"]
    followup = summary["families"]["conversational_followups"]
    assert followup["c_vs_b"]["comparable"] is False                  # C lost a trial
    assert "quality not preserved" in followup["c_vs_b"]["why"]
    assert followup["arms"]["C"]["failed_spend_usd"] == "0.010"
    assert summary["qualified_for_semantic_optimizations"] == ["novel_reasoning"]
    # A pair whose cost includes a call charged at its worst case (usage never arrived, e.g. a
    # stream stopped mid-way) is never compared: that charge isn't the architecture's cost.
    from dataclasses import replace
    skewed = [replace(o, unknown_cost_calls=1) if o.arm == "B" and o.case_id == "reasoning-train"
              else o for o in outcomes]
    worst = summarize(skewed, model="gemini-3.6-flash", cap=Decimal("15"), spent=Decimal("0.39"),
                      arms=("A", "B", "C"))["families"]["novel_reasoning"]
    assert worst["c_vs_b"]["comparable"] is False
    assert "charged at its worst case" in worst["c_vs_b"]["why"]
    assert worst["arms"]["B"]["unknown_cost_calls"] == 2
    assert summary["totals"]["measured_spend_usd"] == "0.39"
    assert summary["projections"]["label"].startswith("Modeled")
    markdown = render_markdown(summary)
    assert "Measured" in markdown and "Modeled" in markdown and "gemini-3.6-flash" in markdown
    assert "all models" not in markdown.lower().replace("not all models", "")
    (tmp_path / "report.json").write_text(json.dumps(summary))   # JSON-safe throughout
