"""Executable examples of the incremental backend-plan wire contract."""

import json
import re
from pathlib import Path

from agent_host.contracts.types.computer_shell import ComputerShellContext

DOC = Path(__file__).resolve().parents[2] / "docs/redesign-protocol.md"


def examples():
    return {name: json.loads(body) for name, body in re.findall(
        r"<!-- example: ([\w.-]+) -->\s*```json\s*(.*?)\s*```", DOC.read_text(), re.S)}


def test_install_protection_sandbox_matches_real_wire():
    payload = examples()["shell.install_protection.sandbox"]
    context = ComputerShellContext(
        allowed_roots=tuple(payload["allowed_roots"]), home=payload["home"],
        base_path=payload["base_path"], redact=lambda text: text,
        hard_denied_writes=tuple(payload["hard_denied_writes"]),
    )
    assert context.sandbox_payload() == payload
    assert len(json.dumps(payload).encode()) < 256 * 1024
    assert payload["hard_denied_writes"]
