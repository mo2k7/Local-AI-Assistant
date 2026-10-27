"""Session 3 (lead + workers): the chat agent starts child agents and collects their answers."""

from __future__ import annotations

import asyncio
import json

import pytest

from agent_host.contracts.types.domain import ExecutionMode
from agent_host.contracts.types.mission import SpendCheck, SpendStatus
from agent_host.contracts.types.runs import (
    RunBudget, RunEventKind, RunId, RunSpec, RunState, is_run_id,
)
from agent_host.core.orchestration.delegation import DelegationCaller, DelegationService
from tests.unit.mission_fakes import Clock, FakeRuns, snapshot

SESSION = "session-lead-1"


class Spend:
    def __init__(self, allowed: bool = True) -> None:
        self.allowed = allowed

    def check(self) -> SpendCheck:
        status = SpendStatus("d", 3.0, 2.0 if not self.allowed else None, not self.allowed,
                             False, False)
        return SpendCheck(self.allowed, status)


def run_id_of(request_id: str) -> RunId | None:
    base = request_id.split(".", 1)[0]
    return RunId(base) if is_run_id(base) else None


def make(*, allowed: bool = True, **kw):
    runs, audit = FakeRuns(), []
    service = DelegationService(runs, run_id_of=run_id_of, spend=Spend(allowed), clock=Clock(),
                                audit=lambda event, data: audit.append((event, data)), **kw)
    return service, runs, audit


def chat(mode: ExecutionMode = ExecutionMode.DIRECT, session: str = SESSION,
         client: object = "owner-client", workspace: str | None = "general") -> DelegationCaller:
    return DelegationCaller(request_id="req-chat-1", session_id=session, client=client,
                            mode=mode, model="gemini-3-flash", deep_think=True,
                            workspace_id=workspace)


def as_run(run_id: str) -> DelegationCaller:
    return DelegationCaller(request_id=f"{run_id}.2", session_id=f"run-session-{run_id[-4:]}",
                            client="owner-client", mode=ExecutionMode.DIRECT)


async def delegate(service, caller, task="Research hugo", **extra):
    return await service.handle("delegate", {"task": task, **extra}, caller)


@pytest.mark.asyncio
async def test_delegate_respects_depth_and_fanout():
    service, runs, _ = make()
    started = [await delegate(service, chat(), f"Part {i}") for i in range(6)]
    assert all(r["ok"] for r in started) and len({r["run_id"] for r in started}) == 6
    seventh = await delegate(service, chat(), "Part 7")
    assert not seventh["ok"] and "6 agents" in seventh["error"]
    runs.finish_with(RunId(started[0]["run_id"]), "done")
    assert (await delegate(service, chat(), "Part 7"))["ok"]       # a slot freed up

    child = started[1]["run_id"]                                      # depth 1
    refused = await delegate(service, as_run(child), "Grandchild")
    assert not refused["ok"] and "can't start agents" in refused["error"]

    parent_run = runs.add(snapshot(RunSpec("Lead run"))).id
    grand = runs.add(snapshot(RunSpec("Child of a run", parent=parent_run))).id
    chat_child = runs.add(snapshot(RunSpec("Chat child", lead_session=SESSION))).id
    for caller_run in (grand, chat_child):
        assert not (await delegate(service, as_run(caller_run)))["ok"]
    assert len(runs.started) == 7


@pytest.mark.asyncio
async def test_total_children_per_lead_is_capped():
    service, runs, _ = make(max_live=2, max_total=3)
    for i in range(3):
        result = await delegate(service, chat(), f"Part {i}")
        runs.finish_with(RunId(result["run_id"]), "ok")
    refused = await delegate(service, chat(), "One more")
    assert not refused["ok"] and "3 agents" in refused["error"]


@pytest.mark.asyncio
async def test_children_never_exceed_parent_access():
    service, runs, _ = make()
    await delegate(service, chat(), "From chat", budget={"max_tokens": 50_000})
    spec = runs.started[-1]
    assert (spec.mode, spec.model, spec.deep_think) == (ExecutionMode.DIRECT, "gemini-3-flash",
                                                        True)
    assert spec.lead_session == SESSION and spec.parent is None
    assert spec.workspace_id == "general" and spec.budget == RunBudget(max_tokens=50_000)
    assert runs.clients[-1] == "owner-client"            # its cards go to the owner's app

    lead = runs.add(snapshot(RunSpec(
        "Lead run", workspace_id="proj", mode=ExecutionMode.TEACHER, skills=("tests",),
        model="gemini-2.5-pro", budget=RunBudget(max_cost_usd=0.5)))).id
    await delegate(service, as_run(lead), "From a run")
    spec = runs.started[-1]
    assert spec.parent == lead and spec.lead_session is None
    assert (spec.workspace_id, spec.mode, spec.skills, spec.model) == (
        "proj", ExecutionMode.TEACHER, ("tests",), "gemini-2.5-pro")
    assert spec.budget == RunBudget(max_cost_usd=0.5)     # the lead's caps carry over

    refused = await delegate(service, chat(ExecutionMode.PLAN), "In plan mode")
    assert not refused["ok"] and len(runs.started) == 2


