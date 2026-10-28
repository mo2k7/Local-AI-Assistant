"""M11's plan and runner (spec §24): the same model and effort for every arm; one fresh backend
per (trial, arm) runs every case in order, so warm cases follow their cold one and each trial
starts cold; the arms of a trial run back to back, rotating their order per trial. The runner
stops at the first call the budget refuses and records what never ran. It never retries.
"""

from __future__ import annotations

from collections.abc import Awaitable, Callable, Sequence
from dataclasses import dataclass, field
from datetime import date
from decimal import Decimal
from typing import Any, Final

from agent_host.core.evaluation.budget import BudgetExhausted, HardBudget, worst_case_cost
from agent_host.core.evaluation.cases import CASE_BY_ID, CASES, BenchmarkCase

# The app's own system instruction and tool definitions ride on every call: about 22k tokens
# in the dry run (measured from the real requests); the plan's estimate adds them per call.
APP_OVERHEAD_TOKENS: Final = 22_000
_OPTIMIZATIONS: Final = ("structured_context", "adaptive_compaction", "semantic_reuse",
                         "procedures", "incremental_recompute", "artifact_capture",
                         "durable_runs")
# Spec §19's three baselines, as flag sets of the one app (same model, effort and tier):
ARMS: Final[dict[str, dict[str, bool]]] = {
    "A": {name: False for name in _OPTIMIZATIONS},                       # naive
    "B": {name: name == "structured_context" for name in _OPTIMIZATIONS},  # ordinary caching
    "C": {name: True for name in _OPTIMIZATIONS},                        # complete
}
ARM_TITLES: Final = {
    "A": "A, naive: every Session 7 optimization off",
    "B": "B, competent: stable-prefix layout only, so Gemini's ordinary caching applies",
    "C": "C, complete: every optimization on, including semantic reuse (off in the app pending "
         "this evidence)",
}


@dataclass(frozen=True)
class PlannedRun:
    case: BenchmarkCase
    arm: str
    trial: int


@dataclass(frozen=True)
class Plan:
    model: str
    trials: int
    arms: tuple[str, ...]
    runs: tuple[PlannedRun, ...]
    estimated_usd: Decimal          # from each case's expected calls and sizes
    worst_case_usd: Decimal         # every call at its full output window: what the cap guards
    arm_flags: dict[str, dict[str, bool]]


@dataclass(frozen=True)
class CaseOutcome:
    case_id: str
    arm: str
    trial: int
    answer: str
    cost_usd: Decimal
    latency_s: float
    input_tokens: int = 0
    cached_tokens: int = 0
    output_tokens: int = 0
    calls: int = 0
    error: str = ""
    note: str = ""                      # e.g. a run that finished before it could be stopped
    unknown_cost_calls: int = 0         # charged at their worst case (usage never arrived)
    cpu_s: float | None = None          # the backend process's CPU for this case
    store_bytes: int | None = None      # arch.db after this case


@dataclass
class RunResult:
    outcomes: list[CaseOutcome] = field(default_factory=list)
    not_run: list[PlannedRun] = field(default_factory=list)
    stopped_by_budget: bool = False
    stop_reason: str = ""


Executor = Callable[[PlannedRun, HardBudget], Awaitable[CaseOutcome]]


def build_plan(*, model: str, trials: int, arms: Sequence[str] = ("A", "B", "C"),
               case_ids: Sequence[str] | None = None, on: date | None = None) -> Plan:
    if trials < 1:
        raise ValueError("at least one trial")
    unknown = [arm for arm in arms if arm not in ARMS]
    if unknown or not arms:
        raise ValueError(f"unknown arms: {unknown}")
    cases = tuple(CASE_BY_ID[c] for c in case_ids) if case_ids else CASES
    for case in cases:
        if case.follows and case.follows not in {c.case_id for c in cases}:
            raise ValueError(f"{case.case_id} follows {case.follows}, which isn't selected")
    runs: list[PlannedRun] = []
    for trial in range(1, trials + 1):
        shift = (trial - 1) % len(arms)
        for arm in tuple(arms[shift:]) + tuple(arms[:shift]):
            runs += [PlannedRun(case, arm, trial) for case in cases]
    estimate = worst = Decimal(0)
    for run in runs:
        case = run.case
        per_call_input = case.est_input_tokens + APP_OVERHEAD_TOKENS
        estimate += case.est_calls * worst_case_cost(
            model, input_tokens=per_call_input, output_tokens=case.est_output_tokens,
            on=on).amount
        worst += case.est_calls * worst_case_cost(
            model, input_tokens=per_call_input * 2, output_tokens=65_536, on=on).amount
    return Plan(model, trials, tuple(arms), tuple(runs), estimate, worst,
                {arm: dict(ARMS[arm]) for arm in arms})


async def run_plan(plan: Plan, execute: Executor, budget: HardBudget) -> RunResult:
    result = RunResult()
    try:
        for index, run in enumerate(plan.runs):
            try:
                result.outcomes.append(await execute(run, budget))
            except BudgetExhausted as stop:
                result.stopped_by_budget, result.stop_reason = True, str(stop)
                result.not_run = list(plan.runs[index + 1:])
                break
    finally:
        close: Any = getattr(execute, "aclose", None)
        if callable(close):
            await close()
    return result
