"""Session 3: docs/mission-protocol.md, tests/fixtures/mission/ and the code agree.

Each fixture is the exact wire form of a canonical object built below; the doc's named JSON
examples are the same bytes. The Swift models decode these fixtures too.
"""

from __future__ import annotations

import json
import re
import time
from pathlib import Path
from types import MappingProxyType, SimpleNamespace
from typing import Any

import pytest

from agent_host.contracts.ports.spend import SpendState
from agent_host.contracts.types.domain import ExecutionMode
from agent_host.contracts.types.ipc_messages import SystemMessage
from agent_host.contracts.types.mission import (
    Approach, BestOfGroup, BestOfState, BestOfVariant, HelperCaps, MissionRow, MissionSnapshot,
    MissionTotals, SpendStatus,
)
from agent_host.contracts.types.runs import RunId, RunSpec, RunState
from agent_host.contracts.types.workspace_layout import (
    LAYOUT_PANELS, LayoutIntent, LayoutReason, layout_for,
)
from agent_host.core.mission.compare import compare_runs
from agent_host.core.mission.facts import RunFacts
from agent_host.core.mission.report import render_report
from agent_host.core.mission.spend import SpendLedger
from agent_host.core.use_cases.mission_handlers import MissionUseCases
from tests.unit.mission_fakes import Clock, FakeRuns, snapshot

ROOT = Path(__file__).resolve().parents[2]
DOC = ROOT / "docs/mission-protocol.md"
FIXTURES = ROOT / "tests/fixtures/mission"
_EXAMPLE = re.compile(r"^<!-- example: ([\w.]+) -->\n```json\n(.*?)\n```", re.M | re.S)

RID_A = RunId("run-0123456789abcdef0123456789abcdef")
RID_B = RunId("run-fedcba9876543210fedcba9876543210")
GROUP = "bestof-00112233445566778899aabbccddeeff"
AT = 1_793_059_329_000


def _spend() -> SpendStatus:
    return SpendStatus("2026-10-26", 1.234567, 5.0, False, False, False)


def _row(run_id: RunId, state: RunState, **over: Any) -> MissionRow:
    values: dict[str, Any] = dict(
        run_id=run_id, task="Compare M4 laptop prices", state=state, step="Reading apple.com",
        step_index=4, started_ms=AT - 120_000, ended_ms=None, tokens=18_250, cost_usd=0.0213,
        files_touched=0, approvals_waiting=1, workspace_id="general", background=False,
        intent=LayoutIntent.RESEARCH, group_id=None, variant=None)
    values.update(over)
    return MissionRow(**values)


def _compare_sides():
    spec = RunSpec("Fix the flaky test", model="gemini-3-flash")
    a = snapshot(spec, run_id=RID_A, state=RunState.DONE, started_ms=AT - 60_000,
                 ended_ms=AT - 30_000, tokens=9_000, cost_usd=0.012, files_touched=1)
    b = snapshot(spec, run_id=RID_B, state=RunState.DONE, started_ms=AT - 60_000,
                 ended_ms=AT - 10_000, tokens=14_000, cost_usd=0.019, files_touched=2)
    fa = RunFacts(RID_A, "Retry the request.\nAdd a 2 s timeout.", False, ("npm test",),
                  MappingProxyType({"shell": 1}), 0, 0, "done")
    fb = RunFacts(RID_B, "Retry the request.\nMock the clock.", False,
                  ("npm test", "Read clock.ts"), MappingProxyType({"shell": 1, "files": 1}),
                  1, 0, "done")
    return (a, fa, ("src/api.ts",)), (b, fb, ("src/api.ts", "src/clock.ts"))


def build_examples() -> dict[str, Any]:
    """Canonical objects, by fixture name."""
    totals = MissionTotals(live=1, working=0, needs_you=1, queued=0, paused=0, ended=1,
                           tokens=30_250, cost_usd=0.0351, approvals_waiting=1,
                           files_touched=2)
    snap = MissionSnapshot(
        version=12, at_ms=AT,
        live=(_row(RID_A, RunState.NEEDS_YOU, lead_session="chat-session-7"),),
        ended=(_row(RID_B, RunState.DONE, task="Fix the flaky test", step="",
                    step_index=9, ended_ms=AT - 5_000, tokens=12_000, cost_usd=0.0138,
                    files_touched=2, approvals_waiting=0, intent=LayoutIntent.CODE,
                    group_id=GROUP, variant="B · Thorough"),),
        ended_total=1, ended_cursor=None, totals=totals, spend=_spend())
    layout = layout_for(RID_A, LayoutIntent.CODE, reason=LayoutReason.CLASSIFIED,
                        pinned=False, layout_seq=2, can_undo=True)
    run_layout = json.loads(SystemMessage.lifecycle_event(
        RID_A, domain="run", action="layout", payload=layout.to_wire()).to_json())
    changed = SystemMessage.lifecycle_event(
        "6f1c2b9e-0d4a-4a8e-9b51-3c2d7e8f9a10", domain="mission", action="changed",
        payload={"version": 12, "totals": totals.to_wire(),
                 "spend": {"spent_usd": 1.234567, "limit_usd": 5.0, "blocked": False}})
    changed.system["seq"] = 41
    group = BestOfGroup(
        group_id=GROUP, task="Fix the flaky test", workspace_id="general",
        mode=ExecutionMode.DIRECT, state=BestOfState.COMPARING,
        variants=(BestOfVariant(RID_A, "A", Approach.DIRECT, "gemini-3-flash"),
                  BestOfVariant(RID_B, "B", Approach.THOROUGH, "gemini-3-flash")),
        chosen_run_id=None, follow_up_run_id=None, created_ms=AT - 60_000, edits=True)
    a, b = _compare_sides()
    report = render_report(a[0], a[1], paths=a[2], now_ms=AT)
    return {
        "spend_status": _spend().to_wire(),
        "helper_caps": HelperCaps(per_helper_usd=0.5, per_request_usd=2.0).to_wire(),
        "mission_snapshot": snap.to_wire(),
        "run_layout_notification": run_layout,
        "mission_changed_notification": json.loads(changed.to_json()),
        "best_of_group": group.to_wire(),
        "run_comparison": compare_runs(a, b).to_wire(),
        "run_report": report.to_wire(),
    }


