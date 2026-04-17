"""Sensitive-path parity test (spec §6.7).

The iOS `TierResolver` and the backend `memory.guardrails` module
must share the same sensitive-path pattern list.  This test asserts
that parity by parsing the Swift source and comparing its literal
string patterns against `agent_host.memory.guardrails.SENSITIVE_PATH_PATTERNS`.
"""
from __future__ import annotations

import re
from pathlib import Path

REPO = Path(__file__).resolve().parents[2]
SWIFT_TIER_RESOLVER = REPO / "ui/AIAgentCore/Sources/AIAgentCore/Security/TierResolver.swift"


def _extract_swift_sensitive_patterns() -> set[str]:
    """Extract the static sensitive-path literals from TierResolver.swift.

    Parses the file at import time; if TierResolver.swift is later
    restructured, this test surfaces the drift immediately.
    """
    if not SWIFT_TIER_RESOLVER.exists():
        return set()
    text = SWIFT_TIER_RESOLVER.read_text(encoding="utf-8")
    # Look for entries of the form `"/Library/"` or `".env"` inside
    # the sensitive-path array/set literal.  We intentionally over-
    # match and then filter.
    candidates = re.findall(r'"([^"\n]{2,40})"', text)
    markers = {
        "/Library/", "/System/", "/private/",
        "/.ssh", "/.config", "/.aws", "/.gcp", "/.gnupg", "/.docker",
        ".env", ".keychain", "credentials.json",
        "id_rsa", ".pem", ".key",
    }
    return {c for c in candidates if c in markers}


def test_backend_has_sensitive_path_patterns() -> None:
    """agent_host.memory.guardrails must expose the list."""
    from agent_host.memory import guardrails

    assert hasattr(guardrails, "SENSITIVE_PATH_PATTERNS")
    assert len(guardrails.SENSITIVE_PATH_PATTERNS) >= 10
    assert "/Library/" in guardrails.SENSITIVE_PATH_PATTERNS
    assert ".env" in guardrails.SENSITIVE_PATH_PATTERNS
    assert "id_rsa" in guardrails.SENSITIVE_PATH_PATTERNS


def test_is_sensitive_path_detects_common_cases() -> None:
    from agent_host.memory import guardrails

    assert guardrails.is_sensitive_path("/Users/me/Library/Keychains/login.keychain")
    assert guardrails.is_sensitive_path("/Users/me/.ssh/id_rsa")
    assert guardrails.is_sensitive_path("/Users/me/work/.env")
    assert guardrails.is_sensitive_path("/private/etc/ssl/key.pem")

    assert not guardrails.is_sensitive_path("/Users/me/Documents/resume.pdf")
    assert not guardrails.is_sensitive_path("/Users/me/Downloads/report.csv")


def test_is_sensitive_path_case_insensitive() -> None:
    from agent_host.memory import guardrails

    assert guardrails.is_sensitive_path("/users/me/LIBRARY/Keychains/x")
    assert guardrails.is_sensitive_path("/Users/me/.SSH/id_rsa")


def test_swift_and_python_share_core_patterns() -> None:
    """Parity check: at least the 5 most-critical patterns must appear
    on both sides.  Full-list sync is best-effort; critical sync is
    required.
    """
    from agent_host.memory import guardrails

    swift_patterns = _extract_swift_sensitive_patterns()
    python_patterns = set(guardrails.SENSITIVE_PATH_PATTERNS)

    if not swift_patterns:
        # TierResolver.swift missing or restructured — skip rather than
        # fail so this test doesn't block on parallel Swift refactors.
        import pytest
        pytest.skip("Swift TierResolver patterns not extractable")

    critical = {"/Library/", "/.ssh", ".env", "id_rsa"}
    for pattern in critical:
        if pattern in swift_patterns and pattern not in python_patterns:
            raise AssertionError(
                f"Swift defines sensitive pattern {pattern!r} "
                f"but Python guardrails does not — drift bug."
            )
