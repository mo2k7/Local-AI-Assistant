"""docs/runs-protocol.md, tests/fixtures/runs/ and the run contracts stay in sync."""

from __future__ import annotations

import json
import re
from pathlib import Path

from agent_host.contracts.types.domain import ExecutionMode
from agent_host.contracts.types.runs import (
    EVENT_PAYLOAD_KEYS,
    CheckpointRef,
    PinnedRule,
    RunBudget,
    RunEvent,
    RunEventKind,
    RunId,
    RunSnapshot,
    RunSpec,
    RunState,
    SteerStatus,
)

_ROOT = Path(__file__).resolve().parents[2]
_DOC = _ROOT / "docs" / "runs-protocol.md"
_FIXTURES = _ROOT / "tests" / "fixtures" / "runs"
_RUN = RunId("run-0123456789abcdef0123456789abcdef")


def _section(heading: str) -> str:
    text = _DOC.read_text(encoding="utf-8")
    return text.split(heading, 1)[1].split("\n#", 1)[0]


def _table_fields(heading: str, table: int = 0) -> list[str]:
    """Backticked first-column names of the ``table``-th table under ``heading``."""
    tables = re.split(r"\n\n(?=\|)", _section(heading))[1:]
    return re.findall(r"^\| `([a-z_]+)` \|", tables[table], flags=re.MULTILINE)


def _fixture(name: str) -> dict:
    return json.loads((_FIXTURES / name).read_text(encoding="utf-8"))


def _snapshot() -> RunSnapshot:
    spec = RunSpec.from_wire(_fixture("run_start_params.json"))
    return RunSnapshot(
        id=_RUN, spec=spec, state=RunState.WORKING, step="Calling browse_web", step_index=3,
        started_ms=1793059200000, tokens=18342, cost_usd=0.004127, files_touched=0,
        approvals_waiting=0, last_seq=17, task_id="task-7f1c",
        pinned_rules=(PinnedRule("rule-1a2b3c4d", "Only Apple's own store prices"),),
        checkpoints=(CheckpointRef("ckpt-0001", 1, "After browse_web", 1793059204000),
                     CheckpointRef("ckpt-0002", 2, "After browse_web", 1793059209000)),
    )


def test_runs_protocol_doc_lists_exactly_the_fields():
    snapshot = _snapshot()
    wire = snapshot.to_wire()
    assert _table_fields("### 4.3 `RunSnapshot`") == list(wire)
    assert list(wire["spec"]) == [f for f in _table_fields("### 4.1 `RunSpec`") if f != "input_paths"]
    # input_paths is on the wire only when the run has attachments
    attached = RunSpec(task="Summarize", input_paths=("/tmp/a.pdf",)).to_wire()
    assert _table_fields("### 4.1 `RunSpec`") == list(attached)
    assert _table_fields("### 4.2 `RunBudget`") == list(RunBudget().to_wire())
    assert _table_fields("### 4.4 `PinnedRule` and `CheckpointRef`", 0) == list(
        wire["pinned_rules"][0])
    assert _table_fields("### 4.4 `PinnedRule` and `CheckpointRef`", 1) == list(
        wire["checkpoints"][0])
    event = RunEvent(_RUN, 1, RunEventKind.STATUS, {"text": "x"}, at_ms=5)
    assert _table_fields("### 4.5 `RunEvent`") == list(event.to_wire())


def test_runs_protocol_doc_lists_every_event_kind_and_its_payload_keys():
    rows = re.findall(r"^\| `([a-z_]+)` \| ([^|]+) \|", _section("### 4.6 Event kinds"),
                      flags=re.MULTILINE)
    documented = {kind: re.findall(r"`([a-z_]+\??)`", keys) for kind, keys in rows}
    assert set(documented) == {kind.value for kind in RunEventKind}
    for kind, (required, optional) in EVENT_PAYLOAD_KEYS.items():
        keys = documented[kind.value]
        assert {k for k in keys if not k.endswith("?")} == required, kind
        assert {k[:-1] for k in keys if k.endswith("?")} == optional, kind


def test_runs_protocol_doc_lists_the_steer_status_fields_and_values():
    assert _table_fields("### 3.3 `run.steer.status`") == [
        "id", "seq", "steer_id", "status", "step"]
    status_row = _section("### 3.3 `run.steer.status`").split("| `status` |", 1)[1]
    listed = re.findall(r"`([a-z_]+)`", status_row.split("\n", 1)[0])
    assert listed == [status.value for status in SteerStatus]


def test_runs_protocol_doc_lists_every_state():
    diagram = _section("## 1. Runs").split("```", 2)[1]
    assert {state.value for state in RunState} <= set(re.findall(r"[a-z_]+", diagram))


def test_snapshot_fixture_matches_to_wire():
    assert _snapshot().to_wire() == _fixture("run_snapshot.json")


def test_start_params_fixture_round_trips():
    params = _fixture("run_start_params.json")
    spec = RunSpec.from_wire(params)
    assert spec.to_wire() == params
    assert spec.mode is ExecutionMode.DIRECT
    assert spec.budget == RunBudget(max_tokens=200000, max_seconds=900, max_cost_usd=0.5)


def test_every_event_fixture_is_a_valid_event_of_its_kind():
    events = _fixture("events.json")
    assert set(events) == {kind.value for kind in RunEventKind}
    for seq, (kind, payload) in enumerate(events.items(), start=1):
        event = RunEvent(_RUN, seq, RunEventKind(kind), payload)
        assert event.to_wire()["payload"] == payload


def test_notification_fixtures_use_the_run_lifecycle_envelope():
    for name, action in (("run_event_notification.json", "event"),
                         ("run_steer_status_notification.json", "steer_status")):
        message = _fixture(name)
        assert message["type"] == "system" and message["id"] == _RUN
        system = message["system"]
        assert (system["event"], system["domain"], system["action"]) == (
            "lifecycle", "run", action)
    event = _fixture("run_event_notification.json")["system"]["payload"]
    assert RunEvent(event["id"], event["seq"], RunEventKind(event["kind"]), event["payload"],
                    at_ms=event["at_ms"]).to_wire() == event
    status = _fixture("run_steer_status_notification.json")["system"]["payload"]
    assert list(status) == _table_fields("### 3.3 `run.steer.status`")
