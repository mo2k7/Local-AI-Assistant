"""Session 3: the layout service follows runs, remembers workspaces and publishes changes."""

import asyncio

import pytest

from agent_host.contracts.ports.runs import RunNotFoundError
from agent_host.contracts.types.domain import ExecutionMode
from agent_host.contracts.types.runs import RunEventKind, RunSpec
from agent_host.contracts.types.workspace_layout import LayoutIntent, LayoutReason, RunLayout
from agent_host.core.workspace.service import LayoutService
from tests.unit.mission_fakes import Clock, FakeRuns, snapshot

TOOL = RunEventKind.TOOL


class Memory:
    def __init__(self, known: dict[str, LayoutIntent] | None = None) -> None:
        self.known = dict(known or {})
        self.remembered: list[tuple[str, LayoutIntent]] = []

    def recall(self, workspace_id: str) -> LayoutIntent | None:
        return self.known.get(workspace_id)

    def remember(self, workspace_id: str, intent: LayoutIntent) -> None:
        self.known[workspace_id] = intent
        self.remembered.append((workspace_id, intent))


class Hint:
    def __init__(self, answer: LayoutIntent | None = None, fail: bool = False) -> None:
        self.answer, self.fail, self.calls = answer, fail, []

    async def hint(self, task: str) -> LayoutIntent | None:
        self.calls.append(task)
        if self.fail:
            raise RuntimeError("down")
        return self.answer


def setup(task="Hello there", workspace="general", memory=None, hint=None):
    runs, published = FakeRuns(), []

    async def publish(layout: RunLayout) -> None:
        published.append(layout)

    service = LayoutService(runs, memory or Memory(), hint, publish, clock=Clock())
    snap = runs.add(snapshot(RunSpec(task, workspace_id=workspace)))
    return service, runs, snap.id, published


async def started(service, runs, rid):
    await service.on_event(runs.event(rid, RunEventKind.STATUS, text="Thinking…"))
    await service.settle()


@pytest.mark.asyncio
async def test_remembered_layout_used_for_next_run_in_workspace():
    service, runs, rid, published = setup(memory=Memory({"proj": LayoutIntent.DATA}),
                                          workspace="proj")
    await started(service, runs, rid)
    assert service.get(rid).intent is LayoutIntent.DATA
    assert published[0].reason is LayoutReason.REMEMBERED and published[0].layout_seq == 1


@pytest.mark.asyncio
async def test_task_rules_decide_without_the_hint():
    hint = Hint(LayoutIntent.RESEARCH)
    service, runs, rid, _ = setup(task="Plot the CSV", hint=hint)
    await started(service, runs, rid)
    assert service.get(rid).intent is LayoutIntent.DATA
    assert service.get(rid).reason is LayoutReason.CLASSIFIED
    assert hint.calls == []


@pytest.mark.asyncio
async def test_hint_used_only_when_rules_inconclusive():
    hint = Hint(LayoutIntent.RESEARCH)
    service, runs, rid, published = setup(task="Hello there", hint=hint)
    await started(service, runs, rid)
    assert hint.calls == ["Hello there"]
    assert [p.intent for p in published] == [LayoutIntent.CHAT, LayoutIntent.RESEARCH]
    assert service.get(rid).reason is LayoutReason.HINT


@pytest.mark.asyncio
async def test_hint_failure_falls_back_to_chat():
    service, runs, rid, published = setup(hint=Hint(fail=True))
    await started(service, runs, rid)
    assert service.get(rid).intent is LayoutIntent.CHAT
    assert service.get(rid).reason is LayoutReason.DEFAULT
    assert len(published) == 1


@pytest.mark.asyncio
async def test_late_hint_never_overrides_the_owner():
    gate = asyncio.Event()

    class SlowHint:
        async def hint(self, task: str) -> LayoutIntent | None:
            await gate.wait()
            return LayoutIntent.RESEARCH

    service, runs, rid, _ = setup(hint=SlowHint())
    await service.on_event(runs.event(rid, RunEventKind.STATUS, text="go"))
    await service.choose(rid, LayoutIntent.CODE)
    gate.set()
    await service.settle()
    assert service.get(rid).intent is LayoutIntent.CODE


@pytest.mark.asyncio
async def test_tool_events_switch_after_two_signals_and_publish_once():
    service, runs, rid, published = setup()
    await started(service, runs, rid)
    for status in ("executing", "success"):
        await service.on_event(runs.event(rid, TOOL, name="browse_web", status=status,
                                          summary="Searched"))
    assert service.get(rid).intent is LayoutIntent.CHAT          # one call = one signal
    await service.on_event(runs.event(rid, TOOL, name="browse_web", status="executing",
                                      summary="Fetched"))
    assert service.get(rid).intent is LayoutIntent.RESEARCH
    assert [p.layout_seq for p in published] == [1, 2]


