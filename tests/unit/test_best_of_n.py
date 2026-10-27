"""Session 3: best-of-N — write-free variants, one winner, which alone acts."""

import pytest

from agent_host.contracts.types.domain import ExecutionMode
from agent_host.contracts.types.errors import SpendLimitReachedError
from agent_host.contracts.types.mission import (
    Approach, BestOfState, LandResult, SpendCheck, SpendStatus,
)
from agent_host.contracts.types.runs import MAX_TASK_CHARS, RunEventKind, RunSpec, RunState
from agent_host.core.mission.facts import RunFactsBook
from agent_host.core.orchestration.best_of_n import (
    BestOfN, GroupNotFoundError, is_group_id, variant_task,
)
from agent_host.core.orchestration.follow_up_lander import FollowUpLander
from tests.unit.mission_fakes import Clock, FakeRuns


class Spend:
    def __init__(self, allowed=True):
        self.allowed = allowed

    def check(self):
        status = SpendStatus("d", 3.0 if not self.allowed else 0.0,
                             2.0 if not self.allowed else None, not self.allowed, False, False)
        return SpendCheck(self.allowed, status)


class Lander:
    def __init__(self, runs):
        self.runs, self.landed, self.clients = runs, [], []

    async def land(self, group, original, winner, answer, *, client=None):
        self.runs.log.append(("land", winner.id))
        self.landed.append(winner.id)
        self.clients.append(client)
        return LandResult("follow_up", winner.id)


def make(allowed=True):
    runs = FakeRuns()
    lander = Lander(runs)
    facts = RunFactsBook()
    bon = BestOfN(runs, Spend(allowed), lander, facts, Clock())
    return bon, runs, lander, facts


SPEC = RunSpec("Fix the flaky test", workspace_id="proj", model="gemini-3-flash",
               skills=("tests",))


@pytest.mark.asyncio
async def test_best_of_n_lands_only_the_chosen_variant():
    bon, runs, lander, _ = make()
    group = await bon.start(SPEC, 3)
    a, b, c = (v.run_id for v in group.variants)
    runs.finish(a)
    runs.finish(b)
    runs.set_state(c, RunState.WORKING)
    owner = object()
    chosen = await bon.choose(group.group_id, b, client=owner)
    assert lander.landed == [b] and lander.clients == [owner]
    assert runs.stopped == [c]
    assert runs.log.index(("stop", c)) < runs.log.index(("land", b))
    assert chosen.state is BestOfState.CHOSEN and chosen.chosen_run_id == b
    assert chosen.follow_up_run_id == b


@pytest.mark.asyncio
async def test_variants_are_write_free_plan_mode():
    bon, runs, _, _ = make()
    group = await bon.start(SPEC, 2)
    assert [s.mode for s in runs.started] == [ExecutionMode.PLAN] * 2
    assert group.mode is ExecutionMode.DIRECT
    assert all(s.workspace_id == "proj" and s.skills == ("tests",) for s in runs.started)
    assert all(s.model == "gemini-3-flash" for s in runs.started)


@pytest.mark.asyncio
async def test_default_approaches_and_letters():
    bon, runs, _, _ = make()
    group = await bon.start(SPEC, 4)
    assert [(v.letter, v.approach) for v in group.variants] == [
        ("A", Approach.DIRECT), ("B", Approach.THOROUGH), ("C", Approach.CAUTIOUS),
        ("D", Approach.INVENTIVE)]
    assert runs.started[1].task.startswith("Fix the flaky test\n\n[Best-of-4 variant B · Thorough]")
    assert bon.group_of(group.variants[1].run_id) == (group.group_id, "B · Thorough")
    assert is_group_id(group.group_id)


@pytest.mark.asyncio
async def test_models_and_approaches_can_be_chosen_per_variant():
    bon, runs, _, _ = make()
    group = await bon.start(SPEC, 2, approaches=[Approach.INVENTIVE, Approach.CAUTIOUS],
                            models=["gemini-2.5-pro", None])
    assert [s.model for s in runs.started] == ["gemini-2.5-pro", "gemini-3-flash"]
    assert [v.approach for v in group.variants] == [Approach.INVENTIVE, Approach.CAUTIOUS]


@pytest.mark.asyncio
@pytest.mark.parametrize("n", [1, 5, 0, True])
async def test_n_outside_2_to_4_rejected(n):
    bon, runs, _, _ = make()
    with pytest.raises(ValueError):
        await bon.start(SPEC, n)
    assert runs.started == []


@pytest.mark.asyncio
async def test_mismatched_variant_lists_rejected():
    bon, _, _, _ = make()
    with pytest.raises(ValueError):
        await bon.start(SPEC, 3, approaches=[Approach.DIRECT])
    with pytest.raises(ValueError):
        await bon.start(SPEC, 2, models=["a", "b", "c"])


@pytest.mark.asyncio
async def test_plan_mode_spec_rejected():
    bon, _, _, _ = make()
    with pytest.raises(ValueError):
        await bon.start(RunSpec("t", mode=ExecutionMode.PLAN), 2)


@pytest.mark.asyncio
async def test_spend_blocked_refuses_best_of_n():
    bon, runs, _, _ = make(allowed=False)
    with pytest.raises(SpendLimitReachedError):
        await bon.start(SPEC, 3)
    assert runs.started == []


@pytest.mark.asyncio
async def test_partial_start_failure_stops_started_variants():
    bon, runs, _, _ = make()
    runs.fail_start_after = 2
    with pytest.raises(RuntimeError):
        await bon.start(SPEC, 3)
    assert len(runs.started) == 2 and sorted(runs.stopped) == sorted(runs.order)
    assert bon.list() == []


