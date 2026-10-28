"""Session 3 (lead + workers): default caps for the agents a chat starts."""

from __future__ import annotations

import asyncio

import pytest

from agent_host.adapters.storage.helper_caps_store import JsonHelperCapsStore
from agent_host.contracts.types.domain import ExecutionMode
from agent_host.contracts.types.mission import HelperCaps
from agent_host.contracts.types.runs import RunEventKind, RunId, RunState, is_run_id
from agent_host.core.mission.helper_caps import (
    DEFAULT_PER_HELPER_USD, DEFAULT_PER_REQUEST_USD, HelperCapsSettings,
)
from agent_host.core.orchestration.delegation import DelegationCaller, DelegationService
from tests.unit.mission_fakes import Clock, FakeRuns, eventually


def run_id_of(request_id: str) -> RunId | None:
    base = request_id.split(".", 1)[0]
    return RunId(base) if is_run_id(base) else None


class Store:
    def __init__(self, caps: HelperCaps | None = None, broken: bool = False) -> None:
        self.caps, self.broken, self.saves, self.quarantined = caps, broken, 0, False

    def load(self) -> HelperCaps | None:
        if self.broken:
            from agent_host.contracts.types.errors import AdapterError
            raise AdapterError("corrupt", source="test")
        return self.caps

    def save(self, caps: HelperCaps) -> None:
        self.caps, self.saves = caps, self.saves + 1

    def quarantine(self) -> None:
        self.quarantined = True


def settings(caps: HelperCaps | None = None) -> HelperCapsSettings:
    result = HelperCapsSettings(Store(caps))
    result.load()
    return result


def make(caps: HelperCaps | None = None):
    runs, chosen = FakeRuns(), settings(caps)
    service = DelegationService(runs, run_id_of=run_id_of, spend=None, clock=Clock(),
                                caps=chosen.get)
    return service, runs, chosen


def chat(request: str = "req-1") -> DelegationCaller:
    return DelegationCaller(request_id=request, session_id="session-1", client="app",
                            mode=ExecutionMode.DIRECT, workspace_id="general")


async def delegate(service, caller, task="Research", **extra):
    return await service.handle("delegate", {"task": task, **extra}, caller)


def test_defaults_are_on():
    assert (DEFAULT_PER_HELPER_USD, DEFAULT_PER_REQUEST_USD) == (0.50, 2.00)
    assert settings().get() == HelperCaps(0.50, 2.00)


@pytest.mark.asyncio
async def test_chat_helpers_get_the_default_caps():
    service, runs, _ = make()
    result = await delegate(service, chat())
    assert result["ok"] and result["cap_usd"] == 0.5
    assert runs.started[-1].budget.max_cost_usd == 0.5


@pytest.mark.asyncio
async def test_per_request_total_is_shared_and_refuses_when_spent():
    service, runs, _ = make(HelperCaps(per_helper_usd=0.5, per_request_usd=1.2))
    caps = [(await delegate(service, chat(), f"Part {i}"))["cap_usd"] for i in range(3)]
    assert caps == [0.5, 0.5, 0.2]                      # the third gets what is left
    refused = await delegate(service, chat(), "Part 4")
    assert not refused["ok"] and "$1.20" in refused["error"]
    assert (await delegate(service, chat("req-2"), "Next request"))["cap_usd"] == 0.5


@pytest.mark.asyncio
async def test_requested_budget_can_only_tighten_the_cap():
    service, runs, _ = make()
    assert (await delegate(service, chat(), budget={"max_cost_usd": 0.2}))["cap_usd"] == 0.2
    assert (await delegate(service, chat(), budget={"max_cost_usd": 9}))["cap_usd"] == 0.5
    await delegate(service, chat(), budget={"max_tokens": 1_000})
    assert runs.started[-1].budget.max_tokens == 1_000
    assert runs.started[-1].budget.max_cost_usd == 0.5


@pytest.mark.asyncio
async def test_caps_off_means_daily_cap_only():
    service, runs, _ = make(HelperCaps(None, None))
    result = await delegate(service, chat())
    assert result["ok"] and result["cap_usd"] is None
    assert runs.started[-1].budget.max_cost_usd is None