@pytest.mark.asyncio
async def test_pinned_run_ignores_tools():
    service, runs, rid, _ = setup()
    await started(service, runs, rid)
    await service.pin(rid)
    for _ in range(3):
        await service.on_event(runs.event(rid, TOOL, name="computer_use", status="executing",
                                          summary="Click"))
    assert service.get(rid).intent is LayoutIntent.CHAT and service.get(rid).pinned


@pytest.mark.asyncio
async def test_finish_remembers_the_final_layout_for_the_workspace():
    memory = Memory()
    service, runs, rid, _ = setup(memory=memory, workspace="proj")
    await started(service, runs, rid)
    await service.choose(rid, LayoutIntent.DOCUMENT)
    await service.on_event(runs.event(rid, RunEventKind.FINISHED, outcome="done",
                                      task_id="task-1"))
    await service.settle()
    assert memory.remembered[-1] == ("proj", LayoutIntent.DOCUMENT)
    assert service.get(rid).intent is LayoutIntent.DOCUMENT    # still readable after the end


@pytest.mark.asyncio
async def test_undo_and_owner_actions_publish():
    service, runs, rid, published = setup()
    await started(service, runs, rid)
    await service.choose(rid, LayoutIntent.CODE)
    undone = await service.undo(rid)
    assert undone is not None and undone.intent is LayoutIntent.CHAT
    assert await service.undo(rid) is None
    assert [p.reason for p in published][-2:] == [LayoutReason.OWNER, LayoutReason.UNDONE]


@pytest.mark.asyncio
async def test_layout_event_payload_ids_and_enums_only():
    service, runs, rid, published = setup()
    await started(service, runs, rid)
    wire = published[0].to_wire()
    for key, value in wire.items():
        if key == "panels":
            assert all(set(p) == {"id", "kind", "role"} for p in value)
        else:
            assert isinstance(value, (str, bool, int)), key
    assert wire["run_id"] == rid and wire["intent"] == "chat"


@pytest.mark.asyncio
async def test_get_unknown_run_raises():
    service, _, _, _ = setup()
    with pytest.raises(RunNotFoundError):
        service.get("run-" + "0" * 32)


@pytest.mark.asyncio
async def test_owner_action_on_a_run_not_yet_seen_creates_its_layout():
    service, runs, rid, published = setup(task="Plot the CSV")
    pinned = await service.pin(rid)
    assert pinned.intent is LayoutIntent.DATA and pinned.pinned


@pytest.mark.asyncio
async def test_events_of_unknown_runs_are_ignored():
    service, runs, _, published = setup()
    ghost = "run-" + "f" * 32
    await service.on_event(runs.event(ghost, RunEventKind.STATUS, text="x"))
    assert published == []


@pytest.mark.asyncio
async def test_tracker_cap_evicts_oldest_ended():
    runs, published = FakeRuns(), []

    async def publish(layout):
        published.append(layout)

    clock = Clock()
    service = LayoutService(runs, Memory(), None, publish, clock=clock, max_trackers=3)
    ids = [runs.add(snapshot(RunSpec(f"task {i}"))).id for i in range(4)]
    for rid in ids[:3]:
        await service.on_event(runs.event(rid, RunEventKind.STATUS, text="go"))
    await service.on_event(runs.event(ids[0], RunEventKind.FINISHED, outcome="done",
                                      task_id="t"))
    await service.on_event(runs.event(ids[3], RunEventKind.STATUS, text="go"))
    await service.settle()
    with pytest.raises(RunNotFoundError):
        service.get(ids[0])
    assert all(service.get(rid) for rid in ids[1:])


@pytest.mark.asyncio
async def test_run_consumes_watch_all_until_stopped():
    service, runs, rid, published = setup()
    stop = asyncio.Event()
    task = asyncio.create_task(service.run(stop))
    runs.emit(rid, RunEventKind.STATUS, text="go")
    for _ in range(50):
        if published:
            break
        await asyncio.sleep(0.01)
    stop.set()
    await asyncio.wait_for(task, 1)
    assert published and published[0].run_id == rid


@pytest.mark.asyncio
async def test_teacher_mode_counts_toward_research():
    service, runs, _, _ = setup()
    rid = runs.add(snapshot(RunSpec("Explain sources", mode=ExecutionMode.TEACHER))).id
    await started(service, runs, rid)
    assert service.get(rid).intent is LayoutIntent.RESEARCH
