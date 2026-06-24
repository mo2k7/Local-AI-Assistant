"""Startup reliability tests for strict plugin initialization."""

from __future__ import annotations

from pathlib import Path
from types import SimpleNamespace

import pytest

from agent_host import main as main_module
from agent_host.contracts.types.errors import AgentError, ErrorCode
from agent_host.contracts.types.result import Failure, Success


def _make_config(tmp_path: Path) -> SimpleNamespace:
    return SimpleNamespace(
        allowed_roots=[tmp_path],
        enable_open_item=False,
        search_scan_limit=500,
    )


def _patch_tool_runtime(
    monkeypatch: pytest.MonkeyPatch,
    *,
    failing_init_plugin: str | None = None,
    unhealthy_plugin: str | None = None,
) -> None:
    def make_plugin_class(plugin_name: str):
        class _Plugin:
            def __init__(self, **_kwargs: object) -> None:
                if plugin_name == failing_init_plugin:
                    raise RuntimeError(f"{plugin_name} init exploded")
                self._name = plugin_name

            @property
            def name(self) -> str:
                return self._name

            @property
            def description(self) -> str:
                return f"{plugin_name} description"

            @property
            def input_schema(self) -> dict[str, object]:
                return {}

            def execute(self, _arguments):
                return Success({"ok": True})

            def health_check(self):
                if plugin_name == unhealthy_plugin:
                    return Failure(
                        AgentError(
                            code=ErrorCode.DEPENDENCY,
                            message=f"{plugin_name} unhealthy",
                        )
                    )
                return Success({"ok": True})

        return _Plugin

    monkeypatch.setattr(
        "agent_host.adapters.tools.create_directory.CreateDirectoryPlugin",
        make_plugin_class("create_directory"),
    )
    monkeypatch.setattr(
        "agent_host.adapters.tools.open_item.OpenItemPlugin",
        make_plugin_class("open_item"),
    )
    monkeypatch.setattr(
        "agent_host.adapters.tools.read_document.ReadDocumentPlugin",
        make_plugin_class("read_document"),
    )
    monkeypatch.setattr(
        "agent_host.adapters.tools.planner.PlannerPlugin",
        make_plugin_class("planner"),
    )
    monkeypatch.setattr(
        "agent_host.adapters.tools.plan_ops.PlanOpsPlugin",
        make_plugin_class("plan_ops"),
    )
    monkeypatch.setattr(
        "agent_host.adapters.tools.apply_ops.ApplyOpsPlugin",
        make_plugin_class("apply_ops"),
    )
    monkeypatch.setattr(
        "agent_host.adapters.tools.browse_web.BrowseWebPlugin",
        make_plugin_class("browse_web"),
    )
    monkeypatch.setattr(
        "agent_host.adapters.tools.search_files.SearchFilesPlugin",
        make_plugin_class("search_files"),
    )
    monkeypatch.setattr(
        "agent_host.adapters.storage.in_memory_plan_store.InMemoryPlanStore",
        lambda: object(),
    )
    monkeypatch.setattr(
        "agent_host.planning.UnifiedPlanningEngine",
        lambda: object(),
    )


def test_build_strict_tool_executor_fails_when_required_plugin_init_breaks(
    tmp_path: Path,
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    _patch_tool_runtime(monkeypatch, failing_init_plugin="search_files")

    with pytest.raises(RuntimeError, match="Required plugin 'search_files' failed to initialize"):
        main_module._build_strict_tool_executor(_make_config(tmp_path), event_bus=None)


def test_build_strict_tool_executor_fails_when_required_plugin_is_unhealthy(
    tmp_path: Path,
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    _patch_tool_runtime(monkeypatch, unhealthy_plugin="browse_web")

    with pytest.raises(
        RuntimeError,
        match="Required plugin health checks failed: browse_web: health check failed",
    ):
        main_module._build_strict_tool_executor(_make_config(tmp_path), event_bus=None)
