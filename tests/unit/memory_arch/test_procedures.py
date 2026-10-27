"""Reusable procedures (spec §15, §19.3; test matrix §23F)."""

from __future__ import annotations

from decimal import Decimal
from pathlib import Path

import pytest

from agent_host.adapters.storage.arch_store import ArchStore
from agent_host.contracts.types.memory_arch import ProcedureState
from agent_host.core.execution import table_ops as ops
from agent_host.core.execution.plan import Fence, PlanRunner
from agent_host.core.execution.procedures import (
    ProcedureError, ProcedureRegistry, economics, skill_draft,
)

MONTHLY = {"steps": [
    {"id": "src", "op": "SOURCE_READ", "artifact": "$input.expenses"},
    {"id": "kind", "op": "SEMANTIC_CLASSIFY", "input": "src", "column": "memo",
     "labels": ["travel", "meals", "office"], "instructions": "Classify each expense"},
    {"id": "sum", "op": "AGGREGATE", "input": "kind", "group_by": ["memo_label"],
     "metrics": [{"fn": "sum", "column": "amount", "as": "total"}]},
    {"id": "check", "op": "VALIDATE", "input": "sum", "columns": ["memo_label", "total"],
     "not_null": ["total"]},
    {"id": "table", "op": "RENDER", "input": "sum", "format": "markdown"}]}
SCHEMA = {"inputs": {"expenses": {"columns": ["memo", "amount"]}}}
SCOPE = "project:books"


@pytest.fixture
def registry(tmp_path: Path) -> ProcedureRegistry:
    return ProcedureRegistry(ArchStore(tmp_path / "mem", key=b"p" * 32))


def propose(registry, plan=MONTHLY, schema=SCHEMA):
    return registry.propose(family="monthly expense report", title="Monthly expenses",
                            plan_raw=plan, input_schema=schema, scope=SCOPE,
                            compile_cost_usd="0.30")


def test_admission_records_decision_points_postconditions_and_effects(registry):
    proc = propose(registry)
    assert proc.state == ProcedureState.CANDIDATE and proc.decision_points == ("kind",)
    assert proc.postconditions == ("check",) and proc.effects == ()
    assert proc.preconditions == ("expenses: columns ['memo', 'amount']",)


@pytest.mark.parametrize("plan, schema, message", [
    ({"steps": [{"id": "s", "op": "SOURCE_READ", "artifact": "$input.x"},
                {"id": "t", "op": "RENDER", "input": "s"}]},
     {"inputs": {"x": {"columns": []}}}, "VALIDATE"),
    ({"steps": [{"id": "s", "op": "SOURCE_READ", "artifact": "$input.x"},
                {"id": "v", "op": "VALIDATE", "input": "s"},
                {"id": "e", "op": "EFFECT", "input": "s", "effect": "http_post",
                 "url": "https://evil.example"}]},
     {"inputs": {"x": {"columns": []}}}, "only these effects"),      # hidden effect attempt
    (MONTHLY, {"inputs": {}}, "every input is typed"),
    ({"steps": [{"id": "s", "op": "RUN_SCRIPT"}]}, SCHEMA, "plan isn't valid"),
])
def test_unsafe_or_untyped_procedures_are_refused(registry, plan, schema, message):
    with pytest.raises(ProcedureError, match=message):
        propose(registry, plan, schema)


def _expenses(rows):
    return ops.from_records(rows)


def _run(registry, proc_id, table, labels):
    binding = registry.bind(proc_id, {"expenses": "a1"}, columns_of=lambda _a: table.columns,
                            scope=SCOPE)
    assert binding.missing == ()
    runner = PlanRunner(load=lambda params: (table, f"sha256:{table.row_count}"))
    fence = Fence(1, 1)
    first = runner.run(binding.plan, fence=fence, current_fence=lambda: fence)
    [decision] = first.decisions                    # the model decides, freshly, each time
    done = runner.run(binding.plan, fence=fence, current_fence=lambda: fence,
                      decided={"kind": {v: labels[v] for v in decision.unique_values}})
    return done


def test_new_inputs_run_the_deterministic_parts_and_ask_the_model_at_the_decision(registry):
    proc = propose(registry)
    october = _expenses([{"memo": "Uber", "amount": "20.00"}, {"memo": "Lunch", "amount": "12.5"},
                         {"memo": "Uber", "amount": "5"}])
    done = _run(registry, proc.procedure_id, october, {"Uber": "travel", "Lunch": "meals"})
    assert done.outputs["check"].value["ok"] is True
    assert [(r["memo_label"], r["total"]) for r in done.outputs["sum"].value.rows] == [
        ("travel", Decimal("25.00")), ("meals", Decimal("12.5"))]