@pytest.mark.asyncio
@pytest.mark.parametrize("args", [{}, {"task": ""}, {"task": "x" * 20_001},
                                  {"task": "t", "budget": {"max_tokens": -1}},
                                  {"task": "t", "budget": "lots"}])
async def test_delegate_rejects_bad_arguments(args):
    service, runs, _ = make()
    result = await service.handle("delegate", args, chat())
    assert not result["ok"] and runs.started == []


@pytest.mark.asyncio
async def test_spend_cap_refuses_delegate():
    service, runs, _ = make(allowed=False)
    result = await delegate(service, chat())
    assert not result["ok"] and "spend limit" in result["error"] and runs.started == []


@pytest.mark.asyncio
async def test_collect_returns_each_child_result():
    service, runs, _ = make()
    ids = [(await delegate(service, chat(), f"Research {name}"))["run_id"]
           for name in ("hugo", "jekyll", "astro")]

    async def finish_later():
        await asyncio.sleep(0.02)
        for rid, name in zip(ids, ("Hugo is fast.", "Jekyll is Ruby.", "Astro ships islands.")):
            runs.finish_with(RunId(rid), name)

    asyncio.create_task(finish_later())
    result = await service.handle("collect", {"ids": ids, "timeout_s": 5}, chat())
    assert result["ok"] and result["pending"] == 0
    assert [(r["run_id"], r["state"], r["answer"]) for r in result["results"]] == [
        (ids[0], "done", "Hugo is fast."), (ids[1], "done", "Jekyll is Ruby."),
        (ids[2], "done", "Astro ships islands.")]
    assert result["results"][0]["task"] == "Research hugo"


@pytest.mark.asyncio
async def test_collect_only_reads_own_children():
    service, runs, _ = make()
    mine = (await delegate(service, chat(), "Mine"))["run_id"]
    other = (await delegate(service, chat(session="session-other"), "Theirs"))["run_id"]
    outsider = runs.add(snapshot(RunSpec("Someone's run"))).id
    for ids in ([other], [mine, outsider], ["not-a-run"], []):
        result = await service.handle("collect", {"ids": ids}, chat())
        assert not result["ok"], ids


@pytest.mark.asyncio
async def test_collect_timeout_reports_states():
    service, runs, _ = make()
    working = (await delegate(service, chat(), "Slow"))["run_id"]
    waiting = (await delegate(service, chat(), "Needs approval"))["run_id"]
    failed = (await delegate(service, chat(), "Breaks"))["run_id"]
    runs.set_state(RunId(working), RunState.WORKING, step="Reading")
    runs.set_state(RunId(waiting), RunState.NEEDS_YOU, reason="Waiting for your approval")
    runs.set_state(RunId(failed), RunState.FAILED, error="Model error", ended_ms=5)
    runs.emit(RunId(failed), RunEventKind.FINISHED, outcome="failed", task_id="t")
    result = await service.handle("collect", {"ids": [working, waiting, failed],
                                              "timeout_s": 0.05}, chat())
    by_id = {r["run_id"]: r for r in result["results"]}
    assert by_id[working]["state"] == "working" and by_id[working]["answer"] == ""
    assert by_id[waiting]["state"] == "needs_you"
    assert by_id[waiting]["reason"] == "Waiting for your approval"
    assert by_id[failed]["state"] == "failed" and by_id[failed]["error"] == "Model error"
    assert result["pending"] == 2 and "still working" in result["note"]


@pytest.mark.asyncio
async def test_answers_are_capped_for_the_model():
    service, runs, _ = make(answer_chars=100, total_answer_chars=150)
    ids = [(await delegate(service, chat(), f"Part {i}"))["run_id"] for i in range(3)]
    for rid in ids:
        runs.finish_with(RunId(rid), "x" * 500)
    result = await service.handle("collect", {"ids": ids}, chat())
    assert all(len(r["answer"]) == 50 and r["answer_truncated"] for r in result["results"])


@pytest.mark.asyncio
async def test_audit_has_no_task_text():
    service, _, audit = make()
    await delegate(service, chat(), "Secret merger research")
    event, data = audit[0]
    assert event == "mission.delegate" and "Secret" not in json.dumps(data)
    assert data["lead"] == "chat" and data["task_digest"].startswith("sha256:")