@pytest.mark.asyncio
async def test_helper_at_its_cap_stops_and_reports_cut_short():
    service, runs, _ = make()
    rid = RunId((await delegate(service, chat()))["run_id"])
    runs.set_state(rid, RunState.WORKING)
    runs.emit(rid, RunEventKind.TEXT, delta="Hugo builds in milliseconds")
    runs.emit(rid, RunEventKind.BUDGET, limit="cost", used=0.5, cap=0.5)
    runs.set_state(rid, RunState.NEEDS_YOU, reason="Budget reached")
    runs.emit(rid, RunEventKind.QUESTION, question_id="q-budget-1",
              text="Budget reached: $0.50 used.", choices=["Continue", "Stop"])
    await eventually(lambda: runs.answers, what="the budget question to be answered")
    assert runs.answers == [(rid, "q-budget-1", "Stop")]
    result = await service.handle("collect", {"ids": [rid], "timeout_s": 5}, chat())
    child, = result["results"]
    assert child["state"] == "stopped" and child["cut_short"] == "budget"
    assert child["answer"] == "Hugo builds in milliseconds"
    assert "budget" in result["note"]
    await service.close()


@pytest.mark.asyncio
async def test_owner_answering_first_is_not_cut_short_and_watching_goes_on():
    service, runs, _ = make()
    rid = RunId((await delegate(service, chat()))["run_id"])
    runs.answered_elsewhere.add("q-budget-1")           # the owner chose Continue first
    runs.emit(rid, RunEventKind.BUDGET, limit="cost", used=0.5, cap=0.5)
    runs.emit(rid, RunEventKind.QUESTION, question_id="q-budget-1", text="Budget reached.",
              choices=["Continue", "Stop"])
    await asyncio.sleep(0.05)
    assert runs.answers == [] and rid not in service._cut_short
    runs.emit(rid, RunEventKind.BUDGET, limit="cost", used=0.75, cap=0.75)
    runs.emit(rid, RunEventKind.QUESTION, question_id="q-budget-2", text="Budget reached.",
              choices=["Continue", "Stop"])
    await eventually(lambda: runs.answers, what="the second budget question")
    assert runs.answers == [(rid, "q-budget-2", "Stop")] and rid in service._cut_short
    await service.close()


@pytest.mark.asyncio
async def test_close_cancels_every_budget_watcher():
    service, runs, _ = make()
    for i in range(3):
        await delegate(service, chat(), f"Part {i}")
    await asyncio.sleep(0)
    assert len(service._watchers) == 3
    await service.close()
    assert service._watchers == set()


@pytest.mark.asyncio
async def test_daily_limit_question_is_not_auto_answered():
    service, runs, _ = make()
    rid = RunId((await delegate(service, chat()))["run_id"])
    runs.emit(rid, RunEventKind.QUESTION, question_id="q-daily", text="Daily limit reached.",
              choices=["Continue", "Stop"])
    await asyncio.sleep(0.05)
    assert runs.answers == []                           # the owner answers that one
    await service.close()


def test_raising_or_clearing_is_loosening_lowering_is_not():
    chosen = settings()
    assert chosen.is_loosening(HelperCaps(0.75, 2.00))
    assert chosen.is_loosening(HelperCaps(None, 2.00))
    assert chosen.is_loosening(HelperCaps(0.50, None))
    assert not chosen.is_loosening(HelperCaps(0.25, 1.00))
    assert not settings(HelperCaps(None, None)).is_loosening(HelperCaps(0.5, 2.0))


def test_set_validates_and_saves():
    store = Store()
    chosen = HelperCapsSettings(store)
    chosen.load()
    chosen.set(HelperCaps(0.3, 1.0))
    assert store.saves == 1 and store.caps == HelperCaps(0.3, 1.0) and chosen.get().per_helper_usd == 0.3
    for bad in (HelperCaps(-0.01, 1.0), HelperCaps(0.5, -1), HelperCaps(0.5, float("inf")),
                HelperCaps(0.5, "x")):  # type: ignore[arg-type]
        with pytest.raises(ValueError):
            chosen.set(bad)
    assert chosen.set(HelperCaps(0, 1.0)) == HelperCaps(0.0, 1.0)   # 0 is valid: agents off


def test_corrupt_store_falls_back_to_defaults():
    store = Store(broken=True)
    chosen = HelperCapsSettings(store)
    chosen.load()
    assert chosen.get() == HelperCaps(0.50, 2.00) and store.quarantined


