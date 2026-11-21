"""Executable examples of the incremental backend-plan wire contract."""

import json
import re
from pathlib import Path
from typing import Any
from uuid import UUID

import pytest

from agent_host.adapters.ipc_approval import _decide
from agent_host.adapters.tools.shell.plugin import ADMIN_COMMAND_REASON
from agent_host.contracts.types.approval import ApprovalRequest
from agent_host.contracts.types.computer_shell import ComputerShellContext
from agent_host.contracts.types.ipc_errors import REASON_CODES, reason_error
from agent_host.contracts.types.ipc_messages import (
    BROADCAST_DOMAINS, REQUEST_DOMAINS, ResultMessage, StreamChunk, SystemMessage, ThoughtSummary,
)
from agent_host.core.reliability import OutboundMessageQueue
from tests.regression.test_ui_only_methods_unreachable import UI_ONLY_METHODS, is_ui_only

DOC = Path(__file__).resolve().parents[2] / "docs/redesign-protocol.md"
_EXAMPLE_RE = re.compile(r"^<!-- example: ([\w.]+) -->\n```json\n(.*?)\n```", re.M | re.S)


def doc_text() -> str:
    return DOC.read_text()


def doc_examples() -> dict[str, Any]:
    text = doc_text()
    pairs = _EXAMPLE_RE.findall(text)
    names = [name for name, _ in pairs]
    assert names == re.findall(r"^<!-- example: (.*?) -->$", text, re.M)
    assert len(names) == len(set(names)), "Duplicate protocol example name"
    result = {name: json.loads(body) for name, body in pairs}
    json.dumps(result, allow_nan=False)
    return result


def section(title: str) -> str:
    matches = re.findall(r"^## " + re.escape(title) + r"\n(.*?)(?=^## |\Z)",
                         doc_text(), re.M | re.S)
    assert len(matches) == 1, f"Missing or duplicate section: {title}"
    return matches[0]


def table_rows(sec: str) -> list[list[str]]:
    lines = sec.splitlines()
    start = next(i for i, line in enumerate(lines)
                 if re.fullmatch(r"\|(?:\s*:?-+:?\s*\|)+\s*", line))
    rows = []
    for line in lines[start + 1:]:
        if not line.startswith("|"):
            break
        rows.append([cell.strip().strip("`") for cell in re.split(r"(?<!\\)\|", line)[1:-1]])
    return rows


def test_examples_are_unique_and_valid_json():
    assert doc_examples()


def test_error_reason_table_matches_contract():
    rows = table_rows(section("2. Errors"))
    assert len(rows) == len(REASON_CODES)
    assert {row[0]: int(row[1]) for row in rows} == REASON_CODES


def test_blocked_path_error_example_matches_builder():
    example = doc_examples()["error.blocked_path.input_paths"]
    message = ("Invalid request: Invalid input_paths[0]: Path '/Users/me/.ssh/id_ed25519' is in "
               "an always-blocked location (~/.ssh). The agent can never read or change "
               "anything there, by any path or link; do not retry.")
    assert example == json.loads(reason_error(
        "req-1", "blocked_path", message, extra={"index": 0, "blocked": "~/.ssh"},
    ).to_json())


def test_envelope_examples_match_helpers():
    examples = doc_examples()
    broadcast = examples["envelope.broadcast"]
    message = SystemMessage.lifecycle_event(
        broadcast["id"], domain="folders", action="changed", payload={"version": 4},
    )
    message.system["seq"] = 12
    assert broadcast == json.loads(message.to_json())
    assert examples["envelope.request_scoped"] == json.loads(SystemMessage.task_event(
        "req-42", domain="task", action="started", task_seq=1,
    ).to_json())