@pytest.mark.asyncio
async def test_unknown_tool_is_an_error():
    service, _, _ = make()
    assert not (await service.handle("spawn", {}, chat()))["ok"]


@pytest.mark.asyncio
async def test_child_budget_never_exceeds_what_the_lead_has_left():
    service, runs, _ = make()
    lead = runs.add(snapshot(RunSpec("Lead", budget=RunBudget(max_tokens=10_000,
                                                              max_cost_usd=0.5)),
                             state=RunState.WORKING, tokens=4_000, cost_usd=0.2)).id
    # A requested budget can only tighten; it never drops or loosens a lead cap.
    await delegate(service, as_run(lead), "A", budget={"max_tokens": 1_000})
    assert runs.started[-1].budget == RunBudget(max_tokens=1_000, max_cost_usd=0.3)
    await delegate(service, as_run(lead), "B", budget={"max_tokens": 99_999,
                                                       "max_cost_usd": 5.0,
                                                       "max_seconds": 60})
    assert runs.started[-1].budget == RunBudget(max_tokens=6_000, max_seconds=60,
                                                max_cost_usd=0.3)
    runs.set_state(lead, RunState.WORKING, tokens=10_000)
    used_up = await delegate(service, as_run(lead), "C")
    assert not used_up["ok"] and "budget" in used_up["error"]


@pytest.mark.asyncio
async def test_stopping_the_lead_during_collect_leaves_children_running():
    service, runs, _ = make()
    ids = [(await delegate(service, chat(), f"Part {i}"))["run_id"] for i in range(2)]
    waiting = asyncio.create_task(service.handle("collect", {"ids": ids}, chat()))
    await asyncio.sleep(0.02)
    waiting.cancel()                                   # the owner stops the chat
    with pytest.raises(asyncio.CancelledError):
        await waiting
    assert runs.stopped == []                          # the agents keep working on the board
    await asyncio.sleep(0)
    assert not [t for t in asyncio.all_tasks()          # and no follower leaks
                if getattr(t.get_coro(), "__name__", "") == "_follow" and not t.done()]
    assert all(not runs.get(RunId(rid)).state.is_terminal for rid in ids)
    # Nothing is left following them: a later collect still works and sees their answers.
    for rid in ids:
        runs.finish_with(RunId(rid), f"answer {rid[-4:]}")
    later = await service.handle("collect", {"ids": ids, "timeout_s": 5}, chat())
    assert [r["answer"] for r in later["results"]] == [f"answer {rid[-4:]}" for rid in ids]


@pytest.mark.asyncio
async def test_siblings_spend_counts_against_the_lead():
    service, runs, _ = make()
    lead = runs.add(snapshot(RunSpec("Lead", budget=RunBudget(max_tokens=10_000,
                                                              max_cost_usd=0.5)),
                             state=RunState.WORKING, tokens=2_000, cost_usd=0.1)).id
    first = (await delegate(service, as_run(lead), "A"))["run_id"]
    assert runs.started[-1].budget == RunBudget(max_tokens=8_000, max_cost_usd=0.4)
    runs.set_state(RunId(first), RunState.WORKING, tokens=5_000, cost_usd=0.3)
    await delegate(service, as_run(lead), "B")
    # What A already spent comes off what the lead has left: 10k - 2k - 5k, $0.5 - 0.1 - 0.3.
    assert runs.started[-1].budget == RunBudget(max_tokens=3_000, max_cost_usd=0.1)
    runs.set_state(RunId(first), RunState.DONE, tokens=8_000, cost_usd=0.3, ended_ms=9)
    refused = await delegate(service, as_run(lead), "C")
    assert not refused["ok"] and "budget is used up" in refused["error"]


@pytest.mark.asyncio
async def test_chat_agents_run_in_the_chats_own_workspace():
    """A project chat's agents run bound to that project, so its access mode (Read Only,
    Edit, Full) applies to them exactly as to the chat, never "general"'s."""
    service, runs, _ = make()
    await delegate(service, chat(workspace="proj-hugo"), "Research hugo")
    assert runs.started[-1].workspace_id == "proj-hugo"
    await delegate(service, chat(), "Research jekyll")
    assert runs.started[-1].workspace_id == "general"


@pytest.mark.asyncio
async def test_an_unbound_chat_cannot_start_agents():
    """Without a workspace a prompt never borrows a workspace's looser mode; an agent is
    always bound to one, so it could get more than its lead. The app always sends one."""
    service, runs, _ = make()
    refused = await delegate(service, chat(workspace=None), "Research hugo")
    assert not refused["ok"] and "workspace" in refused["error"] and runs.started == []