DOC_NAMES = {
    "spend_status": "spend.status.result",
    "helper_caps": "spend.helper_caps.result",
    "mission_snapshot": "mission.snapshot.result",
    "run_layout_notification": "notification.run.layout",
    "mission_changed_notification": "notification.mission.changed",
    "best_of_group": "bestof.group",
    "run_comparison": "run.compare.result",
    "run_report": "run.report.result",
}


@pytest.fixture(autouse=True)
def utc(monkeypatch):
    monkeypatch.setenv("TZ", "UTC")
    time.tzset()
    yield
    monkeypatch.undo()
    time.tzset()


def doc_examples() -> dict[str, Any]:
    text = DOC.read_text()
    pairs = _EXAMPLE.findall(text)
    assert [n for n, _ in pairs] == re.findall(r"^<!-- example: (.*?) -->$", text, re.M)
    assert len(pairs) == len({n for n, _ in pairs})
    return {name: json.loads(body) for name, body in pairs}


def section(title: str) -> str:
    found = re.findall(r"^## " + re.escape(title) + r"\n(.*?)(?=^## |\Z)", DOC.read_text(),
                       re.M | re.S)
    assert len(found) == 1, title
    return found[0]


def test_fixtures_match_builders():
    built = build_examples()
    assert sorted(p.stem for p in FIXTURES.glob("*.json")) == sorted(built)
    for name, value in built.items():
        assert json.loads((FIXTURES / f"{name}.json").read_text()) == value, name


def test_doc_examples_match_fixtures():
    examples = doc_examples()
    for name, doc_name in DOC_NAMES.items():
        assert examples[doc_name] == json.loads((FIXTURES / f"{name}.json").read_text()), name


def _all_handlers() -> set[str]:
    clock, runs = Clock(), FakeRuns()

    class Store:
        def load(self):
            return SpendState("d", 0.0, False, None)

        def save(self, state):
            pass

        def quarantine(self):
            pass

    ledger = SpendLedger(Store(), clock)
    stub = SimpleNamespace()
    uc = MissionUseCases(spend=ledger, owner_auth=None, audit=stub, clock=clock, runs=runs,
                         layouts=stub, mission=stub, facts=stub, best_of=stub,  # type: ignore[arg-type]
                         helper_caps=stub, delegation=stub,  # type: ignore[arg-type]
                         agent_mail=stub)  # type: ignore[arg-type]
    return set(uc.handlers())


def test_mission_protocol_doc_lists_exactly_the_methods():
    documented = set(re.findall(r"^### `([a-z_.]+)`", section("2. Methods"), re.M))
    assert documented == _all_handlers()


def test_layout_table_matches_contract():
    rows = re.findall(r"^\| `(\w+)` \| (.+?) \|$", section("7. Layouts"), re.M)
    table = {intent: [cell.strip(" `") for cell in panels.split(",")] for intent, panels in rows}
    assert table == {intent.value: [f"{kind.value}" + (" (primary)" if role.value == "primary"
                                                        else "")
                                    for kind, role in panels]
                     for intent, panels in LAYOUT_PANELS.items()}


def test_doc_states_the_privacy_rules():
    privacy = section("8. Privacy")
    assert "numbers only" in privacy and "never task" in privacy


def test_redesign_features_table_lists_session3_families():
    text = (ROOT / "docs/redesign-protocol.md").read_text()
    features = re.findall(r"^## 5\. Features\n(.*?)(?=^## )", text, re.M | re.S)[0]
    rows = {cells[0].strip("` ") for cells in
            (line.split("|")[1:-1] for line in features.splitlines() if line.startswith("| `"))}
    assert {"spend.*", "mission.snapshot", "layout.*", "run.compare", "run.report",
            "bestof.*"} <= rows
