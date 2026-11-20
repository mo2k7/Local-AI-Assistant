"""Session 3: composition wires the spend cap always and the run services with a run manager."""

import json

import pytest

from agent_host.composition import build_mission_control, build_spend_ledger
from agent_host.contracts.types.errors import SpendLimitReachedError
from agent_host.contracts.types.ipc_messages import BROADCAST_DOMAINS
from agent_host.contracts.types.runs import RunEventKind, RunSpec, RunState
from agent_host.contracts.types.usage import (
    ModelCallUsage, check_model_call, report_model_usage,
)
from tests.unit.mission_fakes import Clock, FakeRuns, eventually, snapshot

SPEND = {"spend.status", "spend.set_limit", "spend.helper_caps", "spend.set_helper_caps"}
ALL = SPEND | {"mission.snapshot", "mission.helpers_continue", "mission.helpers_stop",
               "mission.agent_messages",
               "layout.get", "layout.pin", "layout.unpin", "layout.undo",
               "layout.set", "run.compare", "run.report", "bestof.start", "bestof.get",
               "bestof.list", "bestof.choose", "bestof.cancel", "bestof.compare",
               "bestof.report", "bestof.diff", "bestof.estimate"}


class Server:
    def __init__(self):
        self.handlers, self.broadcasts = {}, []

    def register_handler(self, name, handler):
        self.handlers[name] = handler

    def enqueue_broadcast(self, message: bytes) -> None:
        self.broadcasts.append(json.loads(message))


class Bridge:
    def __init__(self):
        self.lifecycle = []

    async def broadcast_lifecycle(self, domain, action, payload):
        assert domain in BROADCAST_DOMAINS
        self.lifecycle.append((domain, action, payload))
        return len(self.lifecycle)


class Audit:
    def log_event(self, event, data):
        pass


def build(tmp_path, runs=None):
    clock, server, bridge = Clock(), Server(), Bridge()
    spend = build_spend_ledger(tmp_path / "mission", clock)
    services = build_mission_control(
        spend=spend, state_dir=tmp_path / "mission", server=server, ipc_bridge=bridge,
        audit_logger=Audit(), gemini_client=None, clock=clock, owner_auth=None,
        run_manager=runs)
    services.register(server)
    return services, server, bridge


def test_mission_is_a_broadcast_domain():
    assert "mission" in BROADCAST_DOMAINS


def test_composition_registers_spend_without_run_manager(tmp_path):
    services, server, _ = build(tmp_path)
    assert set(server.handlers) == SPEND
    assert services.layouts is None and services.best_of is None


def test_composition_registers_everything_with_run_manager(tmp_path):
    services, server, _ = build(tmp_path, FakeRuns())
    assert set(server.handlers) == ALL


@pytest.mark.asyncio
async def test_start_installs_guard_and_observer_and_stop_removes_them(tmp_path):
    services, _, _ = build(tmp_path)
    await services.start()
    try:
        services.spend.set_limit(0.5)
        report_model_usage(ModelCallUsage("gemini-2.5-pro", 1_000_000, 0, 0))
        assert services.spend.status().blocked
        with pytest.raises(SpendLimitReachedError):
            check_model_call()
    finally:
        await services.stop()
    check_model_call()                          # guard removed
    before = services.spend.status().spent_usd
    report_model_usage(ModelCallUsage("gemini-2.5-pro", 1_000_000, 0, 0))
    assert services.spend.status().spent_usd == before   # observer removed
    assert (tmp_path / "mission" / "spend.json").exists()


@pytest.mark.asyncio
async def test_a_run_restored_stopped_is_indexed_at_start(tmp_path):
    """Session 7's restore brings a run that was working at quit back STOPPED, with no FINISHED
    event, and never restores it again: start indexes it, so its report outlives the next
    restart."""
    from tests.unit.memory_arch.test_run_durability import (
        RUN, _history, _manager_with, _state,
    )

    manager, durable = _manager_with(tmp_path)
    durable.on_checkpoint(_state(1, _history()))
    durable.flush_now()
    assert list(manager.restore(durable.restorable())) == [RUN]
    services, _, _ = build(tmp_path, manager)
    await services.start()
    await services.stop()
    index = tmp_path / "mission" / "runs.json"
    assert index.exists(), "the restored run was never indexed"
    entries = json.loads(index.read_text())["runs"]
    assert [(e["run_id"], e["state"], e["session_id"]) for e in entries] == [
        (RUN, "stopped", "chat-7")]


@pytest.mark.asyncio
async def test_pump_feeds_facts_layouts_and_mission(tmp_path):
    runs = FakeRuns()
    services, server, bridge = build(tmp_path, runs)
    rid = runs.add(snapshot(RunSpec("Plot the CSV"), state=RunState.WORKING)).id
    await services.start()
    try:
        runs.emit(rid, RunEventKind.TEXT, delta="Average is 4.2")
        runs.emit(rid, RunEventKind.TOOL, name="shell", status="executing", summary="ls")
        await eventually(lambda: bool(services.facts.get(rid) and bridge.lifecycle),
                         what="facts and mission.changed")
    finally:
        await services.stop()
    assert services.facts.get(rid).answer == "Average is 4.2"
    layout, = [b for b in server.broadcasts if b["system"]["action"] == "layout"]
    assert layout["id"] == rid and layout["system"]["domain"] == "run"
    assert layout["system"]["payload"]["intent"] == "data"
    assert bridge.lifecycle[0][:2] == ("mission", "changed")


