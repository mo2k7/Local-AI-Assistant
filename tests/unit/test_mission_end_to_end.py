"""Session 3 end to end on Session 1's real RunManager with a scripted executor (a fake LLM).

The services are wired exactly as main.py wires them: the spend ledger is the run manager's
spend gate, and build_mission_control gets the run manager. Requests go through the
registered IPC handlers.
"""

from __future__ import annotations

import asyncio
import json
from types import SimpleNamespace
from typing import Any

import pytest

from agent_host.composition import build_mission_control, build_spend_ledger
from agent_host.contracts.types.domain import ExecutionMode
from agent_host.contracts.types.runs import RunEvent, RunEventKind, RunId, RunState
from agent_host.contracts.types.usage import ModelCallUsage, report_model_usage
from agent_host.core.runs.executor import RunOutcome
from agent_host.core.runs.run_manager import RunHandle, RunManager
from agent_host.core.tool_scheduler import ConcurrencyGovernor, GovernorConfig
from tests.unit.mission_fakes import Clock


class Server:
    def __init__(self) -> None:
        self.handlers: dict[str, Any] = {}
        self.broadcasts: list[dict[str, Any]] = []

    def register_handler(self, name: str, handler: Any) -> None:
        self.handlers[name] = handler

    def enqueue_broadcast(self, message: bytes) -> None:
        self.broadcasts.append(json.loads(message))


class Bridge:
    def __init__(self) -> None:
        self.lifecycle: list[tuple[str, str, dict[str, Any]]] = []

    async def broadcast_lifecycle(self, domain: str, action: str, payload: dict[str, Any]) -> int:
        self.lifecycle.append((domain, action, payload))
        return len(self.lifecycle)


class Audit:
    def __init__(self) -> None:
        self.events: list[tuple[str, dict[str, Any]]] = []

    def log_event(self, event: str, data: dict[str, Any]) -> None:
        self.events.append((event, data))


class Client:
    address = "local-owner"

    def __init__(self) -> None:
        self.sent: list[dict[str, Any]] = []

    async def send(self, data: bytes) -> None:
        self.sent.append(json.loads(data))


class ScriptedExecutor:
    """A fake LLM: each run does one tool call and one model call, then answers."""

    def __init__(self) -> None:
        self.modes: dict[str, ExecutionMode] = {}
        self.tasks: dict[str, asyncio.Task[RunOutcome]] = {}

    async def execute(self, run: RunHandle) -> RunOutcome:
        task = asyncio.ensure_future(self._body(run))
        self.tasks[run.run_id] = task
        try:
            return await task
        except asyncio.CancelledError:
            return RunOutcome(RunState.STOPPED, reason="Stopped by you")

    async def _body(self, run: RunHandle) -> RunOutcome:
        spec = run.spec
        self.modes[run.run_id] = spec.mode
        tool = "browse_web" if "prices" in spec.task else "shell"
        for _ in range(2):
            run.emit(RunEventKind.TOOL, {"name": tool, "status": "executing",
                                         "summary": "git diff --stat"})
            run.emit(RunEventKind.TOOL, {"name": tool, "status": "success", "summary": "ok"})
        await run.control.before_model_call(step=1, history=[])
        letter = spec.task.split("variant ")[1][0] if "variant " in spec.task else "X"
        run.emit(RunEventKind.TEXT, {"delta": f"Answer {letter}: retry the request."})
        run.record_usage_counts("gemini-3-flash", 1_000, 200, 0)
        return RunOutcome(RunState.DONE, sentence="Done.")

    async def stop(self, run: RunHandle) -> None:
        if task := self.tasks.get(run.run_id):
            task.cancel()


async def _audit(name: str, data: dict[str, Any]) -> None:
    return None


async def build(tmp_path):
    clock, server, bridge, audit = Clock(), Server(), Bridge(), Audit()
    spend = build_spend_ledger(tmp_path / "mission", clock)
    executor = ScriptedExecutor()
    manager = RunManager(executor=executor,
                         governor=ConcurrencyGovernor(GovernorConfig(baseline=6, floor=1,
                                                                     ceiling=6)),
                         clock=clock, audit=_audit, spend_gate=spend)
    services = build_mission_control(
        spend=spend, state_dir=tmp_path / "mission", server=server, ipc_bridge=bridge,
        audit_logger=audit, gemini_client=None, clock=clock, owner_auth=None,
        run_manager=manager)
    services.register(server)
    await services.start()
    return SimpleNamespace(server=server, bridge=bridge, audit=audit, spend=spend,
                           executor=executor, manager=manager, services=services)


async def call(env, method: str, **params: Any) -> dict[str, Any]:
    client = Client()
    await env.server.handlers[method](SimpleNamespace(id="req", method=method, params=params),
                                      client)
    reply = client.sent[-1]
    if reply.get("type") == "error":
        return {"error": reply["error"]}
    return json.loads(reply["result"]["content"])


async def settle(manager: RunManager, run_id: RunId, *states: RunState) -> None:
    for _ in range(600):
        if manager.get(run_id).state in states:
            return
        await asyncio.sleep(0.005)
    raise AssertionError(f"{run_id} stayed {manager.get(run_id).state}")


async def until(predicate, what: str) -> None:
    for _ in range(600):
        if predicate():
            return
        await asyncio.sleep(0.005)
    raise AssertionError(what)


