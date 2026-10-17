"""Tests for LangChain message conversion utilities.

Covers all functions in ``message_utils.py``: role-to-message conversion,
session history conversion, content extraction, tool call extraction,
and tool message construction.
"""

from __future__ import annotations

from typing import Any

import pytest

from langchain_core.messages import (
    AIMessage,
    BaseMessage,
    HumanMessage,
    SystemMessage,
    ToolMessage,
)

from agent_host.adapters.langchain.message_utils import (
    build_tool_message,
    extract_tool_calls_from_ai_message,
    ipc_role_to_langchain,
    langchain_to_ipc_content,
    session_history_to_langchain,
)


# =========================================================================
# ipc_role_to_langchain tests
# =========================================================================


class TestIpcRoleToLangchain:
    def test_user_role(self):
        msg = ipc_role_to_langchain("user", "Hello")
        assert isinstance(msg, HumanMessage)
        assert msg.content == "Hello"

    def test_model_role(self):
        msg = ipc_role_to_langchain("model", "Response")
        assert isinstance(msg, AIMessage)
        assert msg.content == "Response"

    def test_assistant_role(self):
        msg = ipc_role_to_langchain("assistant", "Response")
        assert isinstance(msg, AIMessage)
        assert msg.content == "Response"

    def test_system_role(self):
        msg = ipc_role_to_langchain("system", "You are a helpful assistant")
        assert isinstance(msg, SystemMessage)
        assert msg.content == "You are a helpful assistant"

    def test_tool_role(self):
        msg = ipc_role_to_langchain("tool", '{"result": "ok"}')
        assert isinstance(msg, ToolMessage)
        assert msg.content == '{"result": "ok"}'
        assert msg.tool_call_id == ""

    def test_unknown_role(self):
        msg = ipc_role_to_langchain("xyz", "Some content")
        assert isinstance(msg, HumanMessage)
        assert msg.content == "Some content"

    def test_none_content(self):
        msg = ipc_role_to_langchain("user", None)
        assert isinstance(msg, HumanMessage)
        assert msg.content == ""

    def test_empty_string_content(self):
        msg = ipc_role_to_langchain("user", "")
        assert isinstance(msg, HumanMessage)
        assert msg.content == ""

    def test_case_insensitive_role(self):
        msg = ipc_role_to_langchain("USER", "Hello")
        assert isinstance(msg, HumanMessage)

    def test_whitespace_role(self):
        msg = ipc_role_to_langchain("  user  ", "Hello")
        assert isinstance(msg, HumanMessage)

    def test_none_role(self):
        msg = ipc_role_to_langchain(None, "Hello")
        assert isinstance(msg, HumanMessage)

    def test_empty_role(self):
        msg = ipc_role_to_langchain("", "Hello")
        assert isinstance(msg, HumanMessage)


# =========================================================================
# session_history_to_langchain tests
# =========================================================================


class TestSessionHistoryToLangchain:
    def test_basic_conversion(self):
        turns = [
            ("user", "Hello"),
            ("model", "Hi there"),
        ]
        messages = session_history_to_langchain(turns)
        assert len(messages) == 2
        assert isinstance(messages[0], HumanMessage)
        assert isinstance(messages[1], AIMessage)
        assert messages[0].content == "Hello"
        assert messages[1].content == "Hi there"

    def test_empty_content_filtered(self):
        turns = [
            ("user", "Hello"),
            ("model", ""),
            ("user", "World"),
        ]
        messages = session_history_to_langchain(turns)
        assert len(messages) == 2
        assert messages[0].content == "Hello"
        assert messages[1].content == "World"

    def test_empty_list(self):
        messages = session_history_to_langchain([])
        assert messages == []

    def test_mixed_roles(self):
        turns = [
            ("system", "Be helpful"),
            ("user", "Question"),
            ("assistant", "Answer"),
            ("user", "Follow up"),
        ]
        messages = session_history_to_langchain(turns)
        assert len(messages) == 4
        assert isinstance(messages[0], SystemMessage)
        assert isinstance(messages[1], HumanMessage)
        assert isinstance(messages[2], AIMessage)
        assert isinstance(messages[3], HumanMessage)

    def test_none_content_turns_filtered(self):
        """Turns with None content should be filtered (None is falsy)."""
        turns = [
            ("user", "Hello"),
            ("model", None),
        ]
        messages = session_history_to_langchain(turns)
        assert len(messages) == 1


# =========================================================================
# langchain_to_ipc_content tests
# =========================================================================