@pytest.mark.asyncio
async def test_layout_falls_back_to_the_bridge_without_enqueue_broadcast(tmp_path):
    class PlainServer:
        def __init__(self):
            self.handlers = {}

        def register_handler(self, name, handler):
            self.handlers[name] = handler

    class SystemBridge(Bridge):
        def __init__(self):
            super().__init__()
            self.system = []

        async def broadcast_system_message(self, message):
            self.system.append(json.loads(message.to_json()))

    runs, bridge, clock = FakeRuns(), SystemBridge(), Clock()
    spend = build_spend_ledger(tmp_path / "mission", clock)
    services = build_mission_control(
        spend=spend, state_dir=tmp_path / "mission", server=PlainServer(), ipc_bridge=bridge,
        audit_logger=Audit(), gemini_client=None, clock=clock, owner_auth=None,
        run_manager=runs)
    rid = runs.add(snapshot(RunSpec("Plot the CSV"), state=RunState.WORKING)).id
    await services.layouts.on_event(runs.event(rid, RunEventKind.STATUS, text="go"))
    layout, = bridge.system
    assert layout["id"] == rid and layout["system"]["action"] == "layout"


@pytest.mark.asyncio
async def test_helper_caps_load_at_start_reach_delegation_and_stop_closes_watchers(tmp_path):
    from agent_host.contracts.types.domain import ExecutionMode
    from agent_host.core.orchestration.delegation import DelegationCaller

    (tmp_path / "mission").mkdir()
    (tmp_path / "mission" / "helper_caps.json").write_text(json.dumps(
        {"version": 1, "per_helper_usd": 0.3, "per_request_usd": 1.0}))
    runs = FakeRuns()
    services, server, _ = build(tmp_path, runs)
    await services.start()
    try:
        caller = DelegationCaller(request_id="req-1", session_id="session-1", client="app",
                                  mode=ExecutionMode.DIRECT, workspace_id="general")
        result = await services.delegation.handle("delegate", {"task": "Research"}, caller)
        assert result["cap_usd"] == 0.3 and runs.started[-1].budget.max_cost_usd == 0.3
        assert len(services.delegation._watchers) == 1
    finally:
        await services.stop()
    assert services.delegation._watchers == set()


@pytest.mark.asyncio
async def test_helper_caps_without_a_run_manager_are_still_editable(tmp_path):
    services, server, _ = build(tmp_path)
    await services.start()
    try:
        sent = []

        class Client:
            address = "local-owner"

            async def send(self, data):
                sent.append(json.loads(data))

        from types import SimpleNamespace
        await server.handlers["spend.set_helper_caps"](SimpleNamespace(
            id="r", method="spend.set_helper_caps",
            params={"per_helper_usd": 0.2, "per_request_usd": 1.5}), Client())
        assert json.loads(sent[-1]["result"]["content"]) == {"per_helper_usd": 0.2,
                                                               "per_request_usd": 1.5}
    finally:
        await services.stop()
    stored = json.loads((tmp_path / "mission" / "helper_caps.json").read_text())
    assert stored == {"version": 1, "per_helper_usd": 0.2, "per_request_usd": 1.5}


def _build_with_plugins(tmp_path, plugins):
    clock, server, bridge = Clock(), Server(), Bridge()
    spend = build_spend_ledger(tmp_path / "mission", clock)
    services = build_mission_control(
        spend=spend, state_dir=tmp_path / "mission", server=server, ipc_bridge=bridge,
        audit_logger=Audit(), gemini_client=None, clock=clock, owner_auth=None,
        run_manager=FakeRuns(), plugins=plugins)
    services.register(server)
    return services, server, bridge


@pytest.mark.asyncio
async def test_edit_variants_need_the_shell_plugin_found_when_used(tmp_path, monkeypatch):
    from agent_host.contracts.types.runs import RunSpec as Spec

    plugins: dict = {}
    services, server, bridge = _build_with_plugins(tmp_path, plugins)
    with pytest.raises(ValueError, match="edits_unavailable"):
        await services.best_of.start(Spec("Fix it"), 2, edits=True)

    class Access:
        def mode_for(self, workspace_id):
            from agent_host.contracts.types.agent_environment import AccessMode
            return AccessMode.READ_ONLY

    class Shell:                                   # registered after composition, like main
        def _registry(self):
            return None

    class Files:                                   # holds the access store (composition 253)
        access = Access()

    plugins["shell"], plugins["files"] = Shell(), Files()
    with pytest.raises(ValueError, match="read_only"):
        await services.best_of.start(Spec("Fix it"), 2, edits=True)
    monkeypatch.setenv("AI_AGENT_VM_EDIT", "0")    # the launch flag keeps edits on the host
    with pytest.raises(ValueError, match="edits_unavailable"):
        await services.best_of.start(Spec("Fix it"), 2, edits=True)


@pytest.mark.asyncio
async def test_discarded_copies_are_announced_with_ids_only(tmp_path):
    services, server, bridge = _build_with_plugins(tmp_path, {})
    await services.best_of._on_discarded("bestof-" + "1" * 32, ("held-run-a", "held-run-b"))
    assert bridge.lifecycle == [("mission", "bestof_discarded", {
        "group_id": "bestof-" + "1" * 32, "workspace_ids": ["held-run-a", "held-run-b"]})]
