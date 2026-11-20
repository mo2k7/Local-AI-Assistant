"""Session 3 (item 1): run reports and comparisons outlive the run manager's memory.

The run index (`mission/runs.json`) holds ids, enums and numbers only; a run's task, answer and
steps come back from its own prompts in the encrypted conversation store.
"""

from __future__ import annotations

import json

import pytest

from agent_host.adapters.storage.run_archive_store import JsonRunArchive
from agent_host.adapters.storage.run_conversation import StoreRunConversation
from agent_host.contracts.ports.run_archive import RunConversation
from agent_host.contracts.ports.runs import RunNotFoundError
from agent_host.contracts.types.errors import AdapterError
from agent_host.contracts.types.mission import ArchivedRun
from agent_host.contracts.types.runs import RunEventKind, RunId, RunSpec, RunState
from agent_host.core.mission.compare import compare_runs
from agent_host.core.mission.facts import RunFactsBook
from agent_host.core.mission.history import RunHistory
from agent_host.core.mission.report import render_report
from tests.unit.mission_fakes import FakeRuns, snapshot

RID_A = RunId("run-0123456789abcdef0123456789abcdef")
RID_B = RunId("run-fedcba9876543210fedcba9876543210")
RID_C = RunId("run-00000000000000000000000000000001")
AT = 1_700_000_000_000


def archived(run_id=RID_A, **over) -> ArchivedRun:
    values = dict(run_id=run_id, session_id="session-1", state=RunState.DONE, started_ms=AT,
                  ended_ms=AT + 90_000, tokens=4_200, cost_usd=0.0123, files_touched=2,
                  approvals=1, approvals_denied=0, model="gemini-3-flash", workspace_id="general",
                  parent=None, lead_session=None, task_id="task-1", cut_short=False)
    values.update(over)
    return ArchivedRun(**values)


class Archive:
    def __init__(self, *runs: ArchivedRun) -> None:
        self.runs = {run.run_id: run for run in runs}
        self.writes = 0

    def record(self, run: ArchivedRun) -> None:
        self.runs[run.run_id] = run
        self.writes += 1

    def all(self):
        return tuple(self.runs.values())

    def get(self, run_id):
        return self.runs.get(run_id)

    def children_of(self, run_id):
        return tuple(r for r in self.runs.values() if r.parent == run_id)


class Conversation:
    def __init__(self, **by_run: RunConversation) -> None:
        self.by_run, self.reads = by_run, []

    def read(self, session_id, run_id):
        self.reads.append((session_id, run_id))
        return self.by_run.get(run_id)


ALPHA = RunConversation(task="Make the alpha folder", answer="Alpha is ready.",
                        answer_truncated=False, steps=("files", "shell"))


# -- the index --------------------------------------------------------------------------------


def test_archive_holds_no_text(tmp_path):
    store = JsonRunArchive(tmp_path / "runs.json")
    store.load()
    store.record(archived(reason_free := RID_A))
    body = json.loads((tmp_path / "runs.json").read_text())
    assert body["version"] == 1
    entry, = body["runs"]
    assert set(entry) == {"run_id", "session_id", "state", "started_ms", "ended_ms", "tokens",
                          "cost_usd", "files_touched", "approvals", "approvals_denied", "model",
                          "workspace_id", "parent", "lead_session", "task_id", "cut_short",
                          "interrupted"}
    assert entry["run_id"] == reason_free and entry["state"] == "done"
    assert all(isinstance(v, (int, float, bool, type(None))) or k in {
        "run_id", "session_id", "state", "model", "workspace_id", "parent", "lead_session",
        "task_id"} for k, v in entry.items())


def test_archive_keeps_the_newest_and_survives_a_reload(tmp_path):
    store = JsonRunArchive(tmp_path / "runs.json", max_entries=2)
    store.load()
    for run_id in (RID_A, RID_B, RID_C):
        store.record(archived(run_id))
    assert store.get(RID_A) is None and store.get(RID_C).run_id == RID_C
    store.record(archived(RID_B, state=RunState.STOPPED))       # a re-record moves it last
    reloaded = JsonRunArchive(tmp_path / "runs.json", max_entries=2)
    reloaded.load()
    assert [r.run_id for r in reloaded.all()] == [RID_C, RID_B]
    assert reloaded.get(RID_B).state is RunState.STOPPED


