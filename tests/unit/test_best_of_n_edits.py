"""Best-of-N with real edits (Session 3, landing 2): each variant edits only its own copy;
choosing stops every variant, lands the winner's reviewed changes and discards the rest."""

from __future__ import annotations

import pytest

from agent_host.contracts.ports.held_edits import (
    HeldChange, HeldDiff, HeldLanding, held_workspace_id,
)
from agent_host.contracts.types.agent_environment import AccessMode
from agent_host.contracts.types.domain import ExecutionMode
from agent_host.contracts.types.errors import AdapterError
from agent_host.contracts.types.runs import RunSpec, RunState
from agent_host.core.mission.estimate import estimate_variants
from agent_host.core.orchestration.best_of_n import BestOfN
from agent_host.core.mission.facts import RunFactsBook
from tests.unit.mission_fakes import Clock, FakeRuns
from tests.unit.test_best_of_n import Lander, Spend


class Held:
    def __init__(self) -> None:
        self.diffs: dict[str, HeldDiff] = {}
        self.released: list[tuple] = []
        self.discarded: list[str] = []
        self.left: set[str] = set()
        self.fail: str | None = None
        self.log: list[tuple[str, str]] = []

    def diff(self, workspace_id):
        return self.diffs.get(workspace_id, HeldDiff((), "sha256:none", False))

    async def release(self, workspace_id, *, task_id, run_id, request_id, session_id, send,
                      expected_digest):
        self.log.append(("release", run_id))
        if self.fail:
            raise AdapterError(self.fail, source="test")
        self.released.append((workspace_id, run_id, request_id, session_id, expected_digest))
        return HeldLanding(1, 0, 0, ("land-1",), "Changes to your folders: 1 landed")

    def discard(self, workspace_id):
        self.discarded.append(workspace_id)
        return (f"/base/{workspace_id}/0",)

    def remaining(self, clones):
        return tuple(c for c in clones if c in self.left)


class Access:
    def __init__(self, mode=None) -> None:
        self.mode = mode

    def mode_for(self, workspace_id):
        return self.mode


def make(*, mode=None, held=True):
    runs, events = FakeRuns(), []

    async def discarded(group_id, workspace_ids):
        events.append((group_id, workspace_ids))

    port = Held() if held else None
    best = BestOfN(runs, Spend(), Lander(runs), RunFactsBook(), Clock(), held=port,
                   access=Access(mode), on_discarded=discarded, discard_wait_s=0.05)
    return best, runs, port, events


SPEC = RunSpec("Fix the flaky test", mode=ExecutionMode.DIRECT, workspace_id="proj-x")


@pytest.mark.asyncio
async def test_edit_variants_run_held_in_the_groups_mode():
    best, runs, _, _ = make()
    group = await best.start(SPEC, 2, edits=True)
    assert group.edits is True
    assert [s.mode for s in runs.started] == [ExecutionMode.DIRECT] * 2
    assert all(s.held_edits for s in runs.started)
    assert all("only in your own copy" in s.task for s in runs.started)
    plain = await best.start(SPEC, 2)
    assert plain.edits is False and not runs.started[-1].held_edits
    assert runs.started[-1].mode is ExecutionMode.PLAN


@pytest.mark.asyncio
async def test_edit_variants_are_refused_in_a_read_only_workspace_and_without_the_port():
    best, runs, _, _ = make(mode=AccessMode.READ_ONLY)
    with pytest.raises(ValueError, match="read_only"):
        await best.start(SPEC, 2, edits=True)
    assert runs.started == []
    assert (await best.start(SPEC, 2)).edits is False        # proposing still works there
    best, runs, _, _ = make(held=False)
    with pytest.raises(ValueError, match="edits_unavailable"):
        await best.start(SPEC, 2, edits=True)


@pytest.mark.asyncio
async def test_diff_reads_the_variants_own_copy():
    best, runs, held, _ = make()
    group = await best.start(SPEC, 2, edits=True)
    a = group.variants[0].run_id
    held.diffs[held_workspace_id(a)] = HeldDiff(
        (HeldChange("/p", "x.py", "changed", "-a\n+b\n"),), "sha256:aa", False)
    assert best.diff(group.group_id, a).digest == "sha256:aa"
    with pytest.raises(ValueError, match="not_in_group"):
        best.diff(group.group_id, "run-" + "0" * 32)
    plain = await best.start(SPEC, 2)
    with pytest.raises(ValueError, match="not_edits"):
        best.diff(plain.group_id, plain.variants[0].run_id)


