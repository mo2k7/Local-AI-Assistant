"""Session 3: UI-only IPC for mission control, spend, layouts, reports, compare, best-of-N."""

import json
from types import SimpleNamespace

import pytest

from agent_host.contracts.ports.owner_auth import OwnerAuthResult
from agent_host.contracts.ports.spend import SpendState
from agent_host.contracts.types.errors import AdapterError
from agent_host.contracts.types.mission import LandResult
from agent_host.contracts.types.runs import RunEventKind, RunSpec, RunState
from agent_host.core.mission.facts import RunFactsBook
from agent_host.core.mission.service import MissionControl
from agent_host.core.mission.spend import SpendLedger
from agent_host.core.orchestration.best_of_n import BestOfN
from agent_host.core.use_cases.mission_handlers import MissionUseCases
from agent_host.core.workspace.service import LayoutService
from tests.unit.mission_fakes import Clock, FakeRuns, snapshot


class Client:
    address = "local-owner"

    def __init__(self):
        self.sent = []

    async def send(self, data: bytes) -> None:
        self.sent.append(json.loads(data))

    def last(self):
        return self.sent[-1]

    def content(self):
        return json.loads(self.last()["result"]["content"])

    def reason(self):
        return self.last()["error"]["data"]["reason"]


class Store:
    def __init__(self, limit=None, fail=False):
        self.state, self.fail = SpendState("2026-10-26", 0.0, False, limit), fail

    def load(self):
        return self.state

    def save(self, state):
        if self.fail:
            raise AdapterError("disk full")
        self.state = state

    def quarantine(self):
        pass


class Audit:
    def __init__(self, fail=False):
        self.fail, self.events = fail, []

    def log_event(self, event, data):
        if self.fail:
            raise OSError("audit down")
        self.events.append((event, data))


class Verifier:
    mode = "asserted"

    def verify(self, method, params, claim):
        ok = claim.asserted is True
        return OwnerAuthResult("verified" if ok else "absent", "asserted")


class Memory:
    def recall(self, workspace_id):
        return None

    def remember(self, workspace_id, intent):
        pass


class Lander:
    async def land(self, group, original, winner, answer, *, client=None):
        return LandResult("follow_up", winner.id)


async def _publish(layout):
    return None


async def _broadcast(domain, action, payload):
    return 1


def build(*, limit=None, store_fail=False, audit_fail=False):
    clock, runs, audit = Clock(), FakeRuns(), Audit(audit_fail)
    ledger = SpendLedger(Store(limit, store_fail), clock, local_day=lambda ms: "2026-10-26")
    ledger.load()
    facts = RunFactsBook()
    layouts = LayoutService(runs, Memory(), None, _publish, clock=clock)
    best_of = BestOfN(runs, ledger, Lander(), facts, clock)
    mission = MissionControl(runs, ledger, clock, broadcast=_broadcast, layouts=layouts,
                             groups=best_of)
    uc = MissionUseCases(spend=ledger, owner_auth=Verifier(), audit=audit, clock=clock,
                         runs=runs, layouts=layouts, mission=mission, facts=facts,
                         best_of=best_of)
    return SimpleNamespace(uc=uc, runs=runs, ledger=ledger, audit=audit, facts=facts,
                           handlers=uc.handlers())


async def call(env, method, **params):
    client = Client()
    await env.handlers[method](SimpleNamespace(id="req-1", method=method, params=params), client)
    return client


def test_handler_names():
    assert set(build().handlers) == {
        "spend.status", "spend.set_limit", "mission.snapshot", "layout.get", "layout.pin",
        "layout.unpin", "layout.undo", "layout.set", "run.compare", "run.report",
        "bestof.start", "bestof.get", "bestof.list", "bestof.choose", "bestof.cancel",
        "bestof.compare", "bestof.report", "bestof.diff", "bestof.estimate"}


def test_without_runs_only_spend_is_registered():
    ledger = build().ledger
    uc = MissionUseCases(spend=ledger, owner_auth=Verifier(), audit=Audit(), clock=Clock())
    assert set(uc.handlers()) == {"spend.status", "spend.set_limit"}


@pytest.mark.asyncio
async def test_spend_status():
    client = await call(build(), "spend.status")
    assert client.content()["limit_usd"] is None and client.content()["blocked"] is False


