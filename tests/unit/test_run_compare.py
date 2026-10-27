"""Session 3: comparing two runs side by side."""

from types import MappingProxyType

from agent_host.contracts.types.runs import RunSpec, RunState
from agent_host.core.mission.compare import MAX_DIFF_LINES, MAX_LINES, compare_runs
from agent_host.core.mission.facts import RunFacts
from tests.unit.mission_fakes import snapshot


def side(answer, *, tokens=10, cost=0.01, paths=None, steps=("a",), started=0, ended=1_000):
    snap = snapshot(RunSpec("Fix the test"), state=RunState.DONE, tokens=tokens, cost_usd=cost,
                    started_ms=started, ended_ms=ended, files_touched=len(paths or ()))
    facts = RunFacts(snap.id, answer, False, steps, MappingProxyType({}), 1, 0, "done")
    return snap, facts, paths


def test_compare_runs_diffs_answers_and_metrics():
    a = side("one\ntwo\nthree", tokens=100, cost=0.10, paths=("x.py", "y.py"))
    b = side("one\nTWO\nthree\nfour", tokens=150, cost=0.30, paths=("y.py", "z.py"),
             steps=("a", "b"), ended=4_000)
    result = compare_runs(a, b)
    assert [(d.op, d.text) for d in result.answer_diff] == [
        ("same", "one"), ("removed", "two"), ("added", "TWO"), ("same", "three"),
        ("added", "four")]
    assert result.a.tokens == 100 and result.b.cost_usd == 0.30
    assert result.a.duration_ms == 1_000 and result.b.duration_ms == 4_000
    assert result.b.steps == 2 and result.a.approvals == 1
    assert result.files_known
    assert result.files_only_a == ("x.py",) and result.files_only_b == ("z.py",)
    assert result.files_both == ("y.py",)
    assert not result.answer_diff_truncated


def test_compare_caps_large_answers():
    a = side("\n".join(f"a{i}" for i in range(MAX_LINES + 500)))
    b = side("\n".join(f"b{i}" for i in range(MAX_LINES + 500)))
    result = compare_runs(a, b)
    assert len(result.answer_diff) == MAX_DIFF_LINES and result.answer_diff_truncated
    assert MAX_LINES == 2_000 and MAX_DIFF_LINES == 600


def test_compare_files_unknown_when_no_journal():
    result = compare_runs(side("x", paths=None), side("x", paths=("a",)))
    assert not result.files_known
    assert result.files_only_a == result.files_only_b == result.files_both == ()


def test_compare_without_facts_uses_empty_answers():
    a = side("x")
    result = compare_runs((a[0], None, None), side("y"))
    assert result.a.answer == "" and result.a.steps == 0 and result.a.approvals == 0
    assert [(d.op, d.text) for d in result.answer_diff] == [("added", "y")]


def test_live_run_has_no_duration():
    snap, facts, paths = side("x")
    live = snapshot(RunSpec("t"), state=RunState.WORKING, ended_ms=None)
    assert compare_runs((live, None, None), (snap, facts, paths)).a.duration_ms is None