@pytest.mark.asyncio
async def test_best_of_n_end_to_end_on_the_real_run_manager(tmp_path):
    env = await build(tmp_path)
    try:
        group = await call(env, "bestof.start", task="Fix the flaky test", n=3,
                           workspace_id="general")
        ids = [v["run_id"] for v in group["variants"]]
        assert [v["label"] for v in group["variants"]] == [
            "A · Direct", "B · Thorough", "C · Cautious"]
        for rid in ids:
            await settle(env.manager, rid, RunState.DONE)
        # Variants ran write-free: the executor saw Plan mode for every one of them.
        assert [env.executor.modes[rid] for rid in ids] == [ExecutionMode.PLAN] * 3
        await until(lambda: all(env.services.facts.get(r) and env.services.facts.get(r).answer
                                for r in ids), "facts never saw the answers")

        compared = await call(env, "bestof.compare", group_id=group["group_id"])
        first = compared["comparisons"][0]
        assert first["a"]["answer"] == "Answer A: retry the request."
        assert first["b"]["answer"] == "Answer B: retry the request."
        assert first["a"]["tokens"] == 1_200 and first["a"]["cost_usd"] > 0

        snapshot = await call(env, "mission.snapshot")
        assert snapshot["totals"]["ended"] == 3 and snapshot["ended_total"] == 3
        labels = {row["variant"] for row in snapshot["ended"]}
        assert labels == {"A · Direct", "B · Thorough", "C · Cautious"}
        assert all(row["group_id"] == group["group_id"] for row in snapshot["ended"])
        assert all(row["intent"] == "code" for row in snapshot["ended"])

        chosen = await call(env, "bestof.choose", group_id=group["group_id"], run_id=ids[1])
        assert chosen["state"] == "chosen" and chosen["chosen_run_id"] == ids[1]
        follow_up = RunId(chosen["follow_up_run_id"])
        await settle(env.manager, follow_up, RunState.DONE)
        spec = env.manager.get(follow_up).spec
        assert spec.mode is ExecutionMode.DIRECT                    # the owner's mode
        assert spec.task.startswith("Carry out this task using the approach from variant B")
        assert "Answer B: retry the request." in spec.task
        assert env.executor.modes[follow_up] is ExecutionMode.DIRECT

        report = await call(env, "run.report", run_id=ids[1])
        assert "Answer B: retry the request." in report["markdown"]
        assert "| Tokens | 1,200 |" in report["markdown"]
        events = [name for name, _ in env.audit.events]
        assert events == ["mission.bestof_start", "mission.bestof_choose"]
    finally:
        await env.services.stop()


@pytest.mark.asyncio
async def test_daily_cap_parks_a_working_run_until_the_limit_is_raised(tmp_path):
    env = await build(tmp_path)
    seen: list[RunEvent] = []

    async def watch() -> None:
        async for event in env.manager.watch_all():
            seen.append(event)

    watcher = asyncio.create_task(watch())
    try:
        assert (await call(env, "spend.set_limit", limit_usd=1.0))["limit_usd"] == 1.0
        report_model_usage(ModelCallUsage("gemini-2.5-pro", 1_000_000, 0, 0))   # $2.50
        assert (await call(env, "spend.status"))["blocked"] is True

        refused = await call(env, "bestof.start", task="Fix the flaky test", n=2)
        assert refused["error"]["data"]["reason"] == "spend_limit_reached"

        from agent_host.contracts.types.runs import RunSpec
        rid = await env.manager.start(RunSpec("Fix the flaky test"))
        await settle(env.manager, rid, RunState.NEEDS_YOU)
        assert env.manager.get(rid).reason == "Daily limit reached"

        # Raising the limit needs owner authentication, then Continue resumes the run.
        assert (await call(env, "spend.set_limit", limit_usd=10.0))["error"]["data"][
            "reason"] == "owner_auth_required"
        raised = await call(env, "spend.set_limit", limit_usd=10.0, owner_authenticated=True)
        assert raised["blocked"] is False
        await until(lambda: any(e.id == rid and e.kind is RunEventKind.QUESTION for e in seen),
                    "no Daily limit question")
        question = next(e for e in seen if e.id == rid and e.kind is RunEventKind.QUESTION)
        assert question.payload["text"] == "Daily limit reached."
        await env.manager.answer(rid, question.payload["question_id"], "Continue")
        await settle(env.manager, rid, RunState.DONE)
    finally:
        watcher.cancel()
        await asyncio.gather(watcher, return_exceptions=True)
        await env.services.stop()


@pytest.mark.asyncio
async def test_layout_follows_the_real_run_events(tmp_path):
    env = await build(tmp_path)
    try:
        from agent_host.contracts.types.runs import RunSpec
        rid = await env.manager.start(RunSpec("Compare M4 laptop prices"))
        await settle(env.manager, rid, RunState.DONE)

        def layouts() -> list[dict[str, Any]]:
            return [b["system"]["payload"] for b in env.server.broadcasts
                    if b["system"]["action"] == "layout" and b["id"] == rid]

        await until(lambda: len(layouts()) >= 2, "the layout never switched")
        first, last = layouts()[0], layouts()[-1]
        # One weak keyword ("compare") can't decide: the run opens in chat, and its two
        # browse_web calls (two consecutive votes) switch it to research.
        assert (first["intent"], first["reason"], first["layout_seq"]) == ("chat", "default", 1)
        assert (last["intent"], last["reason"], last["layout_seq"]) == (
            "research", "classified", 2)
        assert [p["kind"] for p in last["panels"]] == ["timeline", "sources", "notes"]
        got = await call(env, "layout.get", run_id=rid)
        assert got["intent"] == "research"
        assert got["panels"][0] == {"id": f"{rid}.timeline", "kind": "timeline",
                                    "role": "primary"}
        await until(lambda: any(a == "changed" for _, a, _ in env.bridge.lifecycle),
                    "no mission.changed")
    finally:
        await env.services.stop()
