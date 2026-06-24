"""Tests for LangChain async tool adapters (notes, images, screen).

Covers ``AsyncNoteToolAdapter`` and ``AsyncScreenToolAdapter`` including
context extraction from LangGraph config, error handling, and result
serialisation.
"""

from __future__ import annotations

import json
from typing import Any
from unittest.mock import AsyncMock, MagicMock, patch

import pytest

from agent_host.adapters.langchain.async_tools import (
    AsyncNoteToolAdapter,
    AsyncScreenToolAdapter,
    _extract_context,
    _make_error_json,
    _serialise_result,
)
from agent_host.contracts.types.errors import AgentError, ErrorCode
from agent_host.contracts.types.result import Failure, Success


# ---------------------------------------------------------------------------
# Fake async plugins
# ---------------------------------------------------------------------------


class FakeAsyncNotePlugin:
    """Minimal async note plugin for testing."""

    def __init__(
        self,
        name: str = "manage_notes",
        description: str = "Manage notes",
        input_schema: dict[str, Any] | None = None,
        execute_result: Any = None,
    ):
        self._name = name
        self._description = description
        self._input_schema = input_schema or {"properties": {}}
        self._execute_result = execute_result or Success({"note_id": "n1"})
        self._received_args: dict[str, Any] = {}
        self._received_ctx: Any = None

    @property
    def name(self) -> str:
        return self._name

    @property
    def description(self) -> str:
        return self._description

    @property
    def input_schema(self) -> dict[str, Any]:
        return self._input_schema

    async def execute(self, arguments: dict[str, Any], *, ctx: Any = None) -> Any:
        self._received_args = arguments
        self._received_ctx = ctx
        if isinstance(self._execute_result, Exception):
            raise self._execute_result
        return self._execute_result


class FakeAsyncScreenPlugin:
    """Minimal async screen plugin for testing."""

    def __init__(
        self,
        name: str = "read_screen",
        description: str = "Capture the screen",
        input_schema: dict[str, Any] | None = None,
        execute_result: Any = None,
    ):
        self._name = name
        self._description = description
        self._input_schema = input_schema or {"properties": {}}
        self._execute_result = execute_result or (Success({"text": "OCR content"}), b"\x89PNG")
        self._received_args: dict[str, Any] = {}
        self._received_ctx: Any = None

    @property
    def name(self) -> str:
        return self._name

    @property
    def description(self) -> str:
        return self._description

    @property
    def input_schema(self) -> dict[str, Any]:
        return self._input_schema

    async def execute(self, arguments: dict[str, Any], *, ctx: Any = None) -> Any:
        self._received_args = arguments
        self._received_ctx = ctx
        if isinstance(self._execute_result, Exception):
            raise self._execute_result
        return self._execute_result


# ---------------------------------------------------------------------------
# Helper function tests
# ---------------------------------------------------------------------------


class TestMakeErrorJson:
    def test_basic_error(self):
        result = _make_error_json("internal", "Something broke")
        parsed = json.loads(result)
        assert parsed["error"] is True
        assert parsed["code"] == "internal"
        assert parsed["message"] == "Something broke"
        assert parsed["retryable"] is False

    def test_retryable_error(self):
        result = _make_error_json("timeout", "Request timed out", retryable=True)
        parsed = json.loads(result)
        assert parsed["retryable"] is True


class TestExtractContext:
    def test_extracts_context_from_config(self):
        kwargs = {
            "config": {
                "configurable": {"note_tool_ctx": "my_context"},
            },
        }
        ctx = _extract_context(kwargs, "note_tool_ctx")
        assert ctx == "my_context"
        # config should be popped from kwargs
        assert "config" not in kwargs

    def test_missing_config_returns_none(self):
        kwargs = {"query": "hello"}
        ctx = _extract_context(kwargs, "note_tool_ctx")
        assert ctx is None

    def test_non_dict_config_returns_none(self):
        kwargs = {"config": "not a dict"}
        ctx = _extract_context(kwargs, "note_tool_ctx")
        assert ctx is None

    def test_missing_configurable_returns_none(self):
        kwargs = {"config": {"other_key": "value"}}
        ctx = _extract_context(kwargs, "note_tool_ctx")
        assert ctx is None

    def test_non_dict_configurable_returns_none(self):
        kwargs = {"config": {"configurable": "not a dict"}}
        ctx = _extract_context(kwargs, "note_tool_ctx")
        assert ctx is None

    def test_missing_context_key_returns_none(self):
        kwargs = {"config": {"configurable": {"other": "value"}}}
        ctx = _extract_context(kwargs, "note_tool_ctx")
        assert ctx is None