@pytest.mark.parametrize(
    "name,message,durable",
    [
        ("envelope.stream", StreamChunk.chunk("req-stream", "Hello"), True),
        ("envelope.thought", ThoughtSummary.chunk("req-thought", "Checking the requirements."),
         True),
        ("envelope.ephemeral_result", ResultMessage.create("req-private", "Completed."), False),
    ],
)
def test_volatile_wire_examples_match_real_delivery(name, message, durable):
    queue = OutboundMessageQueue()
    payload, record = queue.prepare_payload(
        request_id=message.id, client_address="fixture", payload_bytes=message.to_bytes(),
        durable=durable,
    )
    actual = json.loads(payload)
    example = doc_examples()[name]
    assert UUID(actual["meta"]["message_id"]).version == 4
    assert UUID(example["meta"]["message_id"]).version == 4
    assert record.message_id == actual["meta"]["message_id"]
    queued_at = actual["meta"]["queued_at"]
    assert isinstance(queued_at, (int, float)) and not isinstance(queued_at, bool) and queued_at > 0
    # IDs and timestamps are generated at delivery; every other wire field
    # must match the illustrative example exactly.
    actual["meta"]["message_id"] = example["meta"]["message_id"]
    actual["meta"]["queued_at"] = example["meta"]["queued_at"]
    assert actual == example
    assert record.durable is False


def test_owner_auth_example_verifies_under_asserted_mode():
    example = doc_examples()["tool.confirm.owner_authenticated"]
    from agent_host.contracts.ports.owner_auth import OwnerAuthClaim, verify_asserted_claim

    claim = OwnerAuthClaim.from_params("connection", example)
    assert verify_asserted_claim(claim.asserted).verified
    malformed = OwnerAuthClaim.from_params("connection", {**example, "owner_authenticated": "true"})
    assert verify_asserted_claim(malformed.asserted).state == "invalid"


def test_private_launch_handoff_example_uses_only_stdin(monkeypatch):
    import io
    import os

    from agent_host.secret_handoff import LAUNCH_SECRETS_STDIN_FLAG, consume_launch_secrets

    example = doc_examples()["launch.secrets.v1"]
    monkeypatch.setenv(LAUNCH_SECRETS_STDIN_FLAG, "1")
    monkeypatch.delenv("AI_AGENT_IPC_AUTH_TOKEN", raising=False)
    result = consume_launch_secrets(io.StringIO(json.dumps(example) + "\n"))
    assert result.ipc_token == example["ipc_token"]
    assert "AI_AGENT_IPC_AUTH_TOKEN" not in os.environ


def test_ui_only_list_matches_regression_constant():
    names = re.findall(r"^- `([^`]+)`$", section("6. UI-only methods (D-21)"), re.M)
    assert tuple(names) == UI_ONLY_METHODS


def test_every_documented_method_is_ui_only_and_has_examples():
    examples = doc_examples()
    for row in table_rows(section("4. Methods")):
        assert len(row) == 4 and is_ui_only(row[0])
        assert row[0] + ".params" in examples and row[0] + ".result" in examples


def test_every_documented_event_has_scope_domain_and_example():
    examples = doc_examples()
    for row in table_rows(section("3. Events")):
        assert len(row) == 5
        domain, action, scope = row[:3]
        assert scope in {"broadcast", "request"}
        assert domain in (BROADCAST_DOMAINS if scope == "broadcast" else REQUEST_DOMAINS)
        assert f"event.{domain}.{action}" in examples


def test_doc_states_audit_content_rule():
    text = section("0. Conventions")
    assert "never typed, command, correction, edit or note text" in text
    assert "requiredBackendFeatures" in text


def test_install_protection_sandbox_matches_real_wire():
    payload = doc_examples()["shell.install_protection.sandbox"]
    context = ComputerShellContext(
        allowed_roots=tuple(payload["allowed_roots"]), home=payload["home"],
        base_path=payload["base_path"], redact=lambda text: text,
        hard_denied_writes=tuple(payload["hard_denied_writes"]),
    )
    assert context.sandbox_payload() == payload
    assert len(json.dumps(payload).encode()) < 256 * 1024
    assert payload["hard_denied_writes"]


