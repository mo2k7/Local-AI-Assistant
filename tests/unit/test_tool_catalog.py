"""The executable catalog must match the intentionally supported tools."""

from pathlib import Path

import pytest

from agent_host import main as main_module
from agent_host.composition import _build_async_plugins, _build_strict_tool_executor
from agent_host.config import Config
from agent_host.ipc.protocol import IncomingRequest
from agent_host.schema_validator import SchemaValidator
from agent_host.tools.executor import ToolExecutor
from tests.unit.test_computer_use_task_approval import (
    _ComputerUseCallingClient,
    _start,
    _stop,
    _stub_plan_mode_nlp_classifier,  # noqa: F401
    _wait_until,
    server_harness,  # noqa: F401
)


def test_generate_image_absent(tmp_path: Path, schemas_dir: Path) -> None:
    """Removed image generation must not be advertised or executable."""
    validator = SchemaValidator(schemas_dir)
    config = Config(gemini_api_key="test", allowed_roots=[tmp_path])
    executor, _ = _build_strict_tool_executor(config, event_bus=None)
    advertised = {tool["name"] for tool in validator.get_all_tools_for_gemini()}
    registered = set(executor.list_plugins()) | set(_build_async_plugins())
    assert "generate_image" not in advertised
    assert "generate_image" not in registered


@pytest.mark.asyncio
async def test_planner_absent_and_plan_mode_starts(
    server_harness,  # noqa: F811
    monkeypatch: pytest.MonkeyPatch,
    schemas_dir: Path,  # noqa: F811
) -> None:
    """Plan Mode must reach discovery without a hidden planner bootstrap call."""
    monkeypatch.setenv("AI_AGENT_PLAN_MODE_CLARIFICATION_REQUIRED", "0")
    executed: list[str] = []
    original_execute = ToolExecutor.execute

    def record_execute(self, tool_name, arguments):
        executed.append(tool_name)
        return original_execute(self, tool_name, arguments)

    class DiscoveryClient(_ComputerUseCallingClient):
        def send_prompt_with_tools(self, **_kwargs):
            return {
                "function_call": {"name": "files", "args": {"action": "find", "query": "probe"}}
            }

    monkeypatch.setattr(main_module, "GeminiClient", DiscoveryClient)
    monkeypatch.setattr(ToolExecutor, "execute", record_execute)
    run_task, server, client, session_id = await _start(server_harness)
    try:
        await server.handlers["prompt"](
            IncomingRequest(
                id="catalog-plan-discovery",
                method="prompt",
                params={
                    "prompt": "Find my probe files and plan their organization",
                    "session_id": session_id,
                    "execution_mode": "plan",
                },
            ),
            client,
        )
        await _wait_until(lambda: "files" in executed, what="Plan Mode discovery")
        assert "planner" not in executed
        advertised = SchemaValidator(schemas_dir).get_all_tools_for_gemini()
        assert "planner" not in {tool["name"] for tool in advertised}
        executor, _ = _build_strict_tool_executor(server_harness.config, event_bus=None)
        assert "planner" not in executor.list_plugins()
    finally:
        await _stop(run_task)


def test_retired_langgraph_flag_is_ignored(monkeypatch: pytest.MonkeyPatch) -> None:
    """An old environment setting cannot revive the removed execution path."""
    monkeypatch.setenv("GOOGLE_API_KEY", "test")
    monkeypatch.setenv("AI_AGENT_USE_LANGGRAPH", "true")
    assert not getattr(Config.from_env(), "use_langgraph", False)


def test_image_timeout_compatibility_fields_removed() -> None:
    """Image generation is gone; no config or timeout field may still carry its budget."""
    import dataclasses

    from agent_host.core.reliability import TimeoutBudget

    assert "image_timeout_seconds" not in {f.name for f in dataclasses.fields(Config)}
    assert "image_timeout_seconds" not in {f.name for f in dataclasses.fields(TimeoutBudget)}
