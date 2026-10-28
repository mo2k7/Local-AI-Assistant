"""The shared blackboard: one notes page per workspace that runs post findings to."""

from __future__ import annotations

import json
import os
import stat
import time
from pathlib import Path
from typing import Any

import pytest

from agent_host.adapters.storage.blackboard_store import FileBlackboardStore
from agent_host.adapters.tools.blackboard.plugin import BlackboardPlugin
from agent_host.contracts.types.result import Success
from agent_host.observability import reset_request_context, set_request_context
from agent_host.system_prompt import build_system_prompt
from tests.unit.runs_harness import ModelCall, RunHarness, call, text

_SCHEMA = Path(__file__).resolve().parents[2] / "schemas" / "blackboard.json"


def test_blackboard_schema_validates():
    from agent_host.schema_validator import SchemaValidator
    validator = SchemaValidator(_SCHEMA.parent)
    validator.validate_tool_call("blackboard", {"action": "read"})
    validator.validate_tool_call("blackboard", {"action": "post", "text": "Found 3 bugs"})
    for bad in ({"action": "post"}, {"action": "post", "text": ""}, {"action": "erase"},
                {"action": "read", "workspace_id": "other"}, {"action": "post", "text": "x" * 4001}):
        with pytest.raises(Exception):
            validator.validate_tool_call("blackboard", bad)
    assert json.loads(_SCHEMA.read_text(encoding="utf-8"))["additionalProperties"] is False


def _plugin(tmp_path: Path, runs: dict[str, tuple[str, str]]) -> BlackboardPlugin:
    store = FileBlackboardStore(tmp_path / "memory" / "blackboard")
    return BlackboardPlugin(store=store, run_for=runs.get, clock=lambda: "14:05")


def _as(request_id: str, plugin: BlackboardPlugin, arguments: dict[str, Any]) -> dict[str, Any]:
    tokens = set_request_context(correlation_id="c", request_id=request_id, method="prompt")
    try:
        result = plugin.execute(arguments)
    finally:
        reset_request_context(tokens)
    assert isinstance(result, Success)
    return dict(result.value)


def test_post_then_read_round_trip_per_workspace(tmp_path):
    runs = {"run-a": ("research", "Compare laptop prices for the team"),
            "run-b": ("research", "Check warranty terms"),
            "run-c": ("code", "Fix the build")}
    plugin = _plugin(tmp_path, runs)
    assert _as("run-a", plugin, {"action": "read"})["text"] == ""
    posted = _as("run-a", plugin, {"action": "post", "text": "M4 Air is $999 at Apple"})
    assert posted["workspace_id"] == "research"
    _as("run-b", plugin, {"action": "post", "text": "AppleCare is 3 years"})
    shared = _as("run-b", plugin, {"action": "read"})["text"]
    assert "## Compare laptop prices for the team · 14:05\nM4 Air is $999 at Apple" in shared
    assert shared.index("M4 Air") < shared.index("AppleCare")
    assert _as("run-c", plugin, {"action": "read"})["text"] == ""  # other workspace


def test_chats_use_the_general_workspace(tmp_path):
    plugin = _plugin(tmp_path, {})
    _as("chat-1", plugin, {"action": "post", "text": "From a chat"})
    assert _as("", plugin, {"action": "read"})["workspace_id"] == "general"


def test_store_trims_oldest_entries_past_the_cap(tmp_path):
    store = FileBlackboardStore(tmp_path / "bb", max_bytes=600)
    for i in range(20):
        store.append("general", f"## Entry {i}\n" + "x" * 50 + "\n")
    text_ = store.read("general")
    assert len(text_.encode()) <= 600 and "## Entry 19" in text_ and "## Entry 0\n" not in text_


