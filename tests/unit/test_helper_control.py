"""Session 3: the owner and the lead coordinate a chat's helpers.

The lead's `stop_agent` stops one of its OWN helpers with a reason (refused for any other run),
`agent_status` reads its own helpers' state, step and spend, and the owner's "Continue without the
rest" ends a waiting `collect` early: finished answers come back, the others are stopped and
marked cut short. Every stop is audited with who did it, the reason by digest and length only.
"""

from __future__ import annotations

import asyncio
import json

import pytest

from agent_host.contracts.types.mission import HelperCaps
from agent_host.contracts.types.runs import RunEventKind, RunId, RunSpec, RunState
from agent_host.core.orchestration.delegation import (
    DELEGATION_TOOLS, STOPPED_BY_LEAD, STOPPED_TO_CONTINUE, STOPPED_WITH_CHAT, DelegationService,
)
from tests.unit.mission_fakes import Clock, FakeRuns, eventually, snapshot
from tests.unit.test_helper_caps import chat, delegate, run_id_of

OTHER = "run-" + "f" * 32


def make():
    runs, audits = FakeRuns(), []
    service = DelegationService(runs, run_id_of=run_id_of, spend=None, clock=Clock(),
                                audit=lambda event, data: audits.append((event, data)),
                                caps=lambda: HelperCaps(0.50, 2.00))
    return service, runs, audits


async def helpers(service, runs, caller, n: int) -> list[RunId]:
    ids = [RunId((await delegate(service, caller, f"Part {i}"))["run_id"]) for i in range(n)]
    for run_id in ids:
        runs.set_state(run_id, RunState.WORKING, step="Searching", step_index=3)
    return ids


def test_the_coordination_tools_are_delegation_tools():
    assert {"stop_agent", "agent_status"} <= DELEGATION_TOOLS


@pytest.mark.asyncio
async def test_the_lead_stops_its_own_helper_with_a_reason():
    service, runs, audits = make()
    a, b = await helpers(service, runs, chat(), 2)
    reason = "It keeps repeating the same search"
    result = await service.handle("stop_agent", {"id": a, "reason": reason}, chat())
    assert result["ok"] and result["state"] == "stopped"
    assert runs.stop_reasons == {a: STOPPED_BY_LEAD} and runs.get(b).state is RunState.WORKING
    stop, = [data for event, data in audits if event == "mission.helper_stop"]
    assert stop == {"by": "lead", "lead": "chat", "run_id": a, "reason_chars": len(reason),
                    "reason_digest": stop["reason_digest"]}
    assert stop["reason_digest"].startswith("sha256:")
    assert "repeating" not in json.dumps(audits)          # ids, enums and digests only
    again = await service.handle("stop_agent", {"id": a, "reason": "again"}, chat())
    assert again["ok"] and again["state"] == "stopped" and "already" in again["note"]
    assert list(runs.stop_reasons) == [a]                 # an ended helper isn't stopped twice


@pytest.mark.asyncio
async def test_cancel_and_status_reach_only_my_own_helpers():
    service, runs, _ = make()
    mine, = await helpers(service, runs, chat(), 1)
    from agent_host.core.orchestration.delegation import DelegationCaller
    from agent_host.contracts.types.domain import ExecutionMode
    other_chat = DelegationCaller(request_id="req-9", session_id="session-2", client="app",
                                  mode=ExecutionMode.DIRECT, workspace_id="general")
    theirs, = await helpers(service, runs, other_chat, 1)
    for target in (theirs, OTHER, "not-a-run", mine + ".2"):
        refused = await service.handle("stop_agent", {"id": target, "reason": "x"}, chat())
        assert not refused["ok"] and "only stops agents you started" in refused["error"]
    assert runs.stop_reasons == {}
    refused = await service.handle("agent_status", {"ids": [theirs]}, chat())
    assert not refused["ok"]
    assert not (await service.handle("stop_agent", {"id": mine, "reason": ""}, chat()))["ok"]
    assert not (await service.handle("stop_agent", {"id": mine, "reason": "x" * 301}, chat()))["ok"]


@pytest.mark.asyncio
async def test_status_reports_state_step_and_spend():
    service, runs, _ = make()
    a, b = await helpers(service, runs, chat(), 2)
    runs.set_state(a, RunState.WORKING, step="Reading 10-Q", step_index=18, tokens=9_000,
                   cost_usd=0.21, started_ms=0)
    runs.finish(b, cost_usd=0.04)
    result = await service.handle("agent_status", {}, chat())
    assert result["ok"]
    first, second = result["agents"]
    assert first == {"run_id": a, "task": "Part 0", "state": "working", "step": "Reading 10-Q",
                     "steps": 19, "tokens": 9_000, "cost_usd": 0.21, "cap_usd": 0.5,
                     "approvals_waiting": 0, "elapsed_s": first["elapsed_s"]}
    assert second["state"] == "done" and second["cost_usd"] == 0.04
    only, = (await service.handle("agent_status", {"ids": [b]}, chat()))["agents"]
    assert only["run_id"] == b