def test_admin_approval_example_requires_fresh_owner_auth():
    payload = doc_examples()["shell.admin_approval"]
    card = ApprovalRequest(**payload)
    assert card.reasons[0] == ADMIN_COMMAND_REASON
    assert card.title == "Run administrator command"
    assert card.risk == "high" and card.requires_owner_auth and not card.offers_always
    assert _decide(card, True, ("once", True)) == "once"
    assert _decide(card, True, ("once", False)) == "deny"
    assert _decide(card, True, ("always", True)) == "deny"
    assert _decide(card, False, ("once", True)) == "deny"


def test_task_examples_validate():
    """§15: the receipt and list examples are exactly what the wire code projects from a real
    record; the events carry only the fields the journal allows (the outbox is plaintext)."""
    from agent_host.contracts.ports.file_undo import UndoCheck
    from agent_host.core.services.receipt_rules import summary
    from agent_host.core.services.receipt_wire import receipt_wire, summary_wire
    from agent_host.core.services.task_journal import TASK_EVENT_FIELDS
    from tests.unit.redesign_task_examples import RECORD, T0

    examples = doc_examples()
    now = T0 + 200_000
    checks = {op.op_id: UndoCheck("available") for op in RECORD.ops}
    assert examples["task.receipt.result"] == receipt_wire(
        RECORD, now_ms=now, saved=True, include_undo=True, checks=checks, checked_at_ms=now)
    assert examples["task.list.result"]["tasks"] == [
        summary_wire(summary(RECORD, now_ms=now, include_undo=True))]
    for action in ("started", "updated", "finished"):
        payload = dict(examples[f"event.task.{action}"])
        assert payload.pop("task_id") == RECORD.task_id
        assert isinstance(payload.pop("task_seq"), int)
        assert set(payload) <= TASK_EVENT_FIELDS[action], action
    assert examples["result.task_id"]["task_id"] == RECORD.task_id


@pytest.mark.asyncio
async def test_task_method_examples_round_trip_through_the_handlers(tmp_path):
    from types import SimpleNamespace
    from unittest.mock import Mock

    from agent_host.adapters.storage.receipt_store import SealedReceiptStore
    from agent_host.contracts.ports.file_undo import FileUndoPort, UndoAttempt, UndoCheck
    from agent_host.contracts.ports.receipt_retention import FixedReceiptRetention
    from agent_host.core.services.task_journal import TaskJournal
    from agent_host.core.use_cases.manage_tasks import TaskUseCases
    from tests.unit.redesign_task_examples import RECORD
    from tests.unit.test_manage_tasks_ipc import _Client, _Clock

    examples = doc_examples()
    clock, retention = _Clock(), FixedReceiptRetention("days30")
    store = SealedReceiptStore(tmp_path / "receipts", bytes(32))
    store.save(RECORD)
    audit, engine = Mock(), Mock(spec=FileUndoPort)
    engine.quick_check_many.return_value = {op.op_id: UndoCheck("available") for op in RECORD.ops}
    engine.undo.side_effect = [UndoAttempt("cant_undo", reason="occupied"), UndoAttempt("undone")]
    journal = TaskJournal(ipc_bridge=None, clock=clock, audit_logger=audit, store=store,
                          retention=retention, undo_reporting=True)
    handlers = TaskUseCases(journal=journal, clock=clock, retention=retention,
                            undo=engine, audit_logger=audit).handlers()
    await journal.start()
    try:
        await journal.wait_ready()
        for method in ("task.list", "task.receipt", "files.undo"):
            client = _Client()
            request = SimpleNamespace(id="fixture", method=method, params=examples[method + ".params"])
            await handlers[method](request, client)
            [reply] = client.sent
            assert json.loads(reply["result"]["content"]) == examples[method + ".result"]
        assert store.load(RECORD.task_id).record.counts.undone == 1
    finally:
        await journal.shutdown()


def test_swift_fixture_matches_receipt_example():
    """The app's ReceiptWireMapperTests decode this file: it is the doc's example, byte for value."""
    fixture = json.loads((DOC.parents[1] / "tests/fixtures/redesign/task_receipt.json").read_text())
    assert fixture == doc_examples()["task.receipt.result"]