def test_archive_default_cap_is_2000(tmp_path):
    assert JsonRunArchive(tmp_path / "runs.json").max_entries == 2_000


def test_archive_children_of_a_lead(tmp_path):
    store = JsonRunArchive(tmp_path / "runs.json")
    store.load()
    store.record(archived(RID_A))
    store.record(archived(RID_B, parent=RID_A, started_ms=AT + 2))
    store.record(archived(RID_C, parent=RID_A, started_ms=AT + 1))
    assert [r.run_id for r in store.children_of(RID_A)] == [RID_C, RID_B]


@pytest.mark.parametrize("content", ["not json", '{"version": 9, "runs": []}',
                                     '{"version": 1, "runs": [{"run_id": "nope"}]}'])
def test_unreadable_archive_is_moved_aside_and_starts_empty(tmp_path, content):
    (tmp_path / "runs.json").write_text(content)
    store = JsonRunArchive(tmp_path / "runs.json")
    store.load()
    assert store.all() == ()
    assert not (tmp_path / "runs.json").exists()
    assert list(tmp_path.glob("runs.json.corrupt*"))


# -- the conversation reader ------------------------------------------------------------------


class Message:
    def __init__(self, role, content, request_id):
        self.role, self.content, self.meta = role, content, {"request_id": request_id}


class Store:
    def __init__(self, messages=(), progress=(), fail=False):
        self.messages, self.progress, self.fail, self.limits = list(messages), list(progress), fail, []

    def list_messages(self, session_id, *, limit):
        self.limits.append(("messages", limit))
        if self.fail:
            raise RuntimeError("database is locked")
        return self.messages

    def list_progress(self, session_id, *, limit):
        self.limits.append(("progress", limit))
        return self.progress


def test_conversation_reader_reads_only_this_runs_own_prompts():
    other = str(RID_B)
    store = Store(messages=[
        Message("user", "Earlier run's task", other), Message("assistant", "Earlier answer", other),
        Message("user", "Make the alpha folder", str(RID_A)),
        Message("assistant", "Working on it", str(RID_A)),
        Message("user", "Make the alpha folder", f"{RID_A}.2"),        # a rewind's restart
        Message("assistant", "Alpha is ready.", f"{RID_A}.2"),
        Message("user", "Next chat message", "chat-9")],
        progress=[{"request_id": other, "event_id": "tool:1", "content": "browse_web: ok=True"},
                  {"request_id": str(RID_A), "event_id": "tool:1", "content": "files: ok=True"},
                  {"request_id": str(RID_A), "event_id": "status", "content": "thinking"},
                  {"request_id": f"{RID_A}.2", "event_id": "tool:2",
                   "content": "shell: ok=True; requested=ls\nfiles: ok=False"}])
    read = StoreRunConversation(store).read("session-1", RID_A)
    assert read == RunConversation(task="Make the alpha folder", answer="Alpha is ready.",
                                   answer_truncated=False, steps=("files", "shell", "files"))
    assert store.limits == [("messages", 200), ("progress", 200)]


def test_conversation_reader_caps_the_answer_and_knows_no_run():
    store = Store(messages=[Message("user", "Task", str(RID_A)),
                            Message("assistant", "x" * 70_000, str(RID_A))])
    read = StoreRunConversation(store).read("session-1", RID_A)
    assert read.answer == "x" * 64_000 and read.answer_truncated
    assert StoreRunConversation(store).read("session-1", RID_B) is None


def test_conversation_reader_wraps_store_errors():
    with pytest.raises(AdapterError):
        StoreRunConversation(Store(fail=True)).read("session-1", RID_A)


# -- the history service ------------------------------------------------------------------------


