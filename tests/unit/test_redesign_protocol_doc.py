"""Executable examples of the incremental backend-plan wire contract."""

import json
import re
from pathlib import Path
from typing import Any

from agent_host.adapters.ipc_approval import _decide
from agent_host.adapters.tools.shell.plugin import ADMIN_COMMAND_REASON
from agent_host.contracts.types.approval import ApprovalRequest
from agent_host.contracts.types.computer_shell import ComputerShellContext
from tests.regression.test_ui_only_methods_unreachable import UI_ONLY_METHODS, is_ui_only

DOC = Path(__file__).resolve().parents[2] / "docs/redesign-protocol.md"
_EXAMPLE_RE = re.compile(r"^<!-- example: ([\w.]+) -->\n```json\n(.*?)\n```", re.M | re.S)
# WP0.4 replaces these planned contract values with the production imports.
REASON_CODES = {
    "invalid_params": -32602, "not_found": -32600, "owner_auth_required": -32600,
    "owner_auth_invalid": -32600, "above_floor": -32600, "locked": -32600,
    "version_conflict": -32600, "store_unavailable": -32603, "not_owner": -32600,
    "not_in_flight": -32600, "busy": -32600, "expired": -32600,
    "superseded": -32600, "capability_missing": -32600, "blocked_path": -32600,
    "outside_ceiling": -32600, "cap": -32600,
}
BROADCAST_DOMAINS = {"permissions", "rules", "folders", "privacy", "notes", "owner_auth"}
REQUEST_DOMAINS = {"task", "step", "plan", "approval", "doc"}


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