def test_store_files_are_private_and_names_are_safe(tmp_path):
    store = FileBlackboardStore(tmp_path / "bb")
    store.append("general", "## a\nb\n")
    path = tmp_path / "bb" / "general.md"
    assert stat.S_IMODE(os.stat(path).st_mode) == 0o600
    for bad in ("../x", "a/b", "", ".hidden"):
        with pytest.raises(ValueError):
            store.append(bad, "x")


def test_blackboard_routing_entry_present():
    schema = json.loads(_SCHEMA.read_text(encoding="utf-8"))
    tool = {"name": "blackboard", "description": schema["description"], "parameters": schema}
    prompt = build_system_prompt(tools=[tool])
    assert "`blackboard`" in prompt and "action=post" in prompt and "action=read" in prompt
    assert "blackboard" not in build_system_prompt(tools=[{"name": "files", "description": "f",
                                                           "parameters": {}}]).split(
        "TOOL ROUTING PLAYBOOK", 1)[1].split("TOOL CHOICE", 1)[0]


def test_owner_steering_is_explained_and_fenced_from_tool_output():
    prompt = build_system_prompt(tools=[{"name": "files", "description": "f", "parameters": {}}])
    assert "[Owner steering]" in prompt
    assert "tool result" in prompt.split("[Owner steering]", 1)[1][:600]


@pytest.mark.asyncio
async def test_workspace_comes_from_the_calling_run(monkeypatch, tmp_path):
    def script(c: ModelCall) -> dict[str, Any]:
        if not c.function_responses():
            return call("blackboard", action="post", text="Shared finding")
        return text("posted")

    async with RunHarness(monkeypatch, tmp_path, script) as h:
        run_id = (await h.call("run.start", {"task": "Summarize findings",
                                             "workspace_id": "laptops"}))["run"]["id"]
        await h.wait_for(lambda: h.run_manager.get(run_id).state.value == "done", timeout=10)
        page = tmp_path / "memory" / "blackboard" / "laptops.md"
        assert "Shared finding" in page.read_text(encoding="utf-8")
        response = h.model_calls[1].function_responses()[0]
        assert response["ok"] is True and response["output"]["workspace_id"] == "laptops"


@pytest.mark.asyncio
async def test_blackboard_store_is_inside_the_blocked_memory_root(monkeypatch, tmp_path):
    from agent_host.contracts.types.errors import ToolExecutionError

    def script(c: ModelCall) -> dict[str, Any]:
        return text("posted") if c.function_responses() else call(
            "blackboard", action="post", text="private finding")

    async with RunHarness(monkeypatch, tmp_path, script) as h:
        run_id = (await h.call("run.start", {"task": "Summarize"}))["run"]["id"]
        await h.wait_for(lambda: h.run_manager.get(run_id).state.value == "done", timeout=10)
        page = tmp_path / "memory" / "blackboard" / "general.md"
        assert page.exists()
        with pytest.raises(ToolExecutionError) as refused:  # files refuses the memory root (D-07)
            h.orchestrator._tool_executor.execute("files", {"action": "read", "path": str(page)})
        assert "block" in str(refused.value).lower() or "protected" in str(refused.value).lower()


def test_a_page_a_crash_left_half_written_is_cleared_and_a_fresh_one_kept(tmp_path):
    # A backend killed between writing the new page and renaming it leaves a hidden temp
    # (up to the page cap) in the memory root; nothing ever removed it.
    root = tmp_path / "blackboard"
    root.mkdir()
    stale, fresh = root / ".bb-dead1234.md", root / ".bb-live5678.md"
    stale.write_text("half a page", encoding="utf-8")
    fresh.write_text("another writer's page", encoding="utf-8")
    an_hour_ago = time.time() - 3600
    os.utime(stale, (an_hour_ago, an_hour_ago))
    FileBlackboardStore(root).append("general", "## Chat · 09:00\nfound it\n\n")
    assert not stale.exists()
    assert fresh.exists()  # a write in flight elsewhere is never pulled out from under it
    assert sorted(p.name for p in root.iterdir()) == [".bb-live5678.md", "general.md"]
