"""M11's report (spec §24 cost-reporting rules): measured totals apart from modeled projections,
A/B/C side by side, cold and warm separately, paired C-vs-B ratios with their spread, and a
comparison only where quality held. One model configuration per report; never "all models".
"""

from __future__ import annotations

import statistics
from collections.abc import Sequence
from decimal import Decimal
from typing import Any, Final

from agent_host.core.evaluation.cases import CASE_BY_ID, FAMILIES
from agent_host.core.evaluation.runner import ARM_TITLES, CaseOutcome

_MILLS: Final = Decimal("0.001")
WORKLOADS: Final = (1_000, 5_000, 10_000)


def _usd(value: Decimal) -> str:
    return str(value.quantize(_MILLS))


def _percentile(values: Sequence[float], q: float) -> float:
    ordered = sorted(values)
    return ordered[min(len(ordered) - 1, int(q * len(ordered)))]


def _arm_stats(rows: list[tuple[CaseOutcome, bool, float]]) -> dict[str, Any]:
    passed = [o for o, ok, _ in rows if ok]
    failed = [o for o, ok, _ in rows if not ok]
    spent = sum((o.cost_usd for o, _, _ in rows), Decimal(0))
    stats: dict[str, Any] = {
        "trials": len(rows), "passed": len(passed),
        "coverage_mean": round(statistics.fmean(c for _, _, c in rows), 3),
        "spend_usd": _usd(spent),
        "cost_per_completed_usd": _usd(sum((o.cost_usd for o in passed), Decimal(0))
                                       / len(passed)) if passed else None,
        "failed_spend_usd": _usd(sum((o.cost_usd for o in failed), Decimal(0))),
        "latency_p50_s": round(statistics.median(o.latency_s for o, _, _ in rows), 2),
        "latency_p95_s": round(_percentile([o.latency_s for o, _, _ in rows], 0.95), 2),
        "input_tokens": sum(o.input_tokens for o, _, _ in rows),
        "cached_tokens": sum(o.cached_tokens for o, _, _ in rows),
        "output_tokens": sum(o.output_tokens for o, _, _ in rows),
        "calls": sum(o.calls for o, _, _ in rows),
        "unknown_cost_calls": sum(o.unknown_cost_calls for o, _, _ in rows),
        "errors": sorted({o.error for o, _, _ in rows if o.error}),
    }
    cpu = [o.cpu_s for o, _, _ in rows if o.cpu_s is not None]
    if cpu:
        stats["cpu_s_mean"] = round(statistics.fmean(cpu), 3)
    store = [o.store_bytes for o, _, _ in rows if o.store_bytes is not None]
    if store:
        stats["store_bytes_max"] = max(store)
    return stats


def _c_vs_b(b: list[tuple[CaseOutcome, bool, float]],
            c: list[tuple[CaseOutcome, bool, float]]) -> dict[str, Any]:
    if not b or not c:
        return {"comparable": False, "why": "B or C wasn't run"}
    if not all(ok for _, ok, _ in b) or not all(ok for _, ok, _ in c):
        return {"comparable": False,
                "why": "quality not preserved: a trial failed in B or C, so cost isn't compared"}
    by_key = {(o.case_id, o.trial): o for o, _, _ in b}
    pairs = [(by_key[(o.case_id, o.trial)], o) for o, _, _ in c if (o.case_id, o.trial) in by_key]
    measured = [(bo, co) for bo, co in pairs
                if not bo.unknown_cost_calls and not co.unknown_cost_calls]
    ratios = [co.cost_usd / bo.cost_usd for bo, co in measured if bo.cost_usd > 0]
    if not ratios:
        why = ("a call in every pair was charged at its worst case (its usage never arrived), "
               "so the cost isn't the architecture's" if pairs and not measured
               else "no paired trials with a measured B cost")
        return {"comparable": False, "why": why}
    return {"comparable": True, "pairs": len(ratios),
            "ratio_median": _usd(statistics.median(ratios)),
            "ratio_range": [_usd(min(ratios)), _usd(max(ratios))]}