@pytest.mark.asyncio
async def test_lowering_limit_needs_no_owner_auth():
    env = build(limit=5.0)
    client = await call(env, "spend.set_limit", limit_usd=2.0)
    assert client.content()["limit_usd"] == 2.0
    event, data = env.audit.events[0]
    assert event == "mission.spend_limit"
    assert data["from"] == 5.0 and data["to"] == 2.0 and data["loosening"] is False


@pytest.mark.asyncio
async def test_raising_limit_without_owner_auth_refused():
    env = build(limit=1.0)
    client = await call(env, "spend.set_limit", limit_usd=10.0)
    assert client.reason() == "owner_auth_required"
    assert env.ledger.status().limit_usd == 1.0 and env.audit.events == []
    client = await call(env, "spend.set_limit", limit_usd=10.0, owner_authenticated=True)
    assert client.content()["limit_usd"] == 10.0
    assert env.audit.events[0][1]["owner_authenticated"] is True


@pytest.mark.asyncio
async def test_clearing_limit_is_loosening():
    env = build(limit=1.0)
    assert (await call(env, "spend.set_limit", limit_usd=None)).reason() == "owner_auth_required"
    ok = await call(env, "spend.set_limit", limit_usd=None, owner_authenticated=True)
    assert ok.content()["limit_usd"] is None


@pytest.mark.asyncio
async def test_bad_limit_and_missing_param_are_invalid():
    env = build()
    assert (await call(env, "spend.set_limit", limit_usd=-1)).reason() == "invalid_params"
    assert (await call(env, "spend.set_limit")).reason() == "invalid_params"


@pytest.mark.asyncio
async def test_loosening_refused_when_audit_fails():
    env = build(limit=1.0, audit_fail=True)
    client = await call(env, "spend.set_limit", limit_usd=3.0, owner_authenticated=True)
    assert client.reason() == "store_unavailable" and env.ledger.status().limit_usd == 1.0


@pytest.mark.asyncio
async def test_tightening_applies_even_when_audit_fails():
    env = build(limit=5.0, audit_fail=True)
    client = await call(env, "spend.set_limit", limit_usd=1.0)
    assert client.content()["limit_usd"] == 1.0
    assert client.content()["audit"] == "store_unavailable"


@pytest.mark.asyncio
async def test_store_failure_is_store_unavailable():
    env = build(limit=5.0, store_fail=True)
    assert (await call(env, "spend.set_limit", limit_usd=1.0)).reason() == "store_unavailable"


@pytest.mark.asyncio
async def test_mission_snapshot_and_paging_params():
    env = build()
    env.runs.add(snapshot(RunSpec("a"), state=RunState.WORKING))
    content = (await call(env, "mission.snapshot")).content()
    assert content["totals"]["working"] == 1 and len(content["live"]) == 1
    assert (await call(env, "mission.snapshot", ended_limit=0)).reason() == "invalid_params"
    assert (await call(env, "mission.snapshot", ended_cursor="x")).reason() == "invalid_params"


@pytest.mark.asyncio
async def test_layout_methods():
    env = build()
    rid = env.runs.add(snapshot(RunSpec("Plot the CSV"), state=RunState.WORKING)).id
    assert (await call(env, "layout.get", run_id=rid)).content()["intent"] == "data"
    assert (await call(env, "layout.pin", run_id=rid)).content()["pinned"] is True
    assert (await call(env, "layout.unpin", run_id=rid)).content()["pinned"] is False
    assert (await call(env, "layout.set", run_id=rid, intent="code")).content()["intent"] == "code"
    assert (await call(env, "layout.undo", run_id=rid)).content()["intent"] == "data"
    assert (await call(env, "layout.undo", run_id=rid)).reason() == "not_found"
    assert (await call(env, "layout.set", run_id=rid, intent="html")).reason() == "invalid_params"
    assert (await call(env, "layout.get", run_id="run-" + "0" * 32)).reason() == "not_found"
    assert (await call(env, "layout.get", run_id="nope")).reason() == "invalid_params"


