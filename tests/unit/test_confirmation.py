"""Tests for destructive tool confirmation logic.

Verifies that ``requires_confirmation`` correctly identifies destructive
tool calls and that ``format_confirmation_request`` produces the expected
JSON payload.
"""

from __future__ import annotations

from typing import Any

import pytest
from langchain_core.messages import AIMessage, HumanMessage

from agent_host.adapters.langchain.graph.confirmation import (
    DESTRUCTIVE_OPS,
    DESTRUCTIVE_TOOLS,
    format_confirmation_request,
    requires_confirmation,
)


# =========================================================================
# Helpers
# =========================================================================


def _ai_with_tool_calls(calls: list[dict[str, Any]]) -> AIMessage:
    """Create an AIMessage with the given tool_calls list."""
    return AIMessage(content="", tool_calls=calls)


# =========================================================================
# requires_confirmation
# =========================================================================


class TestRequiresConfirmation:
    """Tests for ``requires_confirmation()``."""

    def test_apply_ops_requires_confirmation(self) -> None:
        """Tool ``apply_ops`` is in DESTRUCTIVE_TOOLS and requires confirmation."""
        msg = _ai_with_tool_calls([
            {"name": "apply_ops", "args": {"operations": []}, "id": "c1"},
        ])
        state = {"messages": [msg]}
        assert requires_confirmation(state) is True

    def test_search_files_no_confirmation(self) -> None:
        """Non-destructive tool ``search_files`` does not require confirmation."""
        msg = _ai_with_tool_calls([
            {"name": "search_files", "args": {"query": "test"}, "id": "c1"},
        ])
        state = {"messages": [msg]}
        assert requires_confirmation(state) is False

    def test_delete_action_requires(self) -> None:
        """Tool with ``action="delete"`` in args requires confirmation."""
        msg = _ai_with_tool_calls([
            {"name": "manage_files", "args": {"action": "delete", "path": "/tmp/x"}, "id": "c1"},
        ])
        state = {"messages": [msg]}
        assert requires_confirmation(state) is True

    def test_move_action_requires(self) -> None:
        """Tool with ``action="move"`` in args requires confirmation."""
        msg = _ai_with_tool_calls([
            {"name": "manage_files", "args": {"action": "move", "src": "a", "dst": "b"}, "id": "c1"},
        ])
        state = {"messages": [msg]}
        assert requires_confirmation(state) is True

    def test_rename_action_requires(self) -> None:
        """Tool with ``action="rename"`` in args requires confirmation."""
        msg = _ai_with_tool_calls([
            {"name": "manage_files", "args": {"action": "rename"}, "id": "c1"},
        ])
        state = {"messages": [msg]}
        assert requires_confirmation(state) is True

    def test_trash_action_requires(self) -> None:
        """Tool with ``action="trash"`` in args requires confirmation."""
        msg = _ai_with_tool_calls([
            {"name": "manage_files", "args": {"action": "trash"}, "id": "c1"},
        ])
        state = {"messages": [msg]}
        assert requires_confirmation(state) is True

    def test_create_action_no_confirmation(self) -> None:
        """Tool with ``action="create"`` does not require confirmation."""
        msg = _ai_with_tool_calls([
            {"name": "manage_files", "args": {"action": "create", "path": "/tmp/new"}, "id": "c1"},
        ])
        state = {"messages": [msg]}
        assert requires_confirmation(state) is False

    def test_read_action_no_confirmation(self) -> None:
        """Tool with ``action="read"`` does not require confirmation."""
        msg = _ai_with_tool_calls([
            {"name": "manage_files", "args": {"action": "read"}, "id": "c1"},
        ])
        state = {"messages": [msg]}
        assert requires_confirmation(state) is False

    def test_no_tool_calls(self) -> None:
        """AIMessage without tool_calls returns False."""
        msg = AIMessage(content="Just text, no tools.")
        state = {"messages": [msg]}
        assert requires_confirmation(state) is False

    def test_empty_messages(self) -> None:
        """Empty messages list returns False."""
        state: dict[str, Any] = {"messages": []}
        assert requires_confirmation(state) is False

    def test_no_messages_key(self) -> None:
        """Missing ``messages`` key returns False."""
        state: dict[str, Any] = {}
        assert requires_confirmation(state) is False

    def test_non_ai_message(self) -> None:
        """Last message is HumanMessage -> False."""
        msg = HumanMessage(content="do something")
        state = {"messages": [msg]}
        assert requires_confirmation(state) is False

    def test_case_insensitive_action(self) -> None:
        """Action matching is case-insensitive (``Delete`` -> True)."""
        msg = _ai_with_tool_calls([
            {"name": "manage_files", "args": {"action": "Delete"}, "id": "c1"},
        ])
        state = {"messages": [msg]}
        assert requires_confirmation(state) is True

    def test_multiple_tool_calls_one_destructive(self) -> None:
        """One destructive tool among several triggers confirmation."""
        msg = _ai_with_tool_calls([
            {"name": "search_files", "args": {}, "id": "c1"},
            {"name": "apply_ops", "args": {}, "id": "c2"},
        ])
        state = {"messages": [msg]}
        assert requires_confirmation(state) is True

    def test_multiple_tool_calls_none_destructive(self) -> None:
        """Multiple safe tool calls do not trigger confirmation."""
        msg = _ai_with_tool_calls([
            {"name": "search_files", "args": {}, "id": "c1"},
            {"name": "read_file", "args": {}, "id": "c2"},
        ])
        state = {"messages": [msg]}
        assert requires_confirmation(state) is False

    def test_non_dict_args_handled(self) -> None:
        """Tool calls with non-dict args don't crash."""
        # Current langchain_core rejects non-dict args at construction time,
        # so bypass validation to exercise the defensive branch.
        msg = AIMessage.model_construct(
            content="",
            tool_calls=[{"name": "search_files", "args": "not a dict", "id": "c1"}],
        )
        state = {"messages": [msg]}
        assert requires_confirmation(state) is False

    def test_empty_tool_calls_list(self) -> None:
        """AIMessage with empty tool_calls returns False."""
        msg = AIMessage(content="", tool_calls=[])
        state = {"messages": [msg]}
        assert requires_confirmation(state) is False


