"""M11 benchmark: ``poetry run python -m tests.benchmarks.m11 [options]``.

Prints the plan (model, arms, cases, trials, the PriceCatalog estimate and the worst case the cap
guards), then:
- ``--dry-run``: runs it on recorded mock responses (no key, no network, no spend) and writes a
  report marked DRY RUN;
- otherwise (live): only at an interactive terminal, only with the owner's key, and only after
  the owner types RUN. Every billed call passes a hard cap that can never exceed the owner's
  authorized $15 (runbook: "Owner-supervised M11 run").
"""

from __future__ import annotations

import argparse
import asyncio
import json
import sys
import tempfile
from collections.abc import Callable
from datetime import datetime, timezone
from decimal import Decimal, InvalidOperation
from pathlib import Path
from typing import Any, Final

from agent_host.core.evaluation.budget import HardBudget
from agent_host.core.evaluation.cases import CASE_BY_ID
from agent_host.core.evaluation.report import render_markdown, summarize
from agent_host.core.evaluation.runner import ARM_TITLES, Plan, RunResult, build_plan, run_plan

AUTHORIZED_USD: Final = Decimal("15")       # the owner's authorization (2026-10-27)


def _plan_text(plan: Plan, cap: Decimal, mode: str) -> str:
    lines = [f"M11 benchmark plan ({mode})", f"  model: {plan.model} (same model and effort in "
             "every arm)", f"  trials: {plan.trials}   runs: {len(plan.runs)}", "  arms:"]
    lines += [f"    {ARM_TITLES[arm]}" for arm in plan.arms]
    lines.append("  cases:")
    seen: set[str] = set()
    for run in plan.runs:
        if run.case.case_id in seen:
            continue
        seen.add(run.case.case_id)
        case = run.case
        lines.append(f"    {case.case_id:16} {case.family:32} ~{case.est_calls} calls  "
                     f"{case.title}")
    lines += [f"  estimated cost (PriceCatalog, expected sizes): ${plan.estimated_usd:.2f}",
              f"  worst case if every call used its whole output window: "
              f"${plan.worst_case_usd:.2f}",
              f"  hard cap: ${cap:.2f} (never above the authorized ${AUTHORIZED_USD:.2f}); the "
              "run stops before any call that might cross it"]
    if plan.estimated_usd > cap:
        lines.append("  note: the estimate is above the cap, so the run will stop early")
    return "\n".join(lines)


def _write_report(out: Path, plan: Plan, result: RunResult, budget: HardBudget,
                  mode: str) -> Path:
    out.mkdir(parents=True, exist_ok=True)
    status = budget.status()
    summary = summarize(result.outcomes, model=plan.model, cap=budget.cap, spent=status.spent,
                        arms=plan.arms, not_run=len(result.not_run),
                        stop_reason=result.stop_reason, mode=mode)
    summary["budget"] = {"calls": status.calls, "refused": status.refused,
                         "overshoot_notes": list(status.overshoot_notes)}
    summary["runs"] = [{"case": o.case_id, "arm": o.arm, "trial": o.trial,
                        "passed": CASE_BY_ID[o.case_id].grade(o.answer).passed and not o.error,
                        "cost_usd": str(o.cost_usd), "latency_s": round(o.latency_s, 2),
                        "error": o.error, "note": o.note} for o in result.outcomes]
    (out / "report.json").write_text(json.dumps(summary, indent=2), encoding="utf-8")
    (out / "report.md").write_text(render_markdown(summary), encoding="utf-8")
    return out


async def _execute(plan: Plan, budget: HardBudget, *, factory: Callable[..., Any],
                   api_key: str, dry_run: bool) -> RunResult:
    from tests.benchmarks.m11.backend import BackendExecutor

    workdir = Path(tempfile.mkdtemp(prefix="m11-"))
    executor = BackendExecutor(model=plan.model, workdir=workdir, api_key=api_key,
                               client_factory=factory, budget=budget, dry_run=dry_run)
    return await run_plan(plan, executor, budget)


def main(argv: list[str] | None = None, *, ask: Callable[[str], str] = input,
         interactive: Callable[[], bool] = lambda: sys.stdin.isatty() and sys.stdout.isatty(),
         live_factory: Callable[..., Any] | None = None,
         print_: Callable[[str], None] = print) -> int:
    parser = argparse.ArgumentParser(prog="python -m tests.benchmarks.m11")
    parser.add_argument("--model", default="gemini-3.6-flash")
    parser.add_argument("--trials", type=int, default=2)
    parser.add_argument("--arms", default="A,B,C")
    parser.add_argument("--cases", default="", help="comma-separated case ids (default: all)")
    parser.add_argument("--cap", default=str(AUTHORIZED_USD))
    parser.add_argument("--dry-run", action="store_true")
    parser.add_argument("--out", default="")
    args = parser.parse_args(argv)
    try:
        cap = Decimal(args.cap)
        budget = HardBudget(cap, ceiling=AUTHORIZED_USD)
    except (InvalidOperation, ValueError) as exc:
        print_(f"Refused: {exc}")
        return 2
    case_ids = tuple(c for c in args.cases.split(",") if c) or None
    try:
        plan = build_plan(model=args.model, trials=args.trials,
                          arms=tuple(a for a in args.arms.split(",") if a), case_ids=case_ids)
    except (ValueError, KeyError) as exc:
        print_(f"Refused: {exc}")
        return 2
    mode = "dry run: recorded mock responses, simulated costs" if args.dry_run else "live"
    print_(_plan_text(plan, cap, mode))
    stamp = datetime.now(timezone.utc).strftime("%Y%m%dT%H%M%SZ")
    if args.dry_run:
        from tests.benchmarks.m11.mock_genai import MockGenAI

        result = asyncio.run(_execute(plan, budget, factory=MockGenAI, api_key="dry-run",
                                      dry_run=True))
        out = Path(args.out or tempfile.gettempdir()) / f"m11-dry-run-{stamp}"
    else:
        if not interactive():
            print_("Refused: a live run needs the owner at an interactive terminal.")
            return 3
        from tests.benchmarks.m11.backend import environment_key

        key = environment_key()
        if not key:
            print_("Refused: no GOOGLE_API_KEY (set it in the environment or the install's .env).")
            return 3
        answer = ask(f'Type RUN to spend up to ${cap:.2f} on live Gemini calls '
                     "(anything else cancels): ")
        if answer.strip() != "RUN":
            print_("Cancelled. Nothing was sent.")
            return 1
        if live_factory is None:
            import google.genai as genai_module

            live_factory = genai_module.Client
        result = asyncio.run(_execute(plan, budget, factory=live_factory, api_key=key,
                                      dry_run=False))
        out = Path(args.out or "docs/memory-architecture/m11-results") / f"live-{stamp}"
    path = _write_report(out, plan, result, budget, mode)
    status = budget.status()
    print_(f"{'Simulated' if args.dry_run else 'Spent'} ${status.spent:.4f} of ${cap:.2f} in "
           f"{status.calls} calls; {len(result.outcomes)} runs, {len(result.not_run)} not run.")
    if result.stopped_by_budget:
        print_(f"Stopped by the cap: {result.stop_reason}")
    print_(f"Report: {path / 'report.md'}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