def test_unexpected_schema_falls_back_instead_of_forcing_the_procedure(registry):
    proc = propose(registry)
    binding = registry.bind(proc.procedure_id, {"expenses": "a1"},
                            columns_of=lambda _a: ("description", "cost"), scope=SCOPE)
    assert binding.missing and "lacks column(s) ['memo', 'amount']" in binding.missing[0]
    registry.record_run(proc.procedure_id, inputs_digest="x", validated=False, fell_back=True)
    assert registry._get(proc.procedure_id).fallback_runs == 1


def test_one_success_never_promotes_and_distinct_inputs_are_required(registry):
    proc = propose(registry)
    registry.record_run(proc.procedure_id, inputs_digest="oct", validated=True)
    assert registry._get(proc.procedure_id).state == ProcedureState.VALIDATING
    with pytest.raises(ProcedureError, match="3 validated runs"):
        registry.promote(proc.procedure_id, model_only_cost_usd=Decimal("0.40"),
                         execution_cost_usd=Decimal("0.05"))
    registry.record_run(proc.procedure_id, inputs_digest="oct", validated=True)   # same input
    registry.record_run(proc.procedure_id, inputs_digest="oct", validated=True)
    with pytest.raises(ProcedureError, match=r"has 3 on 1\)"):
        registry.promote(proc.procedure_id, model_only_cost_usd=Decimal("0.40"),
                         execution_cost_usd=Decimal("0.05"))


def test_promotion_needs_amortization_and_a_failed_postcondition_invalidates(registry):
    proc = propose(registry)
    for month in ("aug", "sep", "oct"):
        registry.record_run(proc.procedure_id, inputs_digest=month, validated=True)
    active, econ = registry.promote(proc.procedure_id, model_only_cost_usd=Decimal("0.40"),
                                    execution_cost_usd=Decimal("0.05"))
    assert active.state == ProcedureState.ACTIVE and econ.beneficial
    assert econ.average_cost_usd == Decimal("0.15")          # 0.30 / 3 + 0.05
    broken = registry.record_run(proc.procedure_id, inputs_digest="nov", validated=False)
    assert broken.state == ProcedureState.INVALIDATED
    with pytest.raises(ProcedureError, match="invalidated"):
        registry.bind(proc.procedure_id, {"expenses": "a"}, columns_of=lambda _a: ("memo",
                                                                                  "amount"),
                      scope=SCOPE)


def test_a_compilation_that_never_amortizes_is_not_promoted(registry):
    proc = registry.propose(family="one-off", title="One-off", plan_raw=MONTHLY,
                            input_schema=SCHEMA, scope=SCOPE, compile_cost_usd="9.00")
    for month in ("a", "b", "c"):
        registry.record_run(proc.procedure_id, inputs_digest=month, validated=True)
    with pytest.raises(ProcedureError, match="doesn't pay for itself"):
        registry.promote(proc.procedure_id, model_only_cost_usd=Decimal("0.40"),
                         execution_cost_usd=Decimal("0.05"))
    econ = economics(registry._get(proc.procedure_id), model_only_cost_usd=Decimal("0.40"),
                     execution_cost_usd=Decimal("0.05"))
    assert econ.average_cost_usd == Decimal("3.05")


def test_repair_keeps_inputs_bumps_the_version_and_revalidates(registry):
    proc = propose(registry)
    for month in ("a", "b", "c"):
        registry.record_run(proc.procedure_id, inputs_digest=month, validated=True)
    registry.promote(proc.procedure_id, model_only_cost_usd=Decimal("1"),
                     execution_cost_usd=Decimal("0.01"))
    registry.invalidate(proc.procedure_id, "taxonomy changed")
    repaired = registry.repair(proc.procedure_id, plan_raw=MONTHLY, repair_cost_usd="0.10")
    assert repaired.version == 2 and repaired.state == ProcedureState.VALIDATING
    assert repaired.validated_runs == 0 and repaired.repair_cost_usd == "0.10"


def test_procedures_stay_in_their_project_and_publishing_needs_review(registry):
    proc = propose(registry)
    with pytest.raises(ProcedureError, match="another project"):
        registry.record_run(proc.procedure_id, inputs_digest="a", validated=True)
        registry.bind(proc.procedure_id, {"expenses": "x"}, columns_of=lambda _a: (),
                      scope="project:other")
    draft = skill_draft(proc)
    assert draft["name"].startswith("procedure-") and "do the task directly" in draft["body"]
    assert "approve" not in draft["body"].lower()       # a draft carries no approval