# =========================================================================
# format_confirmation_request
# =========================================================================


class TestFormatConfirmationRequest:
    """Tests for ``format_confirmation_request()``."""

    def test_formats_single_tool(self) -> None:
        """Single destructive tool produces correct payload."""
        msg = _ai_with_tool_calls([
            {"name": "apply_ops", "args": {"operations": [{"action": "delete"}]}, "id": "c1"},
        ])
        state: dict[str, Any] = {
            "messages": [msg],
            "request_id": "req-99",
        }
        payload = format_confirmation_request(state)

        assert payload["event"] == "confirmation_required"
        assert payload["request_id"] == "req-99"
        assert len(payload["pending_tools"]) == 1
        assert payload["pending_tools"][0]["name"] == "apply_ops"

    def test_formats_multiple_tools(self) -> None:
        """Multiple destructive tool calls are all listed."""
        msg = _ai_with_tool_calls([
            {"name": "apply_ops", "args": {}, "id": "c1"},
            {"name": "manage_files", "args": {"action": "delete"}, "id": "c2"},
        ])
        state: dict[str, Any] = {
            "messages": [msg],
            "request_id": "req-100",
        }
        payload = format_confirmation_request(state)

        assert len(payload["pending_tools"]) == 2
        names = {t["name"] for t in payload["pending_tools"]}
        assert "apply_ops" in names
        assert "manage_files" in names

    def test_includes_arguments(self) -> None:
        """Tool arguments are included in the payload."""
        msg = _ai_with_tool_calls([
            {"name": "apply_ops", "args": {"target": "/tmp/data"}, "id": "c1"},
        ])
        state: dict[str, Any] = {
            "messages": [msg],
            "request_id": "req-101",
        }
        payload = format_confirmation_request(state)

        assert payload["pending_tools"][0]["arguments"]["target"] == "/tmp/data"

    def test_includes_reason(self) -> None:
        """Each pending tool entry includes a human-readable reason."""
        msg = _ai_with_tool_calls([
            {"name": "apply_ops", "args": {}, "id": "c1"},
        ])
        state: dict[str, Any] = {
            "messages": [msg],
            "request_id": "req-102",
        }
        payload = format_confirmation_request(state)

        reason = payload["pending_tools"][0]["reason"]
        assert "destructive" in reason.lower()

    def test_no_destructive_tools_empty_pending(self) -> None:
        """Non-destructive tool calls produce empty pending_tools list."""
        msg = _ai_with_tool_calls([
            {"name": "search_files", "args": {}, "id": "c1"},
        ])
        state: dict[str, Any] = {
            "messages": [msg],
            "request_id": "req-103",
        }
        payload = format_confirmation_request(state)

        assert payload["pending_tools"] == []

    def test_empty_messages_returns_empty_pending(self) -> None:
        """Empty messages list produces empty pending_tools."""
        state: dict[str, Any] = {"messages": [], "request_id": "req-104"}
        payload = format_confirmation_request(state)

        assert payload["event"] == "confirmation_required"
        assert payload["pending_tools"] == []

    def test_non_ai_message_returns_empty_pending(self) -> None:
        """Non-AIMessage last message produces empty pending_tools."""
        state: dict[str, Any] = {
            "messages": [HumanMessage(content="hi")],
            "request_id": "req-105",
        }
        payload = format_confirmation_request(state)
        assert payload["pending_tools"] == []

    def test_action_destructive_has_reason(self) -> None:
        """Tool with destructive action value includes action reason."""
        msg = _ai_with_tool_calls([
            {"name": "manage_files", "args": {"action": "move"}, "id": "c1"},
        ])
        state: dict[str, Any] = {
            "messages": [msg],
            "request_id": "req-106",
        }
        payload = format_confirmation_request(state)

        assert len(payload["pending_tools"]) == 1
        assert "move" in payload["pending_tools"][0]["reason"].lower()


# =========================================================================
# Constant sanity checks
# =========================================================================


class TestConstants:
    """Verify the destructive tool/op constants are as expected."""

    def test_apply_ops_in_destructive_tools(self) -> None:
        assert "apply_ops" in DESTRUCTIVE_TOOLS

    def test_destructive_ops_includes_delete(self) -> None:
        assert "delete" in DESTRUCTIVE_OPS

    def test_destructive_ops_includes_trash(self) -> None:
        assert "trash" in DESTRUCTIVE_OPS

    def test_destructive_ops_includes_move(self) -> None:
        assert "move" in DESTRUCTIVE_OPS

    def test_destructive_ops_includes_rename(self) -> None:
        assert "rename" in DESTRUCTIVE_OPS
