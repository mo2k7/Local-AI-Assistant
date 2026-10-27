"""Typed plans (spec §13, §16; M6 exit: optimized and unoptimized deterministic plans agree)."""

from __future__ import annotations

import random
from decimal import Decimal

import pytest

from agent_host.core.execution import table_ops as ops
from agent_host.core.execution.plan import Fence, Plan, PlanError, PlanRunner, optimize

ORDERS = ops.from_records([
    {"order": 1, "cust": "c1", "amount": "10.00", "note": "rush"},
    {"order": 2, "cust": "c2", "amount": "5.50", "note": ""},
    {"order": 3, "cust": "c1", "amount": "2.25", "note": "gift"},
    {"order": 4, "cust": "c3", "amount": None, "note": "rush"},
    {"order": 5, "cust": "c9", "amount": "1.00", "note": "rush"}])
CUSTOMERS = ops.from_records([
    {"cust": "c1", "region": "EU"}, {"cust": "c2", "region": "US"},
    {"cust": "c3", "region": "EU"}, {"cust": "c1", "region": "UK"}])   # c1 twice: multiplicity
TABLES = {"orders": ORDERS, "customers": CUSTOMERS}


def loader(tables=TABLES):
    def load(params):
        table = tables[params["artifact"]]
        return table, f"sha256:{params['artifact']}:{table.row_count}"
    return load


FENCE = Fence(1, 1)


def run(plan: Plan, *, optimize_plan: bool, runner: PlanRunner | None = None, **kw):
    runner = runner or PlanRunner(load=loader())
    return runner.run(plan, fence=FENCE, current_fence=lambda: FENCE,
                      optimize_plan=optimize_plan, **kw)


REPORT = {"steps": [
    {"id": "o", "op": "SOURCE_READ", "artifact": "orders"},
    {"id": "c", "op": "SOURCE_READ", "artifact": "customers"},
    {"id": "j", "op": "JOIN", "inputs": ["o", "c"], "on": ["cust"], "how": "inner"},
    {"id": "eu", "op": "EXACT_FILTER", "input": "j",
     "where": [{"column": "region", "op": "=", "value": "EU"}]},
    {"id": "sum", "op": "AGGREGATE", "input": "eu", "group_by": ["cust"],
     "metrics": [{"fn": "sum", "column": "amount", "as": "total"}]},
    {"id": "out", "op": "RENDER", "input": "sum", "format": "csv"},
]}


def test_a_report_plan_computes_exact_values():
    result = run(Plan.parse(REPORT), optimize_plan=False)
    table = result.outputs["sum"].value
    assert [(r["cust"], r["total"]) for r in table.rows] == [("c1", Decimal("12.25")),
                                                              ("c3", Decimal("0"))]
    assert result.outputs["out"].value == "cust,total\r\nc1,12.25\r\nc3,0\r\n"


def test_a_filter_on_one_sides_column_moves_below_an_inner_join_and_results_agree():
    plan = Plan.parse(REPORT)
    optimized, log = optimize(plan, lambda sid: {"o": ORDERS.columns,
                                                 "c": CUSTOMERS.columns}.get(sid))
    assert log.applied == ("eu: filter moved below the join (right side)",)
    plain, fast = run(plan, optimize_plan=False), run(plan, optimize_plan=True)
    assert fast.outputs["out"].value == plain.outputs["out"].value


def test_a_right_side_filter_never_moves_below_a_left_join():
    raw = {"steps": [dict(s) for s in REPORT["steps"]]}
    raw["steps"][2]["how"] = "left"
    _, log = optimize(Plan.parse(raw), lambda sid: {"o": ORDERS.columns,
                                                    "c": CUSTOMERS.columns}.get(sid))
    assert log.applied == () and "can't move below left join" in log.skipped[0]


def test_unknown_column_origins_disable_the_rewrite():
    _, log = optimize(Plan.parse(REPORT), lambda sid: None)
    assert log.applied == () and log.skipped == ("eu: column origins unknown",)


def test_identical_subexpressions_and_unchanged_inputs_are_computed_once():
    runner = PlanRunner(load=loader())
    first = run(Plan.parse(REPORT), optimize_plan=True, runner=runner)
    again = run(Plan.parse(REPORT), optimize_plan=True, runner=runner)
    # Four computed steps (sources aren't computed): the pushed filter, join, sum, render.
    assert first.computed == 4 and first.reused == 0
    assert again.computed == 0 and again.reused == 4
    changed = dict(TABLES, orders=ops.from_records(list(ORDERS.rows)[:3]))
    runner._load = loader(changed)                     # an input changed: only dependents redo
    third = run(Plan.parse(REPORT), optimize_plan=True, runner=runner)
    assert third.computed == 3                          # join, sum and render redo
    assert third.reused == 1                            # the customers-side filter is reused


def test_semantic_steps_ask_once_per_distinct_value_and_restore_multiplicity():
    plan = Plan.parse({"steps": [
        {"id": "o", "op": "SOURCE_READ", "artifact": "orders"},
        {"id": "kind", "op": "SEMANTIC_CLASSIFY", "input": "o", "column": "note",
         "labels": ["urgent", "normal"], "instructions": "Is the order urgent?"},
        {"id": "n", "op": "AGGREGATE", "input": "kind", "group_by": ["note_label"],
         "metrics": [{"fn": "count_rows", "as": "orders"}]}]})
    waiting = run(plan, optimize_plan=True)
    [decision] = waiting.decisions
    assert decision.unique_values == ("rush", "", "gift")          # five rows, three values
    assert decision.multiplicity == {"rush": 3, "": 1, "gift": 1}
    done = run(plan, optimize_plan=True,
               decided={"kind": {"rush": "urgent", "": "normal", "gift": "normal"}})
    assert done.decisions == []
    assert [(r["note_label"], r["orders"]) for r in done.outputs["n"].value.rows] == \
        [("urgent", 3), ("normal", 2)]
    with pytest.raises(PlanError, match="not in the allowed list"):
        run(plan, optimize_plan=True, decided={"kind": {"rush": "panic", "": "normal",
                                                         "gift": "normal"}})