def test_json_store_round_trip(tmp_path):
    store = JsonHelperCapsStore(tmp_path / "helper_caps.json")
    assert store.load() is None
    store.save(HelperCaps(0.4, None))
    assert store.load() == HelperCaps(0.4, None)


# -- spend.helper_caps / spend.set_helper_caps (UI-only, owner auth to loosen) ---------------


def handlers(caps: HelperCaps | None = None, *, audit_fail: bool = False):
    from types import SimpleNamespace

    from agent_host.core.mission.spend import SpendLedger
    from agent_host.core.use_cases.mission_handlers import MissionUseCases
    from tests.unit.test_mission_handlers import Audit, Store as SpendStore, Verifier

    ledger = SpendLedger(SpendStore(), Clock(), local_day=lambda ms: "2026-10-26")
    ledger.load()
    chosen, audit = settings(caps), Audit(audit_fail)
    uc = MissionUseCases(spend=ledger, owner_auth=Verifier(), audit=audit, clock=Clock(),
                         helper_caps=chosen)
    return SimpleNamespace(handlers=uc.handlers(), caps=chosen, audit=audit)


async def rpc(env, method, **params):
    from types import SimpleNamespace

    from tests.unit.test_mission_handlers import Client

    client = Client()
    await env.handlers[method](SimpleNamespace(id="req-1", method=method, params=params), client)
    return client


def test_helper_cap_methods_are_registered_with_spend():
    assert {"spend.status", "spend.set_limit", "spend.helper_caps",
            "spend.set_helper_caps"} == set(handlers().handlers)


@pytest.mark.asyncio
async def test_helper_caps_reports_the_defaults():
    client = await rpc(handlers(), "spend.helper_caps")
    assert client.content() == {"per_helper_usd": 0.5, "per_request_usd": 2.0}


@pytest.mark.asyncio
async def test_lowering_helper_caps_needs_no_owner_auth_and_is_audited():
    env = handlers()
    client = await rpc(env, "spend.set_helper_caps", per_helper_usd=0.25, per_request_usd=1.0)
    assert client.content() == {"per_helper_usd": 0.25, "per_request_usd": 1.0}
    assert env.caps.get() == HelperCaps(0.25, 1.0)
    assert env.audit.events == [("mission.helper_caps", {
        "from": {"per_helper_usd": 0.5, "per_request_usd": 2.0},
        "to": {"per_helper_usd": 0.25, "per_request_usd": 1.0},
        "loosening": False, "owner_authenticated": False})]


@pytest.mark.asyncio
@pytest.mark.parametrize("helper, request_total", [(1.0, 2.0), (0.5, 3.0), (None, 2.0),
                                                   (0.5, None)])
async def test_raising_or_clearing_a_helper_cap_needs_owner_auth(helper, request_total):
    env = handlers()
    refused = await rpc(env, "spend.set_helper_caps", per_helper_usd=helper,
                        per_request_usd=request_total)
    assert refused.reason() == "owner_auth_required"
    assert env.caps.get() == HelperCaps(0.5, 2.0) and env.audit.events == []
    ok = await rpc(env, "spend.set_helper_caps", per_helper_usd=helper,
                   per_request_usd=request_total, owner_authenticated=True)
    assert ok.content() == {"per_helper_usd": helper, "per_request_usd": request_total}
    assert env.audit.events[0][1]["loosening"] is True
    assert env.audit.events[0][1]["owner_authenticated"] is True


@pytest.mark.asyncio
@pytest.mark.parametrize("params", [{}, {"per_helper_usd": 0.5},
                                    {"per_helper_usd": -1, "per_request_usd": 2.0},
                                    {"per_helper_usd": 0.5, "per_request_usd": "lots"}])
async def test_bad_helper_caps_are_invalid(params):
    env = handlers()
    assert (await rpc(env, "spend.set_helper_caps", **params)).reason() == "invalid_params"
    assert env.caps.get() == HelperCaps(0.5, 2.0)


