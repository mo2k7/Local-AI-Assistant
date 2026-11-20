"""Session 3 (lead + workers): the delegate/collect schemas, routing entry and permission rule."""

from __future__ import annotations

import json
from pathlib import Path

import pytest

from agent_host.adapters.ipc_approval import PluginPermissionClassifier
from agent_host.composition import build_mission_control, build_spend_ledger
from agent_host.contracts.types.errors import ValidationFailedError
from agent_host.schema_validator import SchemaValidator
from agent_host.system_prompt import build_system_prompt
from tests.unit.mission_fakes import Clock, FakeRuns

SCHEMAS = Path(__file__).resolve().parents[2] / "schemas"
RID = "run-" + "c" * 32


def _schema(name: str) -> dict:
    return json.loads((SCHEMAS / f"{name}.json").read_text())


def test_schemas_validate_and_declare_tiers():
    validator = SchemaValidator(SCHEMAS)
    validator.validate_tool_call("delegate", {"task": "Research hugo"})
    validator.validate_tool_call("delegate", {"task": "t", "budget": {"max_tokens": 1000}})
    validator.validate_tool_call("collect", {"ids": [RID], "timeout_s": 60})
    for name, bad in [("delegate", {}), ("delegate", {"task": "t", "model": "x"}),
                      ("collect", {"ids": []}), ("collect", {"ids": [RID], "timeout_s": 0}),
                      ("collect", {"ids": [RID], "timeout_s": 5000})]:
        with pytest.raises(ValidationFailedError):
            validator.validate_tool_call(name, bad)
    assert _schema("delegate")["security"]["tier"] == "T1"
    assert _schema("collect")["security"]["tier"] == "T0"
    assert "delegate" in _schema("request_permission")["properties"]["tool"]["enum"]
    names = {tool["name"] for tool in validator.get_all_tools_for_gemini()}
    assert {"delegate", "collect"} <= names


def test_delegation_routing_entry_present():
    tools = SchemaValidator(SCHEMAS).get_all_tools_for_gemini()
    prompt = build_system_prompt(tools)
    assert "`delegate`" in prompt and "`collect`" in prompt
    assert "separate or parallel agents" in prompt
    assert "can't start agents" in prompt
    without = build_system_prompt([t for t in tools if t["name"] not in {"delegate", "collect"}])
    assert "`delegate`" not in without


class _Server:
    def __init__(self) -> None:
        self.handlers: dict = {}

    def register_handler(self, name, handler) -> None:
        self.handlers[name] = handler

    def enqueue_broadcast(self, message: bytes) -> None:
        pass


class _Bridge:
    async def broadcast_lifecycle(self, domain, action, payload) -> int:
        return 1


class _Orchestrator:
    def __init__(self) -> None:
        self.delegation = None
        self.agent_mail = None

    def set_delegation(self, delegation) -> None:
        self.delegation = delegation

    def set_agent_mail(self, mail) -> None:
        self.agent_mail = mail


class _Audit:
    def log_event(self, event, data) -> None:
        pass


def _build(tmp_path, runs):
    clock, classifier, orchestrator = Clock(), PluginPermissionClassifier(), _Orchestrator()
    services = build_mission_control(
        spend=build_spend_ledger(tmp_path / "mission", clock), state_dir=tmp_path / "mission",
        server=_Server(), ipc_bridge=_Bridge(), audit_logger=_Audit(), gemini_client=None,
        clock=clock, owner_auth=None, run_manager=runs, orchestrator=orchestrator,
        permission_classifier=classifier)
    return services, classifier, orchestrator


def test_delegate_needs_no_permission_card(tmp_path):
    services, classifier, orchestrator = _build(tmp_path, FakeRuns())
    permission = classifier.classify("delegate", {"task": "t"})
    assert permission.required is False and "asks" in (permission.note or "")
    assert orchestrator.delegation is services.delegation is not None
    # Session 3: a team's mail is wired with it, and its tools need no card either.
    assert orchestrator.agent_mail is not None
    for name in ("send_message", "read_messages", "wait_for_message"):
        assert classifier.classify(name, {}).required is False


def test_no_delegation_without_a_run_manager(tmp_path):
    services, classifier, orchestrator = _build(tmp_path, None)
    assert orchestrator.delegation is None and services.delegation is None
    assert classifier.classify("delegate", {"task": "t"}).required is True