def test_a_result_finishing_after_steering_is_kept_but_not_committed():
    # The owner steered while the plan ran: the current fence is newer than the run's.
    result = PlanRunner(load=loader()).run(Plan.parse(REPORT), fence=FENCE,
                                           current_fence=lambda: Fence(2, 1))
    assert result.committed is False and "kept for the record" in result.stale_reason
    assert result.outputs["out"].value     # computed and kept for accounting


def test_an_effect_rechecks_the_fence_right_before_it_runs():
    done = []
    plan = Plan.parse({"steps": [
        {"id": "o", "op": "SOURCE_READ", "artifact": "orders"},
        {"id": "t", "op": "RENDER", "input": "o"},
        {"id": "save", "op": "EFFECT", "input": "t", "effect": "note", "title": "Orders"}]})
    runner = PlanRunner(load=loader(), effect=lambda p, v: done.append((p, v)) or {"ok": True})
    stale = runner.run(plan, fence=FENCE, current_fence=lambda: Fence(1, 2))
    assert stale.committed is False and done == []
    ok = runner.run(plan, fence=FENCE, current_fence=lambda: FENCE)
    assert ok.committed and len(done) == 1 and done[0][0]["title"] == "Orders"


@pytest.mark.parametrize("raw, message", [
    ({"steps": []}, "1-64 steps"),
    ({"steps": [{"id": "a", "op": "TELEPORT"}]}, "unknown operation"),
    ({"steps": [{"id": "a", "op": "EXACT_FILTER", "input": "a"}]}, "cycle"),
    ({"steps": [{"id": "a", "op": "JOIN", "inputs": ["x", "y"]}]}, "unknown input"),
    ({"steps": [{"id": "a", "op": "SOURCE_READ", "artifact": "o"},
                {"id": "a", "op": "SOURCE_READ", "artifact": "o"}]}, "duplicate"),
])
def test_malformed_plans_are_refused(raw, message):
    with pytest.raises(PlanError, match=message):
        Plan.parse(raw)


def test_validate_checks_the_artifact_against_the_request():
    plan = Plan.parse({"steps": [
        {"id": "o", "op": "SOURCE_READ", "artifact": "orders"},
        {"id": "v", "op": "VALIDATE", "input": "o", "row_count": 5,
         "columns": ["order", "price"], "not_null": ["amount"]}]})
    check = run(plan, optimize_plan=False).outputs["v"].value
    assert check == {"ok": False, "rows": 5, "failures": ["missing column 'price'",
                                                          "1 empty value(s) in 'amount'"]}


def _random_plan(rng: random.Random) -> dict:
    region = rng.choice(["EU", "US", "UK"])
    side_filter = rng.choice([
        {"column": "region", "op": "=", "value": region},
        {"column": "amount", "op": ">", "value": rng.choice(["1", "3", "6"])},
        {"column": "note", "op": "=", "value": rng.choice(["rush", "gift", ""])}])
    how = rng.choice(["inner", "left"])
    metric = rng.choice([{"fn": "sum", "column": "amount", "as": "m"},
                         {"fn": "count_rows", "as": "m"},
                         {"fn": "max", "column": "order", "as": "m"}])
    return {"steps": [
        {"id": "o", "op": "SOURCE_READ", "artifact": "orders"},
        {"id": "c", "op": "SOURCE_READ", "artifact": "customers"},
        {"id": "j", "op": "JOIN", "inputs": ["o", "c"], "on": ["cust"], "how": how},
        {"id": "f", "op": "EXACT_FILTER", "input": "j", "where": [side_filter]},
        {"id": "a", "op": "AGGREGATE", "input": "f", "group_by": ["cust"], "metrics": [metric]},
        {"id": "r", "op": "RENDER", "input": "a", "format": "csv"}]}


def _random_tables(rng: random.Random) -> dict:
    custs = ["c1", "c2", "c3", None]
    orders = ops.from_records([{"order": n, "cust": rng.choice(custs),
                                "amount": rng.choice([None, "1.10", "2", "5.55", "7"]),
                                "note": rng.choice(["rush", "gift", ""])}
                               for n in range(rng.randint(0, 12))] or
                              [{"order": 0, "cust": "c1", "amount": "1", "note": ""}])
    customers = ops.from_records([{"cust": rng.choice(custs), "region": rng.choice(
        ["EU", "US", "UK"])} for _ in range(rng.randint(1, 6))])
    return {"orders": orders, "customers": customers}


def test_optimized_and_unoptimized_plans_agree_on_random_inputs():
    rng = random.Random(20261027)
    moved = 0
    for _ in range(300):
        tables = _random_tables(rng)
        plan = Plan.parse(_random_plan(rng))
        plain = PlanRunner(load=loader(tables)).run(plan, fence=FENCE,
                                                    current_fence=lambda: FENCE,
                                                    optimize_plan=False)
        fast = PlanRunner(load=loader(tables)).run(plan, fence=FENCE,
                                                   current_fence=lambda: FENCE)
        assert fast.outputs["r"].value == plain.outputs["r"].value
        moved += bool(fast.rewrites.applied)
    assert moved > 50          # the rewrite actually fired in many of the cases