@pytest.mark.asyncio
async def test_the_owner_continues_without_the_rest():
    service, runs, audits = make()
    a, b = await helpers(service, runs, chat(), 2)
    collect = asyncio.ensure_future(
        service.handle("collect", {"ids": [a, b], "timeout_s": 600}, chat()))
    runs.finish_with(a, "A's answer")
    await eventually(lambda: service.waiting_collects() == 1, what="collect waiting")
    assert await service.continue_without([a, b]) == 1    # one helper still working, stopped
    result = await asyncio.wait_for(collect, 10)
    done, cut = result["results"]
    assert done["state"] == "done" and done["answer"] == "A's answer"
    assert cut["state"] == "stopped" and cut["cut_short"] == "owner"
    assert result["pending"] == 0 and "went on without" in result["note"]
    assert runs.stop_reasons == {b: STOPPED_TO_CONTINUE}
    stop, = [data for event, data in audits if event == "mission.helper_stop"]
    assert stop == {"by": "owner", "lead": "chat", "run_id": b, "reason": "continue_without"}
    assert await service.continue_without([a, b]) is None  # nothing is waiting any more
    assert await service.continue_without([OTHER]) is None


@pytest.mark.asyncio
async def test_the_owner_rpc_continues_a_waiting_collect():
    from types import SimpleNamespace

    from agent_host.core.mission.spend import SpendLedger
    from agent_host.core.use_cases.mission_handlers import MissionUseCases
    from tests.unit.test_mission_handlers import Client

    service, runs, _ = make()
    a, b = await helpers(service, runs, chat(), 2)

    class Store:
        def load(self):
            return None

        def save(self, *_):
            pass

    uc = MissionUseCases(spend=SpendLedger(Store(), Clock()), owner_auth=None, audit=None,
                         clock=Clock(), delegation=service)
    rpc = uc.handlers()["mission.helpers_continue"]

    async def call(**params):
        client = Client()
        await rpc(SimpleNamespace(id="req-1", method="mission.helpers_continue", params=params),
                  client)
        return client

    assert (await call(ids=["nope"])).reason() == "invalid_params"
    assert (await call(ids=[])).reason() == "invalid_params"
    assert (await call(ids=[a, b])).reason() == "not_found"     # no collect is waiting
    collect = asyncio.ensure_future(
        service.handle("collect", {"ids": [a, b], "timeout_s": 600}, chat()))
    await eventually(lambda: service.waiting_collects() == 1, what="collect waiting")
    assert (await call(ids=[a, b])).content() == {"stopped": 2}
    result = await asyncio.wait_for(collect, 10)
    assert [r["cut_short"] for r in result["results"]] == ["owner", "owner"]

    stop = uc.handlers()["mission.helpers_stop"]

    async def stop_call(**params):
        client = Client()
        await stop(SimpleNamespace(id="req-2", method="mission.helpers_stop", params=params),
                   client)
        return client

    c, = await helpers(service, runs, chat(), 1)
    assert (await stop_call(ids=[c], with_chat="yes")).reason() == "invalid_params"
    assert (await stop_call(ids=[c], with_chat=True)).content() == {"stopped": 1}
    assert runs.stop_reasons[c] == STOPPED_WITH_CHAT
    assert (await stop_call(ids=[OTHER])).reason() == "not_found"   # no helper among them


@pytest.mark.asyncio
async def test_the_owner_stops_helpers_audited_and_only_helpers():
    service, runs, audits = make()
    a, b = await helpers(service, runs, chat(), 2)
    runs.finish(b)
    stranger = runs.add(snapshot(RunSpec("Mine"), run_id=RunId(OTHER),
                                 state=RunState.WORKING)).id
    assert await service.stop_helpers([a, b, stranger]) == 1     # b had ended; not a helper
    assert runs.stop_reasons == {a: "Stopped by you"}
    assert runs.get(stranger).state is RunState.WORKING          # only agents a lead started
    stop, = [data for event, data in audits if event == "mission.helper_stop"]
    assert stop == {"by": "owner", "lead": "chat", "run_id": a, "reason": "owner_stop"}
    c, = await helpers(service, runs, chat(), 1)
    assert await service.stop_helpers([c], with_chat=True) == 1
    assert runs.stop_reasons[c] == STOPPED_WITH_CHAT
    assert audits[-1][1]["reason"] == "chat_stopped"


@pytest.mark.asyncio
async def test_a_helper_the_owner_stops_comes_back_and_collect_returns_the_others():
    service, runs, _ = make()
    a, b = await helpers(service, runs, chat(), 2)
    collect = asyncio.ensure_future(
        service.handle("collect", {"ids": [a, b], "timeout_s": 600}, chat()))
    await runs.stop(b)                                    # the owner's Stop (run.stop)
    runs.emit(b, RunEventKind.FINISHED, outcome="stopped", task_id="task-1")
    runs.finish_with(a, "A's answer")
    result = await asyncio.wait_for(collect, 10)
    assert [r["state"] for r in result["results"]] == ["done", "stopped"]
    assert result["results"][1]["reason"] == "Stopped by you"
