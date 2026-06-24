"""Factory for converting all project plugins into LangChain tools.

Provides ``build_langchain_tools``, a single entry point that accepts
the three plugin categories (sync, async note/image, async screen) and
returns a unified ``list[BaseTool]`` ready for binding to a LangGraph
agent node.

Usage example::

    from agent_host.adapters.langchain.tool_factory import build_langchain_tools

    tools = build_langchain_tools(
        sync_plugins=[search_plugin, browse_plugin, ...],
        note_plugins={"manage_notes": notes_plugin, "generate_image": image_plugin},
        screen_plugin=screen_plugin,
    )
    # Pass ``tools`` to LangGraph's ToolNode or bind to the model.
"""

from __future__ import annotations

import logging
from collections.abc import Sequence
from typing import Any

from langchain_core.tools import BaseTool

from agent_host.adapters.langchain.async_tools import (
    AsyncNoteToolAdapter,
    AsyncScreenToolAdapter,
)
from agent_host.adapters.langchain.tools import LangChainToolAdapter

logger = logging.getLogger(__name__)


def build_langchain_tools(
    *,
    sync_plugins: Sequence[Any],
    note_plugins: dict[str, Any],
    screen_plugin: Any | None = None,
) -> list[BaseTool]:
    """Convert all project plugins into a list of LangChain ``BaseTool`` instances.

    This is the main entry point for Phase 1 of the LangChain migration.
    It wraps each existing plugin behind the appropriate LangChain adapter
    so that the agent graph can invoke them without any changes to the
    plugin implementations themselves.

    Parameters
    ----------
    sync_plugins:
        A sequence of objects implementing the ``ToolPlugin`` protocol
        (e.g. ``SearchFilesPlugin``, ``BrowseWebPlugin``, ``ReadDocumentPlugin``,
        ``PlannerPlugin``, ``PlanOpsPlugin``, ``ApplyOpsPlugin``,
        ``OpenItemPlugin``, ``CreateDirectoryPlugin``).
    note_plugins:
        A mapping of tool name to async note/image plugin instance.
        Expected keys are ``"manage_notes"`` and ``"generate_image"``,
        though any ``AsyncNoteToolPlugin``-compatible plugin is accepted.
    screen_plugin:
        An optional ``AsyncScreenToolPlugin`` instance (``ReadScreenPlugin``).
        Pass ``None`` if screen capture is not available.

    Returns
    -------
    list[BaseTool]
        A flat list of LangChain tools suitable for binding to a
        LangGraph agent node or ``ToolNode``.

    Notes
    -----
    - Plugins that fail to wrap are logged and skipped rather than
      crashing the entire factory, so the agent can still start with
      a partial tool set.
    - The returned list preserves insertion order: sync tools first,
      then note/image tools, then the screen tool (if present).
    """
    tools: list[BaseTool] = []

    # ------------------------------------------------------------------
    # 1. Synchronous tool plugins
    # ------------------------------------------------------------------
    for plugin in sync_plugins:
        plugin_name = getattr(plugin, "name", "<unknown>")
        try:
            adapter = LangChainToolAdapter.from_plugin(plugin)
            tools.append(adapter)
            logger.debug("Wrapped sync plugin %r as LangChain tool", plugin_name)
        except Exception:
            logger.exception(
                "Failed to wrap sync plugin %r; skipping", plugin_name
            )

    # ------------------------------------------------------------------
    # 2. Async note / image tool plugins
    # ------------------------------------------------------------------
    for tool_name, plugin in note_plugins.items():
        plugin_name = getattr(plugin, "name", tool_name)
        try:
            adapter = AsyncNoteToolAdapter.from_plugin(plugin)
            tools.append(adapter)
            logger.debug("Wrapped async note plugin %r as LangChain tool", plugin_name)
        except Exception:
            logger.exception(
                "Failed to wrap async note plugin %r; skipping", plugin_name
            )

    # ------------------------------------------------------------------
    # 3. Async screen tool plugin
    # ------------------------------------------------------------------
    if screen_plugin is not None:
        plugin_name = getattr(screen_plugin, "name", "read_screen")
        try:
            adapter = AsyncScreenToolAdapter.from_plugin(screen_plugin)
            tools.append(adapter)
            logger.debug("Wrapped screen plugin %r as LangChain tool", plugin_name)
        except Exception:
            logger.exception(
                "Failed to wrap screen plugin %r; skipping", plugin_name
            )

    logger.info(
        "Built %d LangChain tools (%d sync, %d note/image, %d screen)",
        len(tools),
        len([t for t in tools if isinstance(t, LangChainToolAdapter)]),
        len([t for t in tools if isinstance(t, AsyncNoteToolAdapter)]),
        len([t for t in tools if isinstance(t, AsyncScreenToolAdapter)]),
    )

    return tools