@pytest.mark.asyncio
async def test_a_finished_run_is_recorded_with_its_session_and_counts():
    runs, facts, archive = FakeRuns(), RunFactsBook(), Archive()
    spec = RunSpec("Research hugo", parent=RID_C, model="gemini-3-flash")
    rid = runs.add(snapshot(spec, state=RunState.STOPPED, started_ms=AT, ended_ms=AT + 5_000,
                            tokens=900, cost_usd=0.5, files_touched=1, task_id="task-9",
                            reason="Stopped at the budget")).id
    runs.sessions[rid] = "session-7"
    history = RunHistory(runs, facts, archive, Conversation())
    for event in (runs.event(rid, RunEventKind.APPROVAL, approval_id="a1", tool="shell",
                             title="Run", detail="ls", risk="low", requires_owner_auth=False,
                             expires_at_ms=None),
                  runs.event(rid, RunEventKind.APPROVAL_RESOLVED, approval_id="a1",
                             decision="denied"),
                  runs.event(rid, RunEventKind.FINISHED, outcome="stopped", task_id="task-9")):
        facts.on_event(event)
        await history.on_event(event)
    assert archive.get(rid) == ArchivedRun(
        run_id=rid, session_id="session-7", state=RunState.STOPPED, started_ms=AT,
        ended_ms=AT + 5_000, tokens=900, cost_usd=0.5, files_touched=1, approvals=1,
        approvals_denied=1, model="gemini-3-flash", workspace_id="general", parent=RID_C,
        lead_session=None, task_id="task-9", cut_short=True)


@pytest.mark.asyncio
async def test_ended_runs_the_index_lacks_are_recorded_at_start():
    # Session 7's restore brings a run that was working at quit back STOPPED, with no FINISHED
    # event, and doesn't restore it again on the next launch: unless it is recorded now, its
    # report and compare are gone after one more restart.
    runs, archive = FakeRuns(), Archive(archived(RID_B, approvals=1))
    restored = runs.add(snapshot(RunSpec("Sort the invoices"), run_id=RID_A,
                                 state=RunState.STOPPED, started_ms=AT, ended_ms=AT + 1_000,
                                 tokens=300, cost_usd=0.01, files_touched=0)).id
    runs.sessions[restored] = "session-3"
    runs.add(snapshot(RunSpec("Already indexed"), run_id=RID_B, state=RunState.DONE,
                      ended_ms=AT))
    working = runs.add(snapshot(RunSpec("Still going"), run_id=RID_C,
                                state=RunState.WORKING)).id
    history = RunHistory(runs, RunFactsBook(), archive, Conversation())
    assert await history.catch_up() == 1
    entry = archive.get(restored)
    assert entry is not None and entry.state is RunState.STOPPED
    assert entry.session_id == "session-3" and entry.ended_ms == AT + 1_000
    assert archive.get(working) is None                   # not ended: recorded when it finishes
    assert archive.get(RID_B).approvals == 1              # an existing record is never replaced
    assert await history.catch_up() == 0


@pytest.mark.asyncio
async def test_a_run_is_indexed_when_first_seen_and_its_end_replaces_it():
    # Session 2's soak: a run still working when the backend stopped never reached the index.
    runs, archive = FakeRuns(), Archive()
    rid = runs.add(snapshot(RunSpec("Hold the line"), run_id=RID_A, state=RunState.WORKING,
                            started_ms=AT)).id
    history = RunHistory(runs, RunFactsBook(), archive, Conversation())
    await history.on_event(runs.event(rid, RunEventKind.STATUS, text="Working"))
    assert archive.get(rid).state is RunState.WORKING
    writes = archive.writes
    await history.on_event(runs.event(rid, RunEventKind.TEXT, delta="still going"))
    assert archive.writes == writes                       # indexed once, not on every event
    runs.finish(rid)
    await history.on_event(runs.event(rid, RunEventKind.FINISHED, outcome="done", task_id=None))
    assert archive.get(rid).state is RunState.DONE


