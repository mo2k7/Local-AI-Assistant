"""Session 3: the live overview — every run, totals, spend and coalesced change events."""

import asyncio

import pytest

from agent_host.contracts.types.mission import SpendStatus
from agent_host.contracts.types.runs import DEFAULT_WORKSPACE_ID, RunEventKind, RunSpec, RunState
from agent_host.contracts.types.workspace_layout import LayoutIntent
from agent_host.core.mission.service import MissionControl
from tests.unit.mission_fakes import Clock, FakeRuns, snapshot


class Spend:
    def __init__(self, spent=0.25, limit=None):
        self.value = SpendStatus("2026-10-26", spent, limit, False, False, False)

    def status(self) -> SpendStatus:
        return self.value


class Broadcasts:
    def __init__(self):
        self.sent = []

    async def __call__(self, domain, action, payload):
        self.sent.append((domain, action, payload))
        return len(self.sent)


def control(runs, **kw):
    sink = Broadcasts()
    service = MissionControl(runs, Spend(), Clock(), broadcast=sink, **kw)
    return service, sink


def add(runs, task, state, **fields):
    return runs.add(snapshot(RunSpec(task), state=state, **fields)).id


def test_mission_snapshot_aggregates_runs():
    runs = FakeRuns()
    add(runs, "a", RunState.WORKING, tokens=1_200, cost_usd=0.01, step="Running tests")
    add(runs, "b", RunState.NEEDS_YOU, approvals_waiting=2, tokens=300, cost_usd=0.002)
    add(runs, "c", RunState.DONE, files_touched=3, ended_ms=4_000, tokens=50)
    service, _ = control(runs)
    snap = service.snapshot()
    t = snap.totals
    assert (t.live, t.working, t.needs_you, t.queued, t.paused, t.ended) == (2, 1, 1, 0, 0, 1)
    assert t.tokens == 1_550 and t.cost_usd == pytest.approx(0.012)
    assert t.approvals_waiting == 2 and t.files_touched == 3
    assert snap.spend.spent_usd == 0.25
    assert [r.task for r in snap.live] == ["b", "a"] and [r.task for r in snap.ended] == ["c"]
    working = snap.live[1]
    assert working.step == "Running tests" and working.workspace_id == DEFAULT_WORKSPACE_ID


def test_live_rows_order_needs_you_first():
    runs = FakeRuns()
    add(runs, "queued", RunState.QUEUED, started_ms=1)
    add(runs, "paused", RunState.PAUSED, started_ms=2)
    add(runs, "work-late", RunState.WORKING, started_ms=9)
    add(runs, "work-early", RunState.WORKING, started_ms=3)
    add(runs, "needs", RunState.NEEDS_YOU, started_ms=10)
    service, _ = control(runs)
    assert [r.task for r in service.snapshot().live] == [
        "needs", "work-early", "work-late", "paused", "queued"]


def test_ended_rows_page_with_count_and_cursor_never_dropped():
    runs = FakeRuns()
    for i in range(120):
        add(runs, f"t{i}", RunState.DONE, ended_ms=1_000 + (i % 7) * 10)   # many ties
    service, _ = control(runs)
    seen, cursor = [], None
    while True:
        snap = service.snapshot(ended_limit=50, ended_cursor=cursor)
        assert snap.ended_total == 120
        seen += [r.run_id for r in snap.ended]
        cursor = snap.ended_cursor
        if cursor is None:
            break
    assert len(seen) == 120 and len(set(seen)) == 120
    ends = [runs.get(rid).ended_ms for rid in seen]
    assert ends == sorted(ends, reverse=True)


@pytest.mark.parametrize("limit", [0, 201, True, "5"])
def test_bad_page_size_rejected(limit):
    service, _ = control(FakeRuns())
    with pytest.raises(ValueError):
        service.snapshot(ended_limit=limit)


@pytest.mark.parametrize("cursor", ["nope", "12:", ":run-x", "x:run-" + "a" * 32])
def test_bad_cursor_rejected(cursor):
    service, _ = control(FakeRuns())
    with pytest.raises(ValueError):
        service.snapshot(ended_cursor=cursor)


def test_rows_carry_intent_and_group():
    runs = FakeRuns()
    rid = add(runs, "a", RunState.WORKING)

    class Layouts:
        def intent_of(self, run_id):
            return LayoutIntent.CODE if run_id == rid else None

    class Groups:
        def group_of(self, run_id):
            return ("bestof-" + "1" * 32, "B · Thorough") if run_id == rid else None

    service, _ = control(runs, layouts=Layouts(), groups=Groups())
    row = service.snapshot().live[0]
    assert row.intent is LayoutIntent.CODE
    assert (row.group_id, row.variant) == ("bestof-" + "1" * 32, "B · Thorough")


@pytest.mark.asyncio
async def test_mission_changed_is_coalesced():
    runs = FakeRuns()
    rid = add(runs, "a", RunState.WORKING)
    service, sink = control(runs, coalesce_ms=40)
    for _ in range(10):
        service.on_event(runs.event(rid, RunEventKind.STATUS, text="x"))
    await asyncio.sleep(0.12)
    assert len(sink.sent) == 1
    service.on_spend(Spend(1.0).value)
    await asyncio.sleep(0.12)
    assert len(sink.sent) == 2
    assert sink.sent[1][2]["version"] > sink.sent[0][2]["version"]


@pytest.mark.asyncio
async def test_mission_event_has_numbers_only():
    runs = FakeRuns()
    rid = add(runs, "secret task text", RunState.WORKING, step="reading /Users/me/x.txt")
    service, sink = control(runs, coalesce_ms=10)
    service.on_event(runs.event(rid, RunEventKind.STATUS, text="x"))
    await asyncio.sleep(0.05)
    domain, action, payload = sink.sent[0]
    assert (domain, action) == ("mission", "changed")
    assert set(payload) == {"version", "totals", "spend"}
    assert set(payload["spend"]) == {"spent_usd", "limit_usd", "blocked"}

    def leaves(value):
        if isinstance(value, dict):
            for item in value.values():
                yield from leaves(item)
        else:
            yield value

    assert all(isinstance(v, (int, float, bool)) or v is None for v in leaves(payload))


@pytest.mark.asyncio
async def test_close_cancels_a_pending_flush():
    runs = FakeRuns()
    rid = add(runs, "a", RunState.WORKING)
    service, sink = control(runs, coalesce_ms=50)
    service.on_event(runs.event(rid, RunEventKind.STATUS, text="x"))
    await service.close()
    await asyncio.sleep(0.1)
    assert sink.sent == []
