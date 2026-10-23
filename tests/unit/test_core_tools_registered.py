"""Startup diagnostics must agree with the tools the real composition registers.

The app treats a diagnostics ``status != "ok"`` as fatal at startup, so a renamed
or retired tool left in the core-tool list makes the app unusable (Lane B C1).
"""

import asyncio
import json
from pathlib import Path
from types import SimpleNamespace

import pytest

from agent_host.composition import _build_strict_tool_executor
from agent_host.config import Config
from agent_host.core.handlers import infrastructure
from agent_host.core.handlers.infrastructure import InfrastructureHandlers


def _real_executor(root: Path):
    config = Config(gemini_api_key="test", allowed_roots=[root])
    executor, _ = _build_strict_tool_executor(config, event_bus=None)
    return config, executor


def test_every_core_tool_is_registered_by_the_real_composition(tmp_path: Path) -> None:
    _, executor = _real_executor(tmp_path)
    registered = set(executor.list_plugins())
    assert infrastructure.CORE_TOOLS, "diagnostics must check at least one core tool"
    assert set(infrastructure.CORE_TOOLS) <= registered, (
        f"core tools {sorted(set(infrastructure.CORE_TOOLS) - registered)} are not registered"
    )
    assert "files" in infrastructure.CORE_TOOLS


def test_system_diagnostics_reports_tools_ready_on_real_registry(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    monkeypatch.setenv("GOOGLE_API_KEY", "diagnostics-key-not-real-0123456789")
    config, executor = _real_executor(tmp_path)
    handler = InfrastructureHandlers.__new__(InfrastructureHandlers)
    handler._tool_executor = executor
    handler._memory_manager = SimpleNamespace(list_sessions=lambda limit=1: [])
    handler._config = config
    sent: list[bytes] = []

    class Client:
        address = "diagnostics-test"

        async def send(self, payload: bytes) -> None:
            sent.append(payload)

    asyncio.run(handler.handle_system_diagnostics(SimpleNamespace(id="d1", params={}), Client()))
    assert len(sent) == 1
    message = json.loads(sent[0])
    payload = json.loads(message["result"]["content"])
    assert payload["errors"] == []
    assert payload["tools_ready"] is True
    assert payload["status"] == "ok"


def test_rate_limit_table_names_only_registered_tools(tmp_path: Path) -> None:
    from agent_host.tools.executor import ToolExecutor

    _, executor = _real_executor(tmp_path)
    table = set(ToolExecutor._RATE_LIMIT_MAX_CALLS)
    assert "files" in table
    assert table <= set(executor.list_plugins()), sorted(table - set(executor.list_plugins()))
