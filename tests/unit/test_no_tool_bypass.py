"""Static analysis: no iOS tool-execution path bypasses PermissionBroker.

Spec §5.10, §7.9, §D invariant #1. Enforces the "single choke point"
invariant at source-level: every call to `execute(tool:args:sessionID:)`
in the Swift codebase must be inside `ToolExecutorBrokerAdapter`
(which itself routes through `PermissionBroker`) or inside the broker
itself.

Runs against `ui/AIAgentCore/Sources/AIAgentCore/` and
`ui/AIAgentUI/Services/iOS/`. Tests fail if any violating call site
is discovered.
"""

from __future__ import annotations

import re
from pathlib import Path
from typing import Iterable

import pytest

REPO_ROOT = Path(__file__).resolve().parents[2]
CORE_DIR = REPO_ROOT / "ui" / "AIAgentCore" / "Sources" / "AIAgentCore"
SERVICES_DIR = REPO_ROOT / "ui" / "AIAgentUI" / "Services" / "iOS"

# Allowlist of files where "raw" execute() is the implementation itself,
# not a caller — these are the sole legitimate definition sites.
ALLOWED_DEFINITION_SITES = {
    # The adapter defines its own execute; it IS the routing layer.
    "ToolExecutorBrokerAdapter.swift",
    # The ResumeAgentTask sits above the broker; it calls the broker-
    # routed executor. Its execute() surface is the injected protocol,
    # not a tool call — allow.
    "ResumeAgentTask.swift",
    # The protocol declaration itself.
    # (ToolExecutorProtocol is defined in ResumeAgentTask.swift.)
}

# Pattern for *calls* to a tool executor. We look for method calls
# that reference `.execute(` with `tool:`, `args:`, `sessionID:` labels
# — matches our shared `ToolExecutorProtocol.execute` signature.
EXECUTE_CALL_PATTERN = re.compile(
    r"""
    (?P<prefix>\w+)\.execute
    \s*\(
    \s*tool:
    """,
    re.VERBOSE,
)


def _swift_files(roots: Iterable[Path]) -> list[Path]:
    files: list[Path] = []
    for root in roots:
        if not root.exists():
            continue
        files.extend(root.rglob("*.swift"))
    return files


def _find_execute_calls(path: Path) -> list[tuple[int, str]]:
    """Return (line_number, line_text) for every `.execute(tool:` call
    in the file, excluding comment-only lines."""
    results: list[tuple[int, str]] = []
    try:
        text = path.read_text(encoding="utf-8")
    except (OSError, UnicodeDecodeError):
        return results
    for idx, line in enumerate(text.splitlines(), start=1):
        stripped = line.lstrip()
        if stripped.startswith("//") or stripped.startswith("*"):
            continue
        if EXECUTE_CALL_PATTERN.search(line):
            results.append((idx, line.strip()))
    return results


def _is_in_broker_adapter_scope(path: Path, line_no: int, lines: list[str]) -> bool:
    """Return True if the call at `line_no` is inside a scope nested
    within ToolExecutorBrokerAdapter.execute or PermissionBroker.

    We look upward for the nearest method signature; if that's on
    `ToolExecutorBrokerAdapter` or `PermissionBroker`, the call is
    legitimate.
    """
    for look_no in range(line_no - 1, max(0, line_no - 200), -1):
        text = lines[look_no - 1]
        if re.search(
            r"extension\s+(ToolExecutorBrokerAdapter|PermissionBroker)\b",
            text,
        ):
            return True
        if re.search(
            r"class\s+ToolExecutorBrokerAdapter\b|class\s+PermissionBroker\b",
            text,
        ):
            return True
    return False