class TestSerialiseResult:
    def test_success_string_value(self):
        result = _serialise_result(Success("plain text"))
        assert result == "plain text"

    def test_success_dict_value(self):
        result = _serialise_result(Success({"key": "value"}))
        parsed = json.loads(result)
        assert parsed == {"key": "value"}

    def test_success_none_value(self):
        result = _serialise_result(Success(None))
        assert result == "null"

    def test_failure_with_agent_error(self):
        error = AgentError(code=ErrorCode.NOT_FOUND, message="Missing", retryable=False)
        result = _serialise_result(Failure(error))
        parsed = json.loads(result)
        assert parsed["error"] is True
        assert parsed["code"] == "not_found"

    def test_unexpected_type(self):
        result = _serialise_result(42)
        parsed = json.loads(result)
        assert parsed["error"] is True
        assert "Unexpected result type" in parsed["message"]


# =========================================================================
# AsyncNoteToolAdapter tests
# =========================================================================


class TestAsyncNoteToolAdapter:
    def test_from_plugin_sets_name_and_description(self):
        plugin = FakeAsyncNotePlugin(name="manage_notes", description="Manage your notes")
        adapter = AsyncNoteToolAdapter.from_plugin(plugin)
        assert adapter.name == "manage_notes"
        assert adapter.description == "Manage your notes"

    def test_from_plugin_fallback_name(self):
        plugin = MagicMock()
        plugin.name = ""
        plugin.description = ""
        plugin.input_schema = {}
        adapter = AsyncNoteToolAdapter.from_plugin(plugin)
        assert adapter.name == "unknown_async_tool"
        assert adapter.description == "No description"

    def test_run_raises_not_implemented(self):
        plugin = FakeAsyncNotePlugin()
        adapter = AsyncNoteToolAdapter.from_plugin(plugin)
        with pytest.raises(NotImplementedError, match="async-only"):
            adapter._run()

    @pytest.mark.asyncio
    async def test_arun_with_valid_context(self):
        plugin = FakeAsyncNotePlugin(execute_result=Success({"note_id": "n1"}))
        adapter = AsyncNoteToolAdapter.from_plugin(plugin)
        result = await adapter._arun(
            action="create",
            content="hello",
            config={"configurable": {"note_tool_ctx": "fake_ctx"}},
        )
        parsed = json.loads(result)
        assert parsed == {"note_id": "n1"}
        assert plugin._received_ctx == "fake_ctx"

    @pytest.mark.asyncio
    async def test_arun_missing_context(self):
        plugin = FakeAsyncNotePlugin()
        adapter = AsyncNoteToolAdapter.from_plugin(plugin)
        result = await adapter._arun(action="create")
        parsed = json.loads(result)
        assert parsed["error"] is True
        assert parsed["code"] == "configuration"
        assert "note_tool_ctx" in parsed["message"]

    @pytest.mark.asyncio
    async def test_arun_plugin_returns_failure(self):
        error = AgentError(code=ErrorCode.VALIDATION, message="Invalid note", retryable=False)
        plugin = FakeAsyncNotePlugin(execute_result=Failure(error))
        adapter = AsyncNoteToolAdapter.from_plugin(plugin)
        result = await adapter._arun(
            config={"configurable": {"note_tool_ctx": "ctx"}},
        )
        parsed = json.loads(result)
        assert parsed["error"] is True
        assert parsed["code"] == "validation"
        assert parsed["message"] == "Invalid note"

    @pytest.mark.asyncio
    async def test_arun_plugin_exception(self):
        plugin = FakeAsyncNotePlugin(execute_result=RuntimeError("explosion"))
        adapter = AsyncNoteToolAdapter.from_plugin(plugin)
        result = await adapter._arun(
            config={"configurable": {"note_tool_ctx": "ctx"}},
        )
        parsed = json.loads(result)
        assert parsed["error"] is True
        assert parsed["code"] == "internal"
        assert "explosion" in parsed["message"]

    @pytest.mark.asyncio
    async def test_image_tool_uses_image_context(self):
        """generate_image plugin should extract image_tool_ctx, not note_tool_ctx."""
        plugin = FakeAsyncNotePlugin(
            name="generate_image",
            description="Generate an image",
            execute_result=Success({"image_url": "http://example.com/img.png"}),
        )
        adapter = AsyncNoteToolAdapter.from_plugin(plugin)
        result = await adapter._arun(
            prompt="a cat",
            config={"configurable": {"image_tool_ctx": "image_ctx"}},
        )
        parsed = json.loads(result)
        assert parsed == {"image_url": "http://example.com/img.png"}
        assert plugin._received_ctx == "image_ctx"

    @pytest.mark.asyncio
    async def test_image_tool_missing_image_context(self):
        """generate_image without image_tool_ctx should return configuration error."""
        plugin = FakeAsyncNotePlugin(name="generate_image")
        adapter = AsyncNoteToolAdapter.from_plugin(plugin)
        result = await adapter._arun(
            config={"configurable": {"note_tool_ctx": "wrong_ctx"}},
        )
        parsed = json.loads(result)
        assert parsed["error"] is True
        assert parsed["code"] == "configuration"
        assert "image_tool_ctx" in parsed["message"]

    @pytest.mark.asyncio
    async def test_arun_plugin_none(self):
        """Adapter with no plugin returns error."""
        adapter = AsyncNoteToolAdapter(name="empty", description="no plugin")
        result = await adapter._arun()
        parsed = json.loads(result)
        assert parsed["error"] is True
        assert parsed["message"] == "Plugin not configured"

    @pytest.mark.asyncio
    async def test_arun_passes_remaining_kwargs_to_plugin(self):
        plugin = FakeAsyncNotePlugin(execute_result=Success({"ok": True}))
        adapter = AsyncNoteToolAdapter.from_plugin(plugin)
        await adapter._arun(
            action="create",
            content="my note",
            config={"configurable": {"note_tool_ctx": "ctx"}},
        )
        assert plugin._received_args == {"action": "create", "content": "my note"}

    @pytest.mark.asyncio
    async def test_arun_success_string_value(self):
        plugin = FakeAsyncNotePlugin(execute_result=Success("text result"))
        adapter = AsyncNoteToolAdapter.from_plugin(plugin)
        result = await adapter._arun(
            config={"configurable": {"note_tool_ctx": "ctx"}},
        )
        assert result == "text result"


