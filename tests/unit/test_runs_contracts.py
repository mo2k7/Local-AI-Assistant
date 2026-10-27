"""Run contracts (Ring 0): validation of owner input and the wire invariants."""

from __future__ import annotations

import pytest

from agent_host.contracts.types.domain import ExecutionMode
from agent_host.contracts.types.runs import (
    MAX_TASK_CHARS,
    BudgetLimit,
    PinnedRule,
    RunBudget,
    RunEvent,
    RunEventKind,
    RunId,
    RunSpec,
    RunState,
    is_run_id,
)

_RUN = RunId("run-" + "a" * 32)


def test_spec_defaults_and_wire_shape():
    spec = RunSpec(task="Tidy Downloads")
    assert spec.workspace_id == "general" and spec.mode is ExecutionMode.DIRECT
    assert spec.skills == () and spec.budget == RunBudget() and spec.parent is None
    assert RunSpec.from_wire({"task": "Tidy Downloads"}) == spec


@pytest.mark.parametrize("params", [
    {},
    {"task": "   "},
    {"task": "x" * (MAX_TASK_CHARS + 1)},
    {"task": "t", "workspace_id": "../etc"},
    {"task": "t", "workspace_id": ""},
    {"task": "t", "mode": "god"},
    {"task": "t", "skills": "pdf"},
    {"task": "t", "skills": ["PDF"]},
    {"task": "t", "skills": ["a", "a"]},
    {"task": "t", "skills": [f"s{i}" for i in range(17)]},
    {"task": "t", "budget": {"max_tokens": 0}},
    {"task": "t", "budget": {"max_tokens": True}},
    {"task": "t", "budget": {"max_cost_usd": float("nan")}},
    {"task": "t", "budget": {"max_cost_usd": -1}},
    {"task": "t", "budget": {"max_minutes": 3}},
    {"task": "t", "budget": [1]},
    {"task": "t", "parent": "run-x"},
    {"task": "t", "retry_of": 7},
    {"task": "t", "model": ""},
    {"task": "t", "deep_think": "yes"},
    {"task": "t", "approved": True},
])
def test_spec_from_wire_refuses_bad_input(params):
    with pytest.raises(ValueError):
        RunSpec.from_wire(params)


def test_spec_from_wire_refuses_non_objects():
    with pytest.raises(ValueError):
        RunSpec.from_wire(["task"])


def test_budget_reports_the_first_cap_reached_in_order():
    budget = RunBudget(max_tokens=100, max_seconds=10, max_cost_usd=0.5)
    assert budget.exceeded(tokens=99, seconds=9.9, cost_usd=0.49) is None
    assert budget.exceeded(tokens=100, seconds=10, cost_usd=1) is BudgetLimit.TOKENS
    assert budget.exceeded(tokens=0, seconds=10, cost_usd=1) is BudgetLimit.TIME
    assert budget.exceeded(tokens=0, seconds=0, cost_usd=0.5) is BudgetLimit.COST
    assert RunBudget().exceeded(tokens=10**9, seconds=10**9, cost_usd=10**9) is None
    assert budget.cap(BudgetLimit.TIME) == 10


def test_terminal_states():
    assert {s for s in RunState if s.is_terminal} == {
        RunState.DONE, RunState.FAILED, RunState.STOPPED}


def test_run_ids_are_backend_minted_shape_only():
    assert is_run_id(_RUN)
    assert not is_run_id("run-ABC") and not is_run_id(None) and not is_run_id("x" * 36)


def test_event_payload_must_have_exactly_the_kind_keys():
    RunEvent(_RUN, 1, RunEventKind.TEXT, {"delta": "hi"})
    with pytest.raises(ValueError):
        RunEvent(_RUN, 1, RunEventKind.TEXT, {})
    with pytest.raises(ValueError):
        RunEvent(_RUN, 1, RunEventKind.TEXT, {"delta": "hi", "html": "<b>"})
    with pytest.raises(ValueError):
        RunEvent(_RUN, 0, RunEventKind.TEXT, {"delta": "hi"})
    finished = RunEvent(_RUN, 2, RunEventKind.FINISHED, {"outcome": "done", "task_id": None})
    assert "sentence" not in finished.payload


def test_event_payload_is_an_owned_copy():
    source = {"name": "shell", "status": "executing", "summary": "ls"}
    event = RunEvent(_RUN, 1, RunEventKind.TOOL, source)
    source["summary"] = "changed"
    assert event.payload["summary"] == "ls"


def test_pinned_rule_text_is_bounded():
    with pytest.raises(ValueError):
        PinnedRule("rule-1", "")
    with pytest.raises(ValueError):
        PinnedRule("rule-1", "x" * 501)


def test_skill_mode_defaults_to_assistant_and_is_validated():
    assert RunSpec(task="t").skill_mode == "assistant"
    assert RunSpec.from_wire({"task": "t", "skill_mode": "code"}).skill_mode == "code"
    assert RunSpec(task="t", skill_mode="research").to_wire()["skill_mode"] == "research"
    with pytest.raises(ValueError):
        RunSpec.from_wire({"task": "t", "skill_mode": "study"})


def test_default_workspace_is_general():
    assert RunSpec(task="t").workspace_id == "general"


def test_continues_a_finished_run_or_an_old_chat_but_not_both():
    run = "run-" + "d" * 32
    assert RunSpec.from_wire({"task": "t", "continues": run}).continues == run
    session = RunSpec.from_wire({"task": "t", "continues_session": "5f0c1d2e-aaaa"})
    assert session.continues_session == "5f0c1d2e-aaaa" and session.continues is None
    for bad in ({"continues": "chat-1"}, {"continues_session": ""},
                {"continues_session": "x" * 101}, {"continues_session": 7},
                {"continues": run, "continues_session": "s"}):
        with pytest.raises(ValueError):
            RunSpec.from_wire({"task": "t", **bad})