@pytest.mark.asyncio
async def test_choose_twice_is_idempotent_and_other_winner_refused():
    bon, runs, lander, _ = make()
    group = await bon.start(SPEC, 2)
    a, b = (v.run_id for v in group.variants)
    runs.finish(a)
    runs.finish(b)
    first = await bon.choose(group.group_id, a)
    assert await bon.choose(group.group_id, a) == first
    with pytest.raises(ValueError, match="already_chosen"):
        await bon.choose(group.group_id, b)
    assert lander.landed == [a]


@pytest.mark.asyncio
@pytest.mark.parametrize("state, code", [
    (RunState.WORKING, "variant_not_ready"), (RunState.QUEUED, "variant_not_ready"),
    (RunState.FAILED, "variant_failed"), (RunState.STOPPED, "variant_failed")])
async def test_choose_failed_or_working_variant_refused(state, code):
    bon, runs, lander, _ = make()
    group = await bon.start(SPEC, 2)
    a = group.variants[0].run_id
    runs.set_state(a, state)
    with pytest.raises(ValueError, match=code):
        await bon.choose(group.group_id, a)
    assert lander.landed == [] and runs.stopped == []


@pytest.mark.asyncio
async def test_choose_unknown_group_or_outsider():
    bon, runs, _, _ = make()
    group = await bon.start(SPEC, 2)
    with pytest.raises(GroupNotFoundError):
        await bon.choose("bestof-" + "0" * 32, group.variants[0].run_id)
    with pytest.raises(ValueError, match="not_in_group"):
        await bon.choose(group.group_id, "run-" + "9" * 32)


@pytest.mark.asyncio
async def test_needs_you_variant_can_win():
    bon, runs, lander, _ = make()
    group = await bon.start(SPEC, 2)
    a, b = (v.run_id for v in group.variants)
    runs.set_state(a, RunState.NEEDS_YOU)
    runs.set_state(b, RunState.NEEDS_YOU)
    await bon.choose(group.group_id, a)
    assert lander.landed == [a] and runs.stopped == [b]


@pytest.mark.asyncio
async def test_state_running_then_comparing():
    bon, runs, _, _ = make()
    group = await bon.start(SPEC, 2)
    a, b = (v.run_id for v in group.variants)
    runs.set_state(a, RunState.WORKING)
    assert bon.get(group.group_id).state is BestOfState.RUNNING
    runs.finish(a)
    runs.set_state(b, RunState.NEEDS_YOU)
    assert bon.get(group.group_id).state is BestOfState.COMPARING


@pytest.mark.asyncio
async def test_cancel_stops_every_live_variant():
    bon, runs, lander, _ = make()
    group = await bon.start(SPEC, 3)
    runs.finish(group.variants[0].run_id)
    cancelled = await bon.cancel(group.group_id)
    assert cancelled.state is BestOfState.CANCELLED
    assert len(runs.stopped) == 2 and lander.landed == []
    with pytest.raises(ValueError, match="cancelled"):
        await bon.choose(group.group_id, group.variants[0].run_id)


@pytest.mark.asyncio
async def test_compare_puts_variant_a_against_each_other():
    bon, runs, _, facts = make()
    group = await bon.start(SPEC, 3)
    for v, text in zip(group.variants, ["x\ny", "x\nz", "w"]):
        facts.on_event(runs.event(v.run_id, RunEventKind.TEXT, delta=text))
    comparisons = bon.compare(group.group_id)
    assert len(comparisons) == 2
    assert comparisons[0].a.run_id == group.variants[0].run_id
    assert comparisons[1].b.run_id == group.variants[2].run_id
    assert [d.op for d in comparisons[0].answer_diff] == ["same", "removed", "added"]


def test_variant_task_fits_max_chars():
    long = "x" * MAX_TASK_CHARS
    text = variant_task(long, "B", Approach.THOROUGH, 3)
    assert len(text) <= MAX_TASK_CHARS
    assert text.endswith("changes are applied only if the owner picks this variant.")
    RunSpec(text)   # still a valid task


@pytest.mark.asyncio
async def test_follow_up_lander_needs_you_awaits_approval():
    runs = FakeRuns()
    bon = BestOfN(runs, Spend(), FollowUpLander(runs), RunFactsBook(), Clock())
    group = await bon.start(SPEC, 2)
    a = group.variants[0].run_id
    runs.set_state(a, RunState.NEEDS_YOU)
    chosen = await bon.choose(group.group_id, a)
    assert chosen.follow_up_run_id is None and len(runs.started) == 2


@pytest.mark.asyncio
async def test_follow_up_lander_done_starts_follow_up_in_owner_mode():
    runs = FakeRuns()
    facts = RunFactsBook()
    bon = BestOfN(runs, Spend(), FollowUpLander(runs), facts, Clock())
    group = await bon.start(RunSpec("Tidy the repo", mode=ExecutionMode.TEACHER,
                                    workspace_id="proj"), 2)
    b = group.variants[1].run_id
    facts.on_event(runs.event(b, RunEventKind.TEXT, delta="Delete build/ and dist/."))
    runs.finish(b)
    chosen = await bon.choose(group.group_id, b)
    follow = runs.started[-1]
    assert chosen.follow_up_run_id == runs.order[-1]
    assert follow.mode is ExecutionMode.TEACHER and follow.workspace_id == "proj"
    assert follow.task.startswith("Carry out this task using the approach from variant B")
    assert "Task:\nTidy the repo" in follow.task
    assert follow.task.endswith("Chosen approach:\nDelete build/ and dist/.")

