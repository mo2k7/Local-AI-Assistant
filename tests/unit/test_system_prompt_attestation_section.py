"""Tests for the Permission Attestation Protocol section of the system prompt.

Verifies that:

1. ``PERMISSION_ATTESTATION_PROTOCOL`` is exposed at the module level and
   carries the canonical wording from spec §5.5.
2. ``build_system_prompt(...)`` appends the protocol to the runtime prompt,
   both with and without runtime tools present.
3. Key structural phrases from the spec are present — the test does not do a
   character-for-character equality check because minor whitespace / ordering
   drift is acceptable, but the substantive keywords must remain.

Spec reference: ``docs/superpowers/specs/2026-04-16-siri-intents-design.md``
§5.5 (the ``## Permission attestation protocol`` block) and §7.8.
"""

from __future__ import annotations

from pathlib import Path

import pytest

from agent_host.system_prompt import (
    PERMISSION_ATTESTATION_PROTOCOL,
    build_system_prompt,
)


# ---------------------------------------------------------------------------
# The canonical phrases — verified verbatim against the spec. Each entry
# MUST appear in ``PERMISSION_ATTESTATION_PROTOCOL`` AND in the assembled
# prompt produced by ``build_system_prompt(...)``.
# ---------------------------------------------------------------------------
CANONICAL_PHRASES: list[str] = [
    "Permission attestation protocol",
    "request_permission",
    "T1 or higher",
    "schema.security.tier",
    "purpose",
    "consequence",
    "destructive operations",
    "verbatim",
    "scope",
    ".single",
    ".session",
    ".remember",
    ".resource",
]


class TestPermissionAttestationConstant:
    """Checks the constant itself."""

    def test_constant_is_nonempty_string(self) -> None:
        assert isinstance(PERMISSION_ATTESTATION_PROTOCOL, str)
        assert len(PERMISSION_ATTESTATION_PROTOCOL.strip()) > 200, (
            "Permission Attestation Protocol text looks truncated"
        )

    @pytest.mark.parametrize("phrase", CANONICAL_PHRASES)
    def test_constant_contains_canonical_phrase(self, phrase: str) -> None:
        assert phrase in PERMISSION_ATTESTATION_PROTOCOL, (
            f"Expected canonical phrase {phrase!r} to appear in "
            "PERMISSION_ATTESTATION_PROTOCOL. Did the spec wording drift?"
        )

    def test_constant_starts_with_heading(self) -> None:
        # Heading markdown is stable — "## Permission attestation protocol".
        assert PERMISSION_ATTESTATION_PROTOCOL.lstrip().startswith(
            "## Permission attestation protocol"
        )


class TestBuildSystemPromptAppendsProtocol:
    """Checks ``build_system_prompt`` integrates the protocol."""

    def test_prompt_without_tools_contains_protocol(
        self, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        stub = tmp_path / "stub-prompt.md"
        stub.write_text("## SYSTEM IDENTITY\n\nStub base prompt body.\n", encoding="utf-8")

        prompt = build_system_prompt(tools=None, prompt_path=stub)

        assert "Stub base prompt body." in prompt
        assert "Permission attestation protocol" in prompt
        assert "request_permission" in prompt

    def test_prompt_with_tools_contains_protocol_after_tool_belt(
        self, tmp_path: Path
    ) -> None:
        stub = tmp_path / "stub-prompt.md"
        stub.write_text("## SYSTEM IDENTITY\n\nStub body.\n", encoding="utf-8")
        tools = [
            {
                "name": "apply_ops",
                "description": "Execute a planned operation.",
                "parameters": {
                    "type": "object",
                    "properties": {"plan_id": {"type": "string"}},
                    "required": ["plan_id"],
                },
            }
        ]

        prompt = build_system_prompt(tools=tools, prompt_path=stub)

        # Tool belt present.
        assert "ACTIVE TOOL BELT" in prompt
        # Protocol present.
        assert "Permission attestation protocol" in prompt
        # Protocol section comes AFTER the tool belt.
        assert prompt.index("ACTIVE TOOL BELT") < prompt.index(
            "Permission attestation protocol"
        )

    @pytest.mark.parametrize("phrase", CANONICAL_PHRASES)
    def test_assembled_prompt_contains_each_canonical_phrase(
        self, tmp_path: Path, phrase: str
    ) -> None:
        stub = tmp_path / "stub-prompt.md"
        stub.write_text("## SYSTEM IDENTITY\n\nStub body.\n", encoding="utf-8")
        prompt = build_system_prompt(tools=None, prompt_path=stub)
        assert phrase in prompt, (
            f"Phrase {phrase!r} must appear in the assembled system prompt"
        )