# =========================================================================
# AsyncScreenToolAdapter tests
# =========================================================================


class TestAsyncScreenToolAdapter:
    def test_from_plugin_sets_name_and_description(self):
        plugin = FakeAsyncScreenPlugin(name="read_screen", description="Read the screen")
        adapter = AsyncScreenToolAdapter.from_plugin(plugin)
        assert adapter.name == "read_screen"
        assert adapter.description == "Read the screen"

    def test_from_plugin_fallback_defaults(self):
        plugin = MagicMock()
        plugin.name = ""
        plugin.description = ""
        plugin.input_schema = {}
        adapter = AsyncScreenToolAdapter.from_plugin(plugin)
        assert adapter.name == "read_screen"
        assert adapter.description == "Capture the screen"

    def test_run_raises_not_implemented(self):
        plugin = FakeAsyncScreenPlugin()
        adapter = AsyncScreenToolAdapter.from_plugin(plugin)
        with pytest.raises(NotImplementedError, match="async-only"):
            adapter._run()

    @pytest.mark.asyncio
    async def test_arun_with_valid_context(self):
        """Should return OCR text result and ignore image bytes."""
        plugin = FakeAsyncScreenPlugin(
            execute_result=(Success({"text": "Hello World", "confidence": 0.95}), b"\x89PNG"),
        )
        adapter = AsyncScreenToolAdapter.from_plugin(plugin)
        result = await adapter._arun(
            config={"configurable": {"screen_tool_ctx": "screen_ctx"}},
        )
        parsed = json.loads(result)
        assert parsed == {"text": "Hello World", "confidence": 0.95}
        assert plugin._received_ctx == "screen_ctx"

    @pytest.mark.asyncio
    async def test_arun_missing_context(self):
        plugin = FakeAsyncScreenPlugin()
        adapter = AsyncScreenToolAdapter.from_plugin(plugin)
        result = await adapter._arun()
        parsed = json.loads(result)
        assert parsed["error"] is True
        assert parsed["code"] == "configuration"
        assert "screen_tool_ctx" in parsed["message"]

    @pytest.mark.asyncio
    async def test_arun_plugin_returns_failure(self):
        error = AgentError(code=ErrorCode.PERMISSION, message="No permission", retryable=False)
        plugin = FakeAsyncScreenPlugin(
            execute_result=(Failure(error), None),
        )
        adapter = AsyncScreenToolAdapter.from_plugin(plugin)
        result = await adapter._arun(
            config={"configurable": {"screen_tool_ctx": "ctx"}},
        )
        parsed = json.loads(result)
        assert parsed["error"] is True
        assert parsed["code"] == "permission"
        assert parsed["message"] == "No permission"

    @pytest.mark.asyncio
    async def test_arun_plugin_exception(self):
        plugin = FakeAsyncScreenPlugin(execute_result=RuntimeError("screen error"))
        adapter = AsyncScreenToolAdapter.from_plugin(plugin)
        result = await adapter._arun(
            config={"configurable": {"screen_tool_ctx": "ctx"}},
        )
        parsed = json.loads(result)
        assert parsed["error"] is True
        assert "screen error" in parsed["message"]

    @pytest.mark.asyncio
    async def test_arun_plugin_none(self):
        adapter = AsyncScreenToolAdapter(name="empty", description="no plugin")
        result = await adapter._arun()
        parsed = json.loads(result)
        assert parsed["error"] is True
        assert parsed["message"] == "Plugin not configured"

    @pytest.mark.asyncio
    async def test_arun_tuple_with_none_bytes(self):
        """Screen plugin may return (Result, None) when no screenshot was taken."""
        plugin = FakeAsyncScreenPlugin(
            execute_result=(Success({"text": "empty screen"}), None),
        )
        adapter = AsyncScreenToolAdapter.from_plugin(plugin)
        result = await adapter._arun(
            config={"configurable": {"screen_tool_ctx": "ctx"}},
        )
        parsed = json.loads(result)
        assert parsed == {"text": "empty screen"}

    @pytest.mark.asyncio
    async def test_arun_single_element_tuple(self):
        """Handle edge case where plugin returns a 1-element tuple."""
        plugin = FakeAsyncScreenPlugin(
            execute_result=(Success({"text": "single"}),),
        )
        adapter = AsyncScreenToolAdapter.from_plugin(plugin)
        result = await adapter._arun(
            config={"configurable": {"screen_tool_ctx": "ctx"}},
        )
        parsed = json.loads(result)
        assert parsed == {"text": "single"}

    @pytest.mark.asyncio
    async def test_arun_non_tuple_return(self):
        """Handle edge case where plugin returns a non-tuple result directly."""
        plugin = FakeAsyncScreenPlugin(
            execute_result=Success({"text": "direct"}),
        )
        adapter = AsyncScreenToolAdapter.from_plugin(plugin)
        result = await adapter._arun(
            config={"configurable": {"screen_tool_ctx": "ctx"}},
        )
        parsed = json.loads(result)
        assert parsed == {"text": "direct"}

    @pytest.mark.asyncio
    async def test_arun_passes_kwargs_to_plugin(self):
        plugin = FakeAsyncScreenPlugin(
            execute_result=(Success({"ok": True}), None),
        )
        adapter = AsyncScreenToolAdapter.from_plugin(plugin)
        await adapter._arun(
            region="full",
            config={"configurable": {"screen_tool_ctx": "ctx"}},
        )
        assert plugin._received_args == {"region": "full"}