class TestLangchainToIpcContent:
    def test_string_content(self):
        msg = AIMessage(content="Hello world")
        result = langchain_to_ipc_content(msg)
        assert result == "Hello world"

    def test_empty_string_content(self):
        msg = AIMessage(content="")
        result = langchain_to_ipc_content(msg)
        assert result == ""

    def test_list_content_text_parts(self):
        msg = AIMessage(content=[
            {"type": "text", "text": "Hello"},
            {"type": "text", "text": "World"},
        ])
        result = langchain_to_ipc_content(msg)
        assert result == "Hello\nWorld"

    def test_list_content_mixed(self):
        msg = AIMessage(content=[
            {"type": "text", "text": "Hello"},
            {"type": "image", "data": "base64..."},
            {"type": "text", "text": "World"},
        ])
        result = langchain_to_ipc_content(msg)
        assert result == "Hello\nWorld"

    def test_list_content_with_plain_strings(self):
        msg = AIMessage(content=["Hello", "World"])
        result = langchain_to_ipc_content(msg)
        assert result == "Hello\nWorld"

    def test_list_content_no_text_parts(self):
        msg = AIMessage(content=[
            {"type": "image", "data": "base64..."},
        ])
        result = langchain_to_ipc_content(msg)
        assert result == ""

    def test_list_content_empty_text(self):
        """Text parts with empty strings should be skipped."""
        msg = AIMessage(content=[
            {"type": "text", "text": ""},
            {"type": "text", "text": "Hello"},
        ])
        result = langchain_to_ipc_content(msg)
        assert result == "Hello"

    def test_list_content_empty_list(self):
        msg = AIMessage(content=[])
        result = langchain_to_ipc_content(msg)
        assert result == ""

    def test_non_string_fallback(self):
        """Non-string, non-list content should be stringified."""
        # model_construct bypasses langchain_core's content validation so the
        # defensive fallback branch is exercised.
        msg = AIMessage.model_construct(content=42)
        result = langchain_to_ipc_content(msg)
        assert result == "42"

    def test_none_content_fallback(self):
        """None content should return empty string."""
        msg = AIMessage.model_construct(content=None)
        result = langchain_to_ipc_content(msg)
        assert result == ""


# =========================================================================
# extract_tool_calls_from_ai_message tests
# =========================================================================


class TestExtractToolCalls:
    def test_with_tool_calls(self):
        msg = AIMessage(
            content="",
            tool_calls=[
                {"name": "search_files", "args": {"query": "python"}, "id": "call_1"},
                {"name": "browse_web", "args": {"url": "http://example.com"}, "id": "call_2"},
            ],
        )
        result = extract_tool_calls_from_ai_message(msg)
        assert len(result) == 2
        assert result[0]["name"] == "search_files"
        assert result[0]["arguments"] == {"query": "python"}
        assert result[0]["id"] == "call_1"
        assert result[1]["name"] == "browse_web"

    def test_no_tool_calls(self):
        msg = AIMessage(content="Just text, no tools")
        result = extract_tool_calls_from_ai_message(msg)
        assert result == []

    def test_empty_tool_calls(self):
        msg = AIMessage(content="", tool_calls=[])
        result = extract_tool_calls_from_ai_message(msg)
        assert result == []

    def test_tool_call_missing_fields(self):
        """Tool calls with missing keys should default gracefully."""
        msg = AIMessage.model_construct(
            content="",
            tool_calls=[
                {"name": "tool1"},
            ],
        )
        result = extract_tool_calls_from_ai_message(msg)
        assert len(result) == 1
        assert result[0]["name"] == "tool1"
        assert result[0]["arguments"] == {}
        assert result[0]["id"] == ""

    def test_tool_call_with_none_values(self):
        """Tool calls with None values should be normalised."""
        msg = AIMessage.model_construct(
            content="",
            tool_calls=[
                {"name": None, "args": None, "id": None},
            ],
        )
        result = extract_tool_calls_from_ai_message(msg)
        assert result[0]["name"] == ""
        assert result[0]["arguments"] == {}
        assert result[0]["id"] == ""

    def test_tool_calls_not_present_attribute(self):
        """Message without tool_calls attribute should return empty."""
        msg = MagicMock(spec=[])  # no attributes at all
        result = extract_tool_calls_from_ai_message(msg)
        assert result == []


# =========================================================================
# build_tool_message tests
# =========================================================================


class TestBuildToolMessage:
    def test_creates_tool_message(self):
        msg = build_tool_message("call_123", '{"result": "ok"}')
        assert isinstance(msg, ToolMessage)
        assert msg.tool_call_id == "call_123"
        assert msg.content == '{"result": "ok"}'

    def test_none_content(self):
        msg = build_tool_message("call_1", None)
        assert msg.content == ""
        assert msg.tool_call_id == "call_1"

    def test_none_tool_call_id(self):
        msg = build_tool_message(None, "result text")
        assert msg.tool_call_id == ""
        assert msg.content == "result text"

    def test_both_none(self):
        msg = build_tool_message(None, None)
        assert msg.tool_call_id == ""
        assert msg.content == ""

    def test_empty_strings(self):
        msg = build_tool_message("", "")
        assert msg.tool_call_id == ""
        assert msg.content == ""


# We need this import for the MagicMock usage in TestExtractToolCalls
from unittest.mock import MagicMock
