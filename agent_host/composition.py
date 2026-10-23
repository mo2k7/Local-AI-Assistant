"""Composition-root builders for the tool plugins (used by main.py).

Extracted from main.py to keep the entry point compact; both builders fail
closed on any plugin init or health problem."""

from __future__ import annotations

from pathlib import Path
from typing import Any

from agent_host.config import Config
from agent_host.tools.executor import ToolExecutor


def _build_strict_tool_executor(
    config: Config,
    event_bus: Any,
    *,
    circuit_breaker: Any | None = None,
    idempotency_store: Any | None = None,
    operation_journal: Any | None = None,
) -> tuple[ToolExecutor, list[Path]]:
    """Build the required sync tool plugins and fail closed on any startup issue."""
    from agent_host.adapters.tools.create_directory import CreateDirectoryPlugin
    from agent_host.adapters.tools.open_item import OpenItemPlugin
    from agent_host.adapters.tools.read_document import ReadDocumentPlugin
    from agent_host.adapters.tools.planner import PlannerPlugin
    from agent_host.adapters.tools.plan_ops import PlanOpsPlugin
    from agent_host.adapters.tools.apply_ops import ApplyOpsPlugin
    from agent_host.adapters.tools.browse_web import BrowseWebPlugin
    from agent_host.adapters.tools.search_files import SearchFilesPlugin
    from agent_host.adapters.tools.computer_use.plugin import ComputerUsePlugin
    from agent_host.adapters.storage.in_memory_plan_store import InMemoryPlanStore
    from agent_host.planning import (
        UnifiedPlanningEngine,
        UnifiedPlanningSecurityError,
        UnifiedPlanningUnavailableError,
    )

    try:
        planner_engine = UnifiedPlanningEngine()
    except (UnifiedPlanningUnavailableError, UnifiedPlanningSecurityError) as exc:
        raise RuntimeError(
            f"Secure unified-planning engine initialization failed: {exc}"
        ) from exc

    plan_store = InMemoryPlanStore()
    roots_list = [
        root.expanduser().resolve(strict=False) for root in config.allowed_roots
    ]
    roots_list = list(dict.fromkeys(roots_list))

    plugin_specs: list[tuple[str, Any, dict[str, Any]]] = [
        ("create_directory", CreateDirectoryPlugin, {"allowed_roots": roots_list}),
        (
            "open_item",
            OpenItemPlugin,
            {"allowed_roots": roots_list, "enable": config.enable_open_item},
        ),
        ("read_document", ReadDocumentPlugin, {"allowed_roots": roots_list}),
        (
            "planner",
            PlannerPlugin,
            {
                "planner_engine": planner_engine,
                "plan_store": plan_store,
                "allowed_roots": roots_list,
            },
        ),
        (
            "plan_ops",
            PlanOpsPlugin,
            {
                "planner_engine": planner_engine,
                "plan_store": plan_store,
                "allowed_roots": roots_list,
            },
        ),
        (
            "apply_ops",
            ApplyOpsPlugin,
            {
                "plan_store": plan_store,
                "allowed_roots": roots_list,
                "enable_open_item": config.enable_open_item,
                "operation_journal": operation_journal,
            },
        ),
        ("browse_web", BrowseWebPlugin, {}),
        (
            "search_files",
            SearchFilesPlugin,
            {
                "allowed_roots": roots_list,
                "search_scan_limit": max(200, int(config.search_scan_limit)),
            },
        ),
        ("computer_use", ComputerUsePlugin, {}),
    ]

    plugins: list[Any] = []
    expected_plugin_names: list[str] = []
    for plugin_name, plugin_cls, kwargs in plugin_specs:
        try:
            plugin = plugin_cls(**kwargs)
        except Exception as exc:
            raise RuntimeError(
                f"Required plugin '{plugin_name}' failed to initialize: {exc}"
            ) from exc
        plugins.append(plugin)
        expected_plugin_names.append(plugin_name)

    tool_executor = ToolExecutor(
        plugins=plugins,
        event_bus=event_bus,
        circuit_breaker=circuit_breaker,
        idempotency_store=idempotency_store,
    )
    registered_plugin_names = set(tool_executor.list_plugins())
    missing_plugins = [
        plugin_name
        for plugin_name in expected_plugin_names
        if plugin_name not in registered_plugin_names
    ]
    if missing_plugins:
        raise RuntimeError(
            "Required plugins were not registered: " + ", ".join(sorted(missing_plugins))
        )

    health_status = tool_executor.get_health_status()
    unhealthy_plugins = {
        plugin_name: health_status.get(plugin_name, {}).get("error") or "health check failed"
        for plugin_name in expected_plugin_names
        if not health_status.get(plugin_name, {}).get("ok")
    }
    if unhealthy_plugins:
        details = ", ".join(
            f"{name}: {reason}" for name, reason in sorted(unhealthy_plugins.items())
        )
        raise RuntimeError(f"Required plugin health checks failed: {details}")

    return tool_executor, roots_list


def _build_async_plugins() -> dict[str, Any]:
    """Build async tool plugins and fail closed on duplicate or broken plugins."""
    from agent_host.adapters.tools.manage_notes import ManageNotesPlugin
    from agent_host.adapters.tools.generate_image import GenerateImagePlugin
    from agent_host.adapters.tools.read_screen import ReadScreenPlugin

    async_plugins: dict[str, Any] = {}
    for plugin_cls in (ManageNotesPlugin, GenerateImagePlugin, ReadScreenPlugin):
        try:
            plugin = plugin_cls()
        except Exception as exc:
            raise RuntimeError(
                f"Required async plugin '{plugin_cls.__name__}' failed to initialize: {exc}"
            ) from exc
        if plugin.name in async_plugins:
            raise RuntimeError(f"Duplicate async plugin registration: {plugin.name}")
        async_plugins[plugin.name] = plugin

    return async_plugins


def build_approval_wiring(
    ipc_bridge: Any, pending_tool_confirmations: dict, *, timeout_s: float
) -> tuple[Any, dict[str, tuple[str, bool]], Any]:
    """Owner approvals (T0): the port, its shared answer table and the per-action
    request_permission classifier. Tools register their classes on the classifier."""
    from agent_host.adapters.ipc_approval import IPCApprovalPort, PluginPermissionClassifier

    approval_responses: dict[str, tuple[str, bool]] = {}
    port = IPCApprovalPort(
        ipc_bridge, pending_tool_confirmations, approval_responses, timeout_s=timeout_s
    )
    return port, approval_responses, PluginPermissionClassifier()