@pytest.mark.asyncio
async def test_choose_stops_every_variant_then_lands_the_winner_and_discards_the_rest():
    best, runs, held, events = make()
    group = await best.start(SPEC, 3, edits=True)
    a, b, c = (v.run_id for v in group.variants)
    runs.finish(a)
    runs.sessions[a] = "session-a"
    runs.set_state(b, RunState.WORKING)
    chosen = await best.choose(group.group_id, a, expected_digest="sha256:aa", send=None)
    assert set(runs.stopped) == {b, c}
    assert held.released == [(held_workspace_id(a), a, a, "session-a", "sha256:aa")]
    assert held.discarded == [held_workspace_id(b), held_workspace_id(c)]
    assert events == [(group.group_id, (held_workspace_id(b), held_workspace_id(c)))]
    assert chosen.chosen_run_id == a and chosen.clones_left == 0
    assert chosen.landing == HeldLanding(1, 0, 0, ("land-1",),
                                         "Changes to your folders: 1 landed")
    last_stop = max(i for i, entry in enumerate(runs.log) if entry[0] == "stop")
    assert held.log == [("release", a)] and last_stop < len(runs.log)


@pytest.mark.asyncio
async def test_a_waiting_winner_is_stopped_before_it_lands():
    best, runs, held, _ = make()
    group = await best.start(SPEC, 2, edits=True)
    a, b = (v.run_id for v in group.variants)
    runs.set_state(a, RunState.NEEDS_YOU)
    runs.finish(b)
    await best.choose(group.group_id, a, expected_digest="sha256:aa", send=None)
    assert a in runs.stopped                     # it can't edit its copy after landing


@pytest.mark.asyncio
async def test_a_clone_left_behind_is_reported():
    best, runs, held, _ = make()
    group = await best.start(SPEC, 2, edits=True)
    a, b = (v.run_id for v in group.variants)
    runs.finish(a)
    held.left = {f"/base/{held_workspace_id(b)}/0"}
    chosen = await best.choose(group.group_id, a, expected_digest="sha256:aa", send=None)
    assert chosen.clones_left == 1


@pytest.mark.asyncio
async def test_a_failed_landing_leaves_the_group_open_and_the_losers_kept():
    best, runs, held, events = make()
    group = await best.start(SPEC, 2, edits=True)
    a, _ = (v.run_id for v in group.variants)
    runs.finish(a)
    held.fail = "the version's copy changed since you reviewed it; review it again"
    with pytest.raises(AdapterError, match="changed since you reviewed"):
        await best.choose(group.group_id, a, expected_digest="sha256:old", send=None)
    assert best.get(group.group_id).chosen_run_id is None
    assert held.discarded == [] and events == []


@pytest.mark.asyncio
async def test_an_edit_group_needs_the_reviewed_digest():
    best, runs, _, _ = make()
    group = await best.start(SPEC, 2, edits=True)
    runs.finish(group.variants[0].run_id)
    with pytest.raises(ValueError, match="review_first"):
        await best.choose(group.group_id, group.variants[0].run_id, send=None)


def test_estimate_from_recent_runs_and_a_typical_default():
    from_history = estimate_variants(3, "gemini-3-flash", [0.01, 0.02, 0.03, 0.04, 0.10])
    assert (from_history.low, from_history.typical, from_history.high) == (0.06, 0.09, 0.3)
    assert from_history.basis == "recent"
    default = estimate_variants(2, "gemini-2.5-pro", [])
    assert default.basis == "typical" and default.low < default.typical < default.high
    assert default.typical == pytest.approx(2 * 0.115)        # 60k in, 4k out at 2.5 Pro


@pytest.mark.asyncio
async def test_cancelling_an_edit_group_discards_every_copy():
    best, runs, held, events = make()
    group = await best.start(SPEC, 2, edits=True)
    ids = tuple(held_workspace_id(v.run_id) for v in group.variants)
    cancelled = await best.cancel(group.group_id)
    assert cancelled.chosen_run_id is None and held.discarded == list(ids)
    assert events == [(group.group_id, ids)] and held.released == []


@pytest.mark.asyncio
async def test_an_evicted_open_edit_group_discards_its_copies(monkeypatch):
    import asyncio

    import agent_host.core.orchestration.best_of_n as module
    monkeypatch.setattr(module, "MAX_GROUPS", 1)
    best, runs, held, events = make()
    first = await best.start(SPEC, 2, edits=True)
    await best.start(SPEC, 2)                                # pushes the first group out
    await asyncio.sleep(0)
    ids = tuple(held_workspace_id(v.run_id) for v in first.variants)
    assert held.discarded == list(ids) and events == [(first.group_id, ids)]
