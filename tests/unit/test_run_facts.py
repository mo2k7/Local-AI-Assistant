"""Session 3: per-run facts (final answer, steps, tools, approvals) from run events."""

from agent_host.contracts.types.runs import RunEventKind as K
from agent_host.core.mission.facts import RunFactsBook
from tests.unit.mission_fakes import FakeRuns, new_run_id


def feed(book, runs, rid, kind, **payload):
    book.on_event(runs.event(rid, kind, **payload))


def test_final_answer_is_last_text_segment():
    book, runs, rid = RunFactsBook(), FakeRuns(), new_run_id()
    feed(book, runs, rid, K.TEXT, delta="Let me ")
    feed(book, runs, rid, K.TEXT, delta="check.")
    feed(book, runs, rid, K.TOOL, name="browse_web", status="executing", summary="Searched")
    feed(book, runs, rid, K.STATUS, text="Thinking…")
    feed(book, runs, rid, K.TEXT, delta="The M4 ")
    feed(book, runs, rid, K.STATUS, text="Still writing")
    feed(book, runs, rid, K.TEXT, delta="costs $599.")
    feed(book, runs, rid, K.FINISHED, outcome="done", task_id="t1")
    facts = book.get(rid)
    assert facts.answer == "The M4 costs $599."
    assert facts.finished_outcome == "done" and not facts.answer_truncated


def test_steps_and_tools_count_each_call_once():
    book, runs, rid = RunFactsBook(), FakeRuns(), new_run_id()
    for status in ("executing", "success"):
        feed(book, runs, rid, K.TOOL, name="shell", status=status, summary="npm test")
    feed(book, runs, rid, K.TOOL, name="files", status="executing", summary="Read a.py")
    facts = book.get(rid)
    assert facts.steps == ("npm test", "Read a.py")
    assert dict(facts.tools) == {"shell": 1, "files": 1}


def test_caps_truncate_and_flag():
    book, runs, rid = RunFactsBook(max_answer_chars=10, max_steps=2), FakeRuns(), new_run_id()
    feed(book, runs, rid, K.TEXT, delta="0123456789abc")
    for i in range(3):
        feed(book, runs, rid, K.TOOL, name="shell", status="executing", summary="x" * 300)
    feed(book, runs, rid, K.TEXT, delta="final answer that is long")
    facts = book.get(rid)
    assert facts.answer == "final answ" and facts.answer_truncated
    assert len(facts.steps) == 2 and all(len(step) == 200 for step in facts.steps)
    assert facts.tools["shell"] == 3


def test_denied_approvals_counted():
    book, runs, rid = RunFactsBook(), FakeRuns(), new_run_id()
    for approval_id, decision in (("a1", "approved"), ("a2", "denied"), ("a3", "expired")):
        feed(book, runs, rid, K.APPROVAL, approval_id=approval_id, tool="shell", title="Run",
             detail="ls", risk="low", requires_owner_auth=False, expires_at_ms=None)
        feed(book, runs, rid, K.APPROVAL_RESOLVED, approval_id=approval_id, decision=decision)
    facts = book.get(rid)
    assert facts.approvals == 3 and facts.approvals_denied == 2


def test_eviction_keeps_live_runs():
    book, runs = RunFactsBook(max_ended=2), FakeRuns()
    live = new_run_id()
    feed(book, runs, live, K.TEXT, delta="working")
    ended = [new_run_id() for _ in range(3)]
    for rid in ended:
        feed(book, runs, rid, K.TEXT, delta="done")
        feed(book, runs, rid, K.FINISHED, outcome="done", task_id="t")
    assert book.get(ended[0]) is None
    assert book.get(ended[1]) is not None and book.get(ended[2]) is not None
    assert book.get(live).answer == "working"


def test_unknown_run_has_no_facts():
    assert RunFactsBook().get(new_run_id()) is None


def test_terminal_state_event_also_ends_the_run():
    book, runs, rid = RunFactsBook(max_ended=0), FakeRuns(), new_run_id()
    feed(book, runs, rid, K.TEXT, delta="x")
    feed(book, runs, rid, K.STATE, state="failed", reason="model error")
    assert book.get(rid) is None


def test_default_retention_follows_the_run_manager():
    import inspect

    from agent_host.core.mission.facts import MAX_ENDED_RUNS
    from agent_host.core.runs.run_manager import RunManager

    kept_by_manager = inspect.signature(RunManager.__init__).parameters["max_ended"].default
    assert kept_by_manager <= MAX_ENDED_RUNS <= 2 * kept_by_manager
    assert RunFactsBook().max_ended == MAX_ENDED_RUNS
