"""Tests for the LangChain tool factory.

Covers ``build_langchain_tools`` which converts all project plugins into
a unified list of LangChain BaseTool instances, handling sync, async
note/image, and async screen plugin categories.
"""

from __future__ import annotations

from typing import Any
from unittest.mock import MagicMock

import pytest

from agent_host.adapters.langchain.async_tools import (
    AsyncNoteToolAdapter,
    AsyncScreenToolAdapter,
)
from agent_host.adapters.langchain.tool_factory import build_langchain_tools
from agent_host.adapters.langchain.tools import LangChainToolAdapter
from agent_host.contracts.types.result import Success


# ---------------------------------------------------------------------------
# Fake plugins
# ---------------------------------------------------------------------------


def _make_sync_plugin(name: str) -> MagicMock:
    plugin = MagicMock()
    plugin.name = name
    plugin.description = f"Description for {name}"
    plugin.input_schema = {"properties": {}, "required": []}
    plugin.execute.return_value = Success({"ok": True})
    return plugin


def _make_async_note_plugin(name: str) -> MagicMock:
    plugin = MagicMock()
    plugin.name = name
    plugin.description = f"Description for {name}"
    plugin.input_schema = {"properties": {}, "required": []}
    return plugin


def _make_async_screen_plugin(name: str = "read_screen") -> MagicMock:
    plugin = MagicMock()
    plugin.name = name
    plugin.description = f"Description for {name}"
    plugin.input_schema = {"properties": {}, "required": []}
    return plugin


# =========================================================================
# build_langchain_tools tests
# =========================================================================


class TestBuildLangchainTools:
    def test_wraps_sync_plugins(self):
        plugins = [_make_sync_plugin(f"tool_{i}") for i in range(3)]
        tools = build_langchain_tools(
            sync_plugins=plugins,
            note_plugins={},
            screen_plugin=None,
        )
        assert len(tools) == 3
        for tool in tools:
            assert isinstance(tool, LangChainToolAdapter)

    def test_wraps_note_plugins(self):
        note_plugins = {
            "manage_notes": _make_async_note_plugin("manage_notes"),
            "generate_image": _make_async_note_plugin("generate_image"),
        }
        tools = build_langchain_tools(
            sync_plugins=[],
            note_plugins=note_plugins,
            screen_plugin=None,
        )
        assert len(tools) == 2
        for tool in tools:
            assert isinstance(tool, AsyncNoteToolAdapter)

    def test_wraps_screen_plugin(self):
        screen = _make_async_screen_plugin()
        tools = build_langchain_tools(
            sync_plugins=[],
            note_plugins={},
            screen_plugin=screen,
        )
        assert len(tools) == 1
        assert isinstance(tools[0], AsyncScreenToolAdapter)

    def test_combined_output(self):
        sync_plugins = [_make_sync_plugin(f"sync_{i}") for i in range(2)]
        note_plugins = {
            "manage_notes": _make_async_note_plugin("manage_notes"),
        }
        screen = _make_async_screen_plugin()

        tools = build_langchain_tools(
            sync_plugins=sync_plugins,
            note_plugins=note_plugins,
            screen_plugin=screen,
        )

        assert len(tools) == 4
        sync_tools = [t for t in tools if isinstance(t, LangChainToolAdapter)]
        note_tools = [t for t in tools if isinstance(t, AsyncNoteToolAdapter)]
        screen_tools = [t for t in tools if isinstance(t, AsyncScreenToolAdapter)]
        assert len(sync_tools) == 2
        assert len(note_tools) == 1
        assert len(screen_tools) == 1

    def test_no_screen_plugin(self):
        tools = build_langchain_tools(
            sync_plugins=[_make_sync_plugin("search")],
            note_plugins={},
            screen_plugin=None,
        )
        screen_tools = [t for t in tools if isinstance(t, AsyncScreenToolAdapter)]
        assert len(screen_tools) == 0

    def test_empty_inputs(self):
        tools = build_langchain_tools(
            sync_plugins=[],
            note_plugins={},
            screen_plugin=None,
        )
        assert tools == []

    def test_tool_names_preserved(self):
        sync_plugins = [_make_sync_plugin("search_files"), _make_sync_plugin("browse_web")]
        note_plugins = {"manage_notes": _make_async_note_plugin("manage_notes")}
        screen = _make_async_screen_plugin("read_screen")

        tools = build_langchain_tools(
            sync_plugins=sync_plugins,
            note_plugins=note_plugins,
            screen_plugin=screen,
        )

        tool_names = {t.name for t in tools}
        assert "search_files" in tool_names
        assert "browse_web" in tool_names
        assert "manage_notes" in tool_names
        assert "read_screen" in tool_names

    def test_order_preserved(self):
        """Tools should appear in order: sync first, then note/image, then screen."""
        sync_plugins = [_make_sync_plugin("first")]
        note_plugins = {"second": _make_async_note_plugin("second")}
        screen = _make_async_screen_plugin("third")

        tools = build_langchain_tools(
            sync_plugins=sync_plugins,
            note_plugins=note_plugins,
            screen_plugin=screen,
        )

        assert tools[0].name == "first"
        assert tools[1].name == "second"
        assert tools[2].name == "third"

    def test_failing_sync_plugin_skipped(self):
        """A plugin that fails to wrap should be skipped, not crash the factory."""
        good_plugin = _make_sync_plugin("good_tool")
        bad_plugin = MagicMock()
        bad_plugin.name = "bad_tool"
        bad_plugin.description = "will fail"
        # Make input_schema raise an exception when accessed
        type(bad_plugin).input_schema = property(lambda self: (_ for _ in ()).throw(RuntimeError("broken schema")))

        tools = build_langchain_tools(
            sync_plugins=[good_plugin, bad_plugin],
            note_plugins={},
            screen_plugin=None,
        )

        # The good tool should still be present; bad tool skipped
        assert len(tools) >= 1
        assert any(t.name == "good_tool" for t in tools)

    def test_failing_note_plugin_skipped(self):
        """A note plugin that fails to wrap should be skipped."""
        good_plugin = _make_async_note_plugin("good_note")
        bad_plugin = MagicMock()
        bad_plugin.name = "bad_note"
        bad_plugin.description = "will fail"
        type(bad_plugin).input_schema = property(lambda self: (_ for _ in ()).throw(RuntimeError("broken")))

        tools = build_langchain_tools(
            sync_plugins=[],
            note_plugins={"good_note": good_plugin, "bad_note": bad_plugin},
            screen_plugin=None,
        )

        assert len(tools) >= 1
        assert any(t.name == "good_note" for t in tools)