@pytest.mark.asyncio
async def test_zero_turns_agents_off_without_touch_id_and_raising_from_zero_asks():
    # The owner typed 0 and it stayed at $0.10: $0 is valid, the strictest setting.
    env = handlers(HelperCaps(0.10, 0.10))
    client = await rpc(env, "spend.set_helper_caps", per_helper_usd=0, per_request_usd=0)
    assert client.content() == {"per_helper_usd": 0.0, "per_request_usd": 0.0}
    assert env.caps.get() == HelperCaps(0.0, 0.0) and env.caps.get().agents_off
    assert env.audit.events[0][1]["loosening"] is False      # a tightening: no Touch ID
    refused = await rpc(env, "spend.set_helper_caps", per_helper_usd=0.5, per_request_usd=0)
    assert refused.reason() == "owner_auth_required"         # raising from $0 asks
    assert env.caps.get() == HelperCaps(0.0, 0.0)


@pytest.mark.asyncio
async def test_a_negative_budget_is_refused_with_a_reason():
    client = await rpc(handlers(), "spend.set_helper_caps", per_helper_usd=-1, per_request_usd=2.0)
    assert client.reason() == "invalid_params"
    assert "per_helper_usd" in client.last()["error"]["message"]
    assert "0" in client.last()["error"]["message"]


def test_zero_is_saved_and_read_back_never_quarantined(tmp_path):
    store = JsonHelperCapsStore(tmp_path / "helper_caps.json")
    store.save(HelperCaps(0.0, 0.0))
    assert store.load() == HelperCaps(0.0, 0.0)              # not "corrupt" → defaults
    chosen = HelperCapsSettings(store)
    chosen.load()
    assert chosen.get() == HelperCaps(0.0, 0.0)


@pytest.mark.asyncio
@pytest.mark.parametrize("caps", [HelperCaps(0.0, 2.0), HelperCaps(0.5, 0.0), HelperCaps(0.0, 0.0)])
async def test_with_agents_off_delegate_is_refused_before_anything_starts(caps):
    service, runs, _ = make(caps)
    refused = await delegate(service, chat())
    assert not refused["ok"] and "turned off by the owner's budget" in refused["error"]
    assert "yourself" in refused["error"]                    # the model does the work itself
    assert runs.started == []


@pytest.mark.asyncio
async def test_loosening_helper_caps_refused_when_audit_fails():
    env = handlers(audit_fail=True)
    client = await rpc(env, "spend.set_helper_caps", per_helper_usd=1.0, per_request_usd=2.0,
                       owner_authenticated=True)
    assert client.reason() == "store_unavailable" and env.caps.get() == HelperCaps(0.5, 2.0)
    lowered = await rpc(env, "spend.set_helper_caps", per_helper_usd=0.1, per_request_usd=2.0)
    assert lowered.content()["per_helper_usd"] == 0.1
    assert lowered.content()["audit"] == "store_unavailable"


@pytest.mark.parametrize("result, summary", [
    ({"ok": True, "results": [{"run_id": "a"}], "pending": 0}, "Collected 1 agent"),
    ({"ok": True, "results": [{"run_id": "a", "cut_short": "budget"}], "pending": 0},
     "Collected 1 agent, 1 cut short by its budget"),
    ({"ok": True, "results": [{"run_id": "a", "cut_short": "budget"},
                              {"run_id": "b", "cut_short": "budget"}, {"run_id": "c"}],
      "pending": 1},
     "Collected 3 agents, 2 cut short by their budgets, 1 still working or waiting"),
])
def test_collect_card_summary(result, summary):
    from agent_host.core.orchestration.delegation import collect_card
    text, args = collect_card({"ids": ["a"]}, result)
    assert text == summary
    assert args == {"ids": ["a"], "cut_short": [r["run_id"] for r in result["results"]
                                                if r.get("cut_short")]}


@pytest.mark.asyncio
async def test_per_request_totals_are_kept_for_recent_requests_only():
    from agent_host.core.orchestration.delegation import MAX_TRACKED_REQUESTS
    service, runs, _ = make(HelperCaps(per_helper_usd=0.01, per_request_usd=0.01))
    service._max_live = service._max_total = 10_000
    for i in range(MAX_TRACKED_REQUESTS + 3):
        assert (await delegate(service, chat(f"req-{i}"), f"Part {i}"))["ok"]
    assert len(service._granted) == MAX_TRACKED_REQUESTS == 512
    assert "req-0" not in service._granted and f"req-{MAX_TRACKED_REQUESTS + 2}" in service._granted
    refused = await delegate(service, chat(f"req-{MAX_TRACKED_REQUESTS + 2}"), "Again")
    assert not refused["ok"]                       # the newest request's total still holds
    await service.close()