@pytest.mark.asyncio
async def test_runs_still_working_at_shutdown_are_indexed_as_stopped():
    runs, archive = FakeRuns(), Archive()
    working = runs.add(snapshot(RunSpec("Hold the line"), run_id=RID_A, state=RunState.WORKING,
                                started_ms=AT)).id
    done = runs.add(snapshot(RunSpec("Done already"), run_id=RID_B, state=RunState.DONE,
                             ended_ms=AT)).id
    archive.record(archived(RID_B, approvals=2))
    history = RunHistory(runs, RunFactsBook(), archive, Conversation())
    assert await history.close_out() == 1
    entry = archive.get(working)
    assert entry.state is RunState.STOPPED and entry.interrupted and entry.ended_ms is not None
    assert archive.get(done).approvals == 2                 # an ended run's entry is kept as is
    after_restart = RunHistory(FakeRuns(), RunFactsBook(), archive, Conversation())
    snap, _ = await after_restart.side(RunId(working))
    assert snap.state is RunState.STOPPED and snap.reason == "Stopped when the agent restarted"


@pytest.mark.asyncio
async def test_at_start_a_run_left_working_by_an_abrupt_stop_reads_as_stopped():
    archive = Archive(archived(RID_A, state=RunState.WORKING, ended_ms=None),
                      archived(RID_B, state=RunState.WORKING, ended_ms=None))
    runs = FakeRuns()                       # RID_B came back (Session 7's restore), RID_A didn't
    runs.add(snapshot(RunSpec("Restored"), run_id=RID_B, state=RunState.STOPPED,
                      ended_ms=AT + 9, reason="The app closed while this agent was working"))
    history = RunHistory(runs, RunFactsBook(), archive, Conversation())
    assert await history.catch_up() == 2
    gone = archive.get(RID_A)
    assert gone.state is RunState.STOPPED and gone.interrupted
    assert archive.get(RID_B).state is RunState.STOPPED and archive.get(RID_B).ended_ms == AT + 9
    assert archive.get(RID_B).interrupted
    assert await history.catch_up() == 0


@pytest.mark.asyncio
async def test_report_after_a_restart_comes_from_the_index_and_the_conversation():
    conversation = Conversation(**{RID_A: ALPHA})
    history = RunHistory(FakeRuns(), RunFactsBook(), Archive(archived()), conversation)
    snap, facts = await history.side(RID_A)
    assert conversation.reads == [("session-1", RID_A)]
    assert (snap.state, snap.tokens, snap.cost_usd, snap.task_id) == (
        RunState.DONE, 4_200, 0.0123, "task-1")
    md = render_report(snap, facts, paths=None, now_ms=AT).markdown
    assert md.startswith("# Make the alpha folder\n")
    assert "| Duration | 1 min 30 s |" in md and "| Approvals | 1 (0 denied) |" in md
    assert "| Model | gemini-3-flash |" in md and "| Files changed | 2 |" in md
    assert "## Steps\n\n1. files\n2. shell\n" in md and "## Result\n\nAlpha is ready.\n" in md


@pytest.mark.asyncio
async def test_report_for_a_run_older_than_the_facts_window():
    runs, facts = FakeRuns(), RunFactsBook(max_ended=1)
    old = runs.add(snapshot(RunSpec("Make the alpha folder"), run_id=RID_A,
                            state=RunState.DONE, ended_ms=AT)).id
    new = runs.add(snapshot(RunSpec("Later"), run_id=RID_B, state=RunState.DONE, ended_ms=AT)).id
    runs.sessions[old] = "session-1"
    for rid in (old, new):
        facts.on_event(runs.event(rid, RunEventKind.TEXT, delta=f"{rid} answer"))
        facts.on_event(runs.event(rid, RunEventKind.FINISHED, outcome="done", task_id=None))
    assert facts.get(old) is None                          # pushed out of the 1-run window
    history = RunHistory(runs, facts, Archive(), Conversation(**{RID_A: ALPHA}))
    snap, got = await history.side(old)
    assert snap.id == old and got.answer == "Alpha is ready." and got.steps == ("files", "shell")
    _, live = await history.side(new)
    assert live.answer == f"{new} answer"                 # still in the window: the live facts


