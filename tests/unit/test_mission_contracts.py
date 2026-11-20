"""Session 3: mission control, spend, comparison and best-of-N value types."""

from dataclasses import FrozenInstanceError

import pytest

from agent_host.contracts.types.domain import ExecutionMode
from agent_host.contracts.types.mission import (
    Approach, BestOfGroup, BestOfState, BestOfVariant, ComparedRun, DiffLine, LandResult,
    MissionRow, MissionSnapshot, MissionTotals, RunComparison, SpendCheck, SpendStatus,
)
from agent_host.contracts.types.runs import RunId, RunState
from agent_host.contracts.types.workspace_layout import LayoutIntent

RID = RunId("run-" + "b" * 32)


def _status(**over) -> SpendStatus:
    values = dict(day="2026-10-26", spent_usd=0.1234567, limit_usd=None, blocked=False,
                  estimated=False, reset=False)
    values.update(over)
    return SpendStatus(**values)


def _row() -> MissionRow:
    return MissionRow(
        run_id=RID, task="Fix the test", state=RunState.WORKING, step="Running tests",
        step_index=3, started_ms=1_000, ended_ms=None, tokens=1_200, cost_usd=0.0123456789,
        files_touched=2, approvals_waiting=1, workspace_id="general", background=False,
        intent=LayoutIntent.CODE, group_id=None, variant=None,
    )


def test_snapshot_wire_round_numbers_and_shapes():
    totals = MissionTotals(live=1, working=1, needs_you=0, queued=0, paused=0, ended=0,
                           tokens=1_200, cost_usd=0.0123456789, approvals_waiting=1,
                           files_touched=2)
    snap = MissionSnapshot(version=4, at_ms=5_000, live=(_row(),), ended=(), ended_total=0,
                           ended_cursor=None, totals=totals, spend=_status())
    wire = snap.to_wire()
    assert set(wire) == {"version", "at_ms", "live", "ended", "ended_total", "ended_cursor",
                         "totals", "spend"}
    row = wire["live"][0]
    assert row["state"] == "working" and row["intent"] == "code"
    assert row["cost_usd"] == 0.012346
    assert wire["totals"]["cost_usd"] == 0.012346
    assert wire["spend"] == {"day": "2026-10-26", "spent_usd": 0.123457, "limit_usd": None,
                             "blocked": False, "estimated": False, "reset": False}
    assert wire["ended_cursor"] is None
    assert set(row) == {"run_id", "task", "state", "step", "step_index", "started_ms",
                        "ended_ms", "tokens", "cost_usd", "files_touched",
                        "approvals_waiting", "workspace_id", "background", "intent",
                        "group_id", "variant", "parent", "lead_session"}


def test_spend_status_blocked_requires_limit():
    with pytest.raises(ValueError):
        _status(blocked=True, limit_usd=None)
    assert SpendCheck(allowed=False, status=_status(blocked=True, limit_usd=0.1)).allowed is False


def test_frozen():
    with pytest.raises(FrozenInstanceError):
        _row().tokens = 5  # type: ignore[misc]


def test_best_of_group_wire():
    group = BestOfGroup(
        group_id="bestof-" + "c" * 32, task="Fix it", workspace_id="general",
        mode=ExecutionMode.DIRECT, state=BestOfState.COMPARING,
        variants=(BestOfVariant(run_id=RID, letter="A", approach=Approach.DIRECT, model=None),),
        chosen_run_id=None, follow_up_run_id=None, created_ms=7,
    )
    assert group.to_wire() == {
        "group_id": "bestof-" + "c" * 32, "task": "Fix it", "workspace_id": "general",
        "mode": "direct", "state": "comparing",
        "variants": [{"run_id": RID, "letter": "A", "approach": "direct", "model": None,
                      "label": "A · Direct"}],
        "chosen_run_id": None, "follow_up_run_id": None, "created_ms": 7,
        "edits": False, "landing": None, "clones_left": 0,
    }
    assert group.variants[0].label == "A · Direct"
    from dataclasses import replace

    from agent_host.contracts.types.held_edits import HeldLanding
    landed = replace(group, edits=True, clones_left=1,
                     landing=HeldLanding(2, 1, 0, ("land-a",), "Changes to your folders: 2"))
    assert landed.to_wire()["landing"] == {"landed": 2, "refused": 1, "conflicts": 0,
                                           "undo_tokens": ["land-a"],
                                           "summary": "Changes to your folders: 2"}
    assert landed.to_wire()["edits"] is True and landed.to_wire()["clones_left"] == 1


def test_comparison_wire():
    side = ComparedRun(run_id=RID, task="t", state=RunState.DONE, model=None, tokens=1,
                       cost_usd=0.5, duration_ms=10, files_touched=0, approvals=0, steps=2,
                       answer="hi")
    comparison = RunComparison(a=side, b=side, answer_diff=(DiffLine("same", "hi"),),
                               answer_diff_truncated=False, files_only_a=(), files_only_b=(),
                               files_both=(), files_known=False)
    wire = comparison.to_wire()
    assert wire["answer_diff"] == [{"op": "same", "text": "hi"}]
    assert wire["a"]["state"] == "done" and wire["files_known"] is False
    with pytest.raises(ValueError):
        DiffLine("changed", "x")  # type: ignore[arg-type]


def test_land_result_kinds():
    assert LandResult("follow_up", RID).to_wire() == {"kind": "follow_up", "run_id": RID}
    with pytest.raises(ValueError):
        LandResult("merged", RID)  # type: ignore[arg-type]