@pytest.mark.asyncio
async def test_run_compare_and_report():
    env = build()
    a = env.runs.add(snapshot(RunSpec("Fix it"), state=RunState.DONE, ended_ms=2_000)).id
    b = env.runs.add(snapshot(RunSpec("Fix it"), state=RunState.DONE, ended_ms=3_000)).id
    env.facts.on_event(env.runs.event(a, RunEventKind.TEXT, delta="one"))
    env.facts.on_event(env.runs.event(b, RunEventKind.TEXT, delta="two"))
    compared = (await call(env, "run.compare", a=a, b=b)).content()
    assert [d["op"] for d in compared["answer_diff"]] == ["removed", "added"]
    report = (await call(env, "run.report", run_id=a)).content()
    assert report["markdown"].startswith("# Fix it") and report["filename"].endswith(".md")
    assert (await call(env, "run.report", run_id=a, format="html")).reason() == "invalid_params"


@pytest.mark.asyncio
async def test_report_unknown_run_not_found():
    assert (await call(build(), "run.report", run_id="run-" + "1" * 32)).reason() == "not_found"


@pytest.mark.asyncio
async def test_bestof_lifecycle():
    env = build()
    group = (await call(env, "bestof.start", task="Fix the test", n=2,
                        approaches=["cautious", "inventive"])).content()
    assert group["state"] == "running" and len(group["variants"]) == 2
    gid = group["group_id"]
    assert (await call(env, "bestof.get", group_id=gid)).content()["group_id"] == gid
    assert len((await call(env, "bestof.list")).content()["groups"]) == 1
    a, b = (v["run_id"] for v in group["variants"])
    assert (await call(env, "bestof.choose", group_id=gid, run_id=a)).reason() == "busy"
    env.runs.finish(a)
    env.runs.finish(b)
    compared = (await call(env, "bestof.compare", group_id=gid)).content()
    assert compared["group_id"] == gid and len(compared["comparisons"]) == 1
    chosen = (await call(env, "bestof.choose", group_id=gid, run_id=b)).content()
    assert chosen["state"] == "chosen" and chosen["chosen_run_id"] == b
    assert (await call(env, "bestof.choose", group_id=gid, run_id=a)).reason() == "superseded"
    events = [event for event, _ in env.audit.events]
    assert events == ["mission.bestof_start", "mission.bestof_choose"]


@pytest.mark.asyncio
async def test_bestof_cancel_and_unknown_group():
    env = build()
    gid = (await call(env, "bestof.start", task="t", n=3)).content()["group_id"]
    assert (await call(env, "bestof.cancel", group_id=gid)).content()["state"] == "cancelled"
    missing = "bestof-" + "0" * 32
    assert (await call(env, "bestof.get", group_id=missing)).reason() == "not_found"
    assert (await call(env, "bestof.get", group_id="x")).reason() == "invalid_params"


@pytest.mark.asyncio
async def test_bestof_start_refuses_plan_mode():
    reply = await call(build(), "bestof.start", task="t", n=2, mode="plan")
    assert reply.reason() == "invalid_params"


@pytest.mark.asyncio
@pytest.mark.parametrize("params", [{"task": "t", "n": 9}, {"task": "", "n": 2},
                                    {"task": "t", "n": 2, "approaches": ["bold", "x"]},
                                    {"task": "t", "n": 2, "budget": {"max_tokens": -1}}])
async def test_bestof_start_invalid_params(params):
    assert (await call(build(), "bestof.start", **params)).reason() == "invalid_params"


@pytest.mark.asyncio
async def test_bestof_start_over_cap_returns_spend_reason():
    env = build(limit=0.5)
    from agent_host.contracts.types.usage import ModelCallUsage
    env.ledger.record(ModelCallUsage("gemini-2.5-pro", 1_000_000, 0, 0))
    reply = await call(env, "bestof.start", task="t", n=2)
    assert reply.reason() == "spend_limit_reached"
    assert reply.last()["error"]["data"]["limit_usd"] == 0.5
    assert env.runs.started == []


@pytest.mark.asyncio
async def test_audit_records_have_no_text():
    env = build()
    await call(env, "bestof.start", task="Secret plans for the merger", n=2)
    _, data = env.audit.events[0]
    assert "Secret" not in json.dumps(data)
    assert data["task_digest"].startswith("sha256:") and len(data["task_digest"]) == 39
    assert data["n"] == 2


@pytest.mark.asyncio
async def test_bestof_start_over_the_live_run_cap_is_cap():
    from agent_host.contracts.ports.runs import TooManyRunsError

    env = build()

    async def full(spec, *, client=None):
        raise TooManyRunsError("At most 50 runs can be live at once")

    env.runs.start = full
    reply = await call(env, "bestof.start", task="t", n=2)
    assert reply.reason() == "cap"