@pytest.mark.asyncio
async def test_compare_across_a_restart():
    beta = RunConversation(task="Make the beta folder", answer="Beta is ready.",
                           answer_truncated=False, steps=("files",))
    history = RunHistory(FakeRuns(), RunFactsBook(),
                         Archive(archived(RID_A), archived(RID_B, tokens=10)),
                         Conversation(**{RID_A: ALPHA, RID_B: beta}))
    a, b = await history.side(RID_A), await history.side(RID_B)
    compared = compare_runs((*a, None), (*b, None))
    assert [(d.op, d.text) for d in compared.answer_diff] == [
        ("removed", "Alpha is ready."), ("added", "Beta is ready.")]
    assert (compared.a.steps, compared.b.tokens) == (2, 10)


@pytest.mark.asyncio
async def test_unknown_run_and_unreadable_conversation():
    class Broken(Conversation):
        def read(self, session_id, run_id):
            raise AdapterError("locked", source="test")

    history = RunHistory(FakeRuns(), RunFactsBook(), Archive(archived()), Broken())
    with pytest.raises(RunNotFoundError):
        await history.side(RID_B)
    snap, facts = await history.side(RID_A)          # the numbers still report
    assert snap.spec.task == "Run report" and facts is None
    no_session = RunHistory(FakeRuns(), RunFactsBook(), Archive(archived(session_id=None)),
                            Conversation(**{RID_A: ALPHA}))
    snap, facts = await no_session.side(RID_A)
    assert facts is None and snap.state is RunState.DONE


@pytest.mark.asyncio
async def test_helpers_of_a_lead_after_a_restart_come_from_the_index():
    hugo = RunConversation(task="Research hugo", answer="Hugo is fast.", answer_truncated=False,
                           steps=())
    history = RunHistory(FakeRuns(), RunFactsBook(),
                         Archive(archived(RID_A),
                                 archived(RID_B, parent=RID_A, cost_usd=0.5, cut_short=True,
                                          state=RunState.STOPPED)),
                         Conversation(**{RID_B: hugo}))
    helper, = await history.helpers_of(RID_A)
    assert (helper.task, helper.state, helper.cost_usd, helper.answer, helper.cut_short) == (
        "Research hugo", RunState.STOPPED, 0.5, "Hugo is fast.", True)


@pytest.mark.asyncio
async def test_live_and_archived_helpers_merge_in_start_order_without_doubles():
    runs, facts = FakeRuns(), RunFactsBook()
    live = runs.add(snapshot(RunSpec("Research astro", parent=RID_A), run_id=RID_C,
                             state=RunState.WORKING, started_ms=AT + 9)).id
    history = RunHistory(runs, facts,
                         Archive(archived(RID_B, parent=RID_A, started_ms=AT + 1),
                                 archived(RID_C, parent=RID_A, started_ms=AT + 9)),
                         Conversation(**{RID_B: ALPHA}))
    helpers = await history.helpers_of(RID_A)
    assert [h.task for h in helpers] == ["Make the alpha folder", "Research astro"]
    assert helpers[1].state is RunState.WORKING and live == RID_C


def test_recent_costs_of_a_model_come_from_its_done_runs():
    archive = Archive(archived(RID_A, cost_usd=0.01),
                      archived(RID_B, cost_usd=0.5, state=RunState.FAILED),
                      archived(RID_C, cost_usd=0.03, model="gemini-2.5-pro"))
    archive.all = lambda: tuple(archive.runs.values())       # the port's newest-last listing
    history = RunHistory(FakeRuns(), RunFactsBook(), archive, Conversation())
    assert history.recent_costs("gemini-3-flash") == [0.01]
    assert history.recent_costs("gemini-2.5-pro") == [0.03]
    assert history.recent_costs(None) == [0.01, 0.03]      # no model named: every done run