def summarize(outcomes: Sequence[CaseOutcome], *, model: str, cap: Decimal, spent: Decimal,
              arms: Sequence[str], not_run: int = 0, stop_reason: str = "",
              mode: str = "live") -> dict[str, Any]:
    graded = [(o, *_graded(o)) for o in outcomes]
    families: dict[str, Any] = {}
    for family in FAMILIES:
        rows = [g for g in graded if CASE_BY_ID[g[0].case_id].family == family]
        if not rows:
            continue
        by_arm = {arm: [g for g in rows if g[0].arm == arm] for arm in arms}
        entry: dict[str, Any] = {"arms": {arm: _arm_stats(r) for arm, r in by_arm.items() if r},
                                 "c_vs_b": _c_vs_b(by_arm.get("B", []), by_arm.get("C", []))}
        workloads = {CASE_BY_ID[g[0].case_id].workload for g in rows}
        if len(workloads) > 1:
            entry["by_workload"] = {
                w: {arm: _arm_stats([g for g in r if CASE_BY_ID[g[0].case_id].workload == w])
                    for arm, r in by_arm.items()
                    if any(CASE_BY_ID[g[0].case_id].workload == w for g in r)}
                for w in sorted(workloads)}
        notes = sorted({CASE_BY_ID[g[0].case_id].note for g in rows
                        if CASE_BY_ID[g[0].case_id].note}
                       | {f"{g[0].arm} trial {g[0].trial}: {g[0].note}" for g in rows if g[0].note})
        if notes:
            entry["notes"] = notes
        families[family] = entry
    qualified = [f for f, e in families.items() if e["c_vs_b"].get("comparable")]
    per_task: dict[str, str] = {}
    for arm in arms:
        done = [o.cost_usd for o, ok, _ in graded if o.arm == arm and ok]
        if done:
            per_task[arm] = _usd(sum(done, Decimal(0)) / len(done))
    return {
        "mode": mode, "model": model, "cap_usd": str(cap),
        "arms": {arm: ARM_TITLES[arm] for arm in arms},
        "families": families,
        "qualified_for_semantic_optimizations": qualified,
        "totals": {"measured_spend_usd": str(spent), "runs": len(outcomes), "not_run": not_run,
                   "stopped_by_budget": stop_reason},
        "projections": {
            "label": "Modeled projection, not measured",
            "assumptions": ["the same mix of task families as this suite, equally weighted",
                            "the cost per completed task measured here, per arm",
                            "the same model, effort and Standard prices as this run",
                            "reuse and fallback rates as observed in this run"],
            "per_arm": {arm: {str(n): _usd(Decimal(cost) * n) for n in WORKLOADS}
                        for arm, cost in per_task.items()}},
        "limitations": [
            f"One model configuration ({model}); it says nothing about other models (not all "
            "models).",
            "A finite suite can't prove zero degradation on unseen requests.",
            "Edits and other carded actions aren't run unattended; coding is covered as reading.",
            "Embedding calls report no usage; they're charged at a size-based estimate (3 "
            "characters per token at the embedding rate).",
            "A call whose usage never arrived is charged at its worst case for the cap and kept "
            "out of the C-vs-B comparison.",
        ],
    }


def _graded(outcome: CaseOutcome) -> tuple[bool, float]:
    if outcome.error:
        return False, 0.0
    grade = CASE_BY_ID[outcome.case_id].grade(outcome.answer)
    return grade.passed, grade.coverage


def render_markdown(summary: dict[str, Any]) -> str:
    lines = [f"# M11 quality and cost report: {summary['model']}", ""]
    if summary.get("mode", "live") != "live":
        lines += [f"**{summary['mode'].upper()}**: nothing here was measured on Gemini.", ""]
    measured = "Measured" if summary.get("mode", "live") == "live" else "Simulated"
    lines += [
             f"Cap ${summary['cap_usd']}. **{measured}** spend: "
             f"${Decimal(summary['totals']['measured_spend_usd']):.4f} over "
             f"{summary['totals']['runs']} runs"
             f" ({summary['totals']['not_run']} not run).", ""]
    if summary["totals"]["stopped_by_budget"]:
        lines += [f"Stopped by the budget: {summary['totals']['stopped_by_budget']}", ""]
    lines += ["## Arms", ""] + [f"- {title}" for title in summary["arms"].values()] + [""]
    lines += [f"## {measured}, by task family", ""]
    for family, entry in summary["families"].items():
        lines += [f"### {family.replace('_', ' ').capitalize()}", "",
                  "| Arm | Passed | Cost per completed | Failed-task spend | p50 / p95 latency |"
                  " Input / cached / output tokens |", "|---|---|---|---|---|---|"]
        for arm, s in entry["arms"].items():
            cost = f"${s['cost_per_completed_usd']}" if s["cost_per_completed_usd"] else "n/a"
            lines.append(f"| {arm} | {s['passed']}/{s['trials']} | {cost} | "
                         f"${s['failed_spend_usd']} | {s['latency_p50_s']} s / "
                         f"{s['latency_p95_s']} s | {s['input_tokens']} / {s['cached_tokens']} / "
                         f"{s['output_tokens']} |")
        cmp_ = entry["c_vs_b"]
        lines += ["", (f"C vs B (paired, {cmp_['pairs']} pairs): cost ratio median "
                       f"{cmp_['ratio_median']}, range {cmp_['ratio_range'][0]}–"
                       f"{cmp_['ratio_range'][1]}." if cmp_["comparable"]
                       else f"C vs B: not compared ({cmp_['why']}).")]
        for note in entry.get("notes", []):
            lines.append(f"Note: {note}")
        lines.append("")
    qualified = summary["qualified_for_semantic_optimizations"]
    lines += ["## Qualified task classes", "",
              ("Quality held in every B and C trial for: " + ", ".join(qualified) + "."
               if qualified else "None: keep semantic optimizations off."), ""]
    projections = summary["projections"]
    lines += [f"## {projections['label']}", ""] + [f"- Assumes {a}." for a in
                                                     projections["assumptions"]] + [""]
    for arm, values in projections["per_arm"].items():
        lines.append(f"- {arm}: " + ", ".join(f"{int(n):,} tasks ≈ ${usd}"
                                              for n, usd in values.items()))
    lines += ["", "## Limitations", ""] + [f"- {item}" for item in summary["limitations"]]
    return "\n".join(lines) + "\n"