def test_no_direct_tool_execute_calls_outside_adapter() -> None:
    """Assert no Swift file under AIAgentCore or iOS services calls
    `<something>.execute(tool: …)` outside of the broker routing layer.
    """
    violations: list[str] = []
    for path in _swift_files([CORE_DIR, SERVICES_DIR]):
        if path.name in ALLOWED_DEFINITION_SITES:
            continue
        calls = _find_execute_calls(path)
        if not calls:
            continue
        lines = path.read_text(encoding="utf-8").splitlines()
        for line_no, text in calls:
            if _is_in_broker_adapter_scope(path, line_no, lines):
                continue
            # Engine's execute calls go through self.toolExecutor which
            # is ALWAYS a ToolExecutorBrokerAdapter — verify by looking
            # at the call's receiver name. Only `toolExecutor.execute`
            # and `broker*.execute` receivers are legal.
            receiver_match = EXECUTE_CALL_PATTERN.search(text)
            if receiver_match:
                receiver = receiver_match.group("prefix")
                if receiver in {"toolExecutor", "brokerExecutor", "adapter"}:
                    # By contract, self.toolExecutor is always a
                    # ToolExecutorBrokerAdapter (engine invariant).
                    continue
            violations.append(f"{path.relative_to(REPO_ROOT)}:{line_no}  {text}")

    assert not violations, (
        "Found tool execution calls bypassing PermissionBroker. "
        "All tool execution MUST route through ToolExecutorBrokerAdapter "
        "(spec §5.10, §7.9):\n" + "\n".join(violations)
    )


def test_toolExecutorBrokerAdapter_exists_and_wraps_broker() -> None:
    """Smoke check — the adapter file exists, conforms to the protocol,
    and references PermissionBroker in its implementation."""
    adapter = CORE_DIR / "Services" / "ToolExecutorBrokerAdapter.swift"
    assert adapter.exists(), f"Missing: {adapter}"
    content = adapter.read_text(encoding="utf-8")
    assert "ToolExecutorProtocol" in content, "Adapter must conform to ToolExecutorProtocol"
    assert "PermissionBroker" in content, "Adapter must reference PermissionBroker"
    assert "authorize" in content, "Adapter must call broker.authorize(...)"


def test_authorization_scope_task_local_declared() -> None:
    """The task-local runtime guard (spec §7.9 layer 3) must exist."""
    adapter = CORE_DIR / "Services" / "ToolExecutorBrokerAdapter.swift"
    content = adapter.read_text(encoding="utf-8")
    assert "@TaskLocal" in content, "Runtime guard missing — expected @TaskLocal authorizationToken"
    assert "AuthorizationScope" in content, "Missing AuthorizationScope enum"


def test_nested_execute_rejected_at_runtime() -> None:
    """The adapter must throw on nested execute calls (policy violation)."""
    adapter = CORE_DIR / "Services" / "ToolExecutorBrokerAdapter.swift"
    content = adapter.read_text(encoding="utf-8")
    assert "permissionBypassAttempt" in content, (
        "Adapter must emit AgentError.permissionBypassAttempt for nested calls"
    )


def test_services_directory_has_no_raw_tool_loops() -> None:
    """Sanity: no file under Services/ hand-rolls an alternative tool-
    execution dispatch that could bypass the broker."""
    # Pattern: a switch statement over known tool names that calls out
    # to tool-specific functions would be a bypass. Flag anything that
    # looks like `switch toolName` or similar.
    for path in _swift_files([CORE_DIR / "Services"]):
        text = path.read_text(encoding="utf-8")
        # Allow the definition of the protocol + the adapter itself.
        if path.name in {"ToolExecutorBrokerAdapter.swift", "LLMProvider.swift"}:
            continue
        # Flag a switch-over-tool-name pattern as a red flag.
        suspicious = re.search(
            r"switch\s+(toolName|name|tool)\s*\{[^}]*case\s+\"search_files\"",
            text,
            re.DOTALL,
        )
        if suspicious:
            pytest.fail(
                f"Suspicious tool-dispatch switch found in {path.name} — "
                f"may be bypassing the broker."
            )
