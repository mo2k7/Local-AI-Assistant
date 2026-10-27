"""The ``skill`` tool, its routing entry, and the per-chat skill block (real server wiring)."""

from __future__ import annotations

import asyncio
import os
from pathlib import Path
from types import SimpleNamespace

import pytest

from agent_host import main as main_module
from agent_host.adapters.skills.library import FileSkillLibrary
from agent_host.adapters.skills.state_store import JsonSkillStateStore
from agent_host.adapters.tools.skill import SkillPlugin
from agent_host.contracts.types.skills import (
    SkillContext, SkillMode, SkillState, bind_skill_context, reset_skill_context,
)
from agent_host.core.skills.service import SkillService
from agent_host.ipc.protocol import IncomingRequest
from agent_host.schema_validator import SchemaValidator, ValidationFailedError
from agent_host.system_prompt import build_system_prompt
from agent_host.tools.executor import ToolExecutionError, ToolExecutor
from tests.unit.test_computer_use_task_approval import (  # shared harness
    _start,
    _status_complete,
    _stop,
    _wait_until,
    _stub_plan_mode_nlp_classifier,  # noqa: F401
    anyio_backend,  # noqa: F401
    server_harness,  # noqa: F401  (fixture re-export)
)

SCHEMAS = Path(__file__).resolve().parents[2] / "schemas"
ROUTING = ('- Use `skill` action="load" when the task matches a skill listed under SKILLS; '
           "load it before starting and follow it.")


class _Clock:
    def wall_ms(self) -> int:
        return 1

    def monotonic_ms(self) -> int:
        return 1


def _write(skills: Path, name: str, modes: str = "", files: dict[str, str] | None = None) -> None:
    folder = skills / name
    folder.mkdir(parents=True)
    extra = f"modes: {modes}\n" if modes else ""
    (folder / "SKILL.md").write_text(
        f"---\nname: {name}\ndescription: Use for {name} work.\n{extra}---\nSTEPS-{name}\n")
    for rel, text in (files or {}).items():
        (folder / rel).write_text(text)


def _trust(skills: Path, state: Path) -> None:
    """Approve every global skill's current hash, as an app import would."""
    records = FileSkillLibrary(skills, lambda: [], cache_ttl_s=0).records()
    JsonSkillStateStore(state).save(
        {r.meta.key: SkillState(approved_hash=r.meta.content_hash) for r in records})


@pytest.fixture
def plugin(tmp_path: Path) -> SkillPlugin:
    skills = tmp_path / "home" / ".aiagent" / "skills"
    _write(skills, "deploy", "[code]", {"checklist.md": "1. build"})
    _write(skills, "notes")
    _trust(skills, tmp_path / "state.json")
    service = SkillService(FileSkillLibrary(skills, lambda: [], cache_ttl_s=0),
                           JsonSkillStateStore(tmp_path / "state.json"), clock=_Clock())
    return SkillPlugin(service)


def test_skill_routing_entry_present() -> None:
    tools = SchemaValidator(SCHEMAS).get_all_tools_for_gemini()
    names = {tool["name"] for tool in tools}
    assert "skill" in names
    prompt = build_system_prompt(tools)
    assert ROUTING in prompt
    assert "never invent skill names" in prompt
    skill = next(tool for tool in tools if tool["name"] == "skill")
    assert "allOf" not in str(skill["parameters"])  # conditionals stay out of Gemini's copy


def test_skill_schema_requires_a_path_for_file() -> None:
    validator = SchemaValidator(SCHEMAS)
    assert validator.validate_tool_call("skill", {"action": "load", "name": "deploy"})
    with pytest.raises(ValidationFailedError):
        validator.validate_tool_call("skill", {"action": "file", "name": "deploy"})
    with pytest.raises(ValidationFailedError):
        validator.validate_tool_call("skill", {"action": "load", "name": "Bad Name"})


def test_skill_tool_load_and_file_via_executor(plugin: SkillPlugin) -> None:
    executor = ToolExecutor(plugins=[plugin])
    token = bind_skill_context(SkillContext(SkillMode.CODE))
    try:
        loaded = executor.execute("skill", {"action": "load", "name": "deploy"})
        assert loaded["ok"] and "STEPS-deploy" in loaded["output"]["instructions"]
        read = executor.execute("skill", {"action": "file", "name": "deploy",
                                          "path": "checklist.md"})
        assert read["output"]["text"] == "1. build"
        with pytest.raises(ToolExecutionError) as refused:
            executor.execute("skill", {"action": "file", "name": "deploy", "path": "../x"})
        assert "file list" in str(refused.value)
        with pytest.raises(ToolExecutionError) as missing:
            executor.execute("skill", {"action": "load", "name": "ghost"})
        assert 'No enabled skill named "ghost"' in str(missing.value)
    finally:
        reset_skill_context(token)


@pytest.mark.asyncio
async def test_skill_tool_reads_mode_from_context_in_worker_thread(plugin: SkillPlugin) -> None:
    token = bind_skill_context(SkillContext(SkillMode.CODE))
    try:
        result = await asyncio.to_thread(plugin.execute, {"action": "load", "name": "deploy"})
    finally:
        reset_skill_context(token)
    assert result.is_ok
    outside = await asyncio.to_thread(plugin.execute, {"action": "load", "name": "deploy"})
    assert not outside.is_ok  # assistant mode (the default) hides a code-only skill


# ---- real server wiring --------------------------------------------------------------


class _RecordingClient:
    """Fake GeminiClient: answers in text and records each first-turn system instruction."""

    instructions: list[str] = []

    def __init__(self, **kwargs: object) -> None:
        self.model_name = kwargs.get("model_name") or "gemini-test"
        self._client = SimpleNamespace(models=SimpleNamespace(
            embed_content=lambda **_k: SimpleNamespace(embeddings=[SimpleNamespace(values=[0.1] * 8)])))

    def resolve_text_model(self, requested_model: str | None = None) -> str:
        return requested_model or self.model_name

    @staticmethod
    def _supports_native_deep_think(model_name: str) -> bool:
        return False

    def send_prompt_with_tools(self, **kwargs: object) -> dict[str, object]:
        type(self).instructions.append(str(kwargs.get("system_instruction") or ""))
        return {"text": "Done."}

    def send_continuation(self, **kwargs: object) -> dict[str, object]:
        return {"text": "Done."}


@pytest.fixture
def harness(server_harness, monkeypatch):  # noqa: F811
    _RecordingClient.instructions = []
    monkeypatch.setattr(main_module, "GeminiClient", _RecordingClient)
    skills = Path(os.environ["HOME"]) / ".aiagent" / "skills"
    _write(skills, "deploy", "[code]")
    _trust(skills, Path(server_harness.config.audit_log_path).parent / "skills-state.json")
    return server_harness


async def _prompt(server, client, session_id: str, request_id: str, **params: object) -> None:
    await server.handlers["prompt"](IncomingRequest(
        id=request_id, method="prompt",
        params={"prompt": "ship it", "session_id": session_id, **params}), client)


@pytest.mark.anyio
async def test_prompt_carries_skill_block_for_chat_mode(harness) -> None:
    run_task, server, client, session_id = await _start(harness)
    try:
        # Deadlines, not paces: the second prompt to this chat first waits for the first one
        # to finish saving its turn (Session 6's handoff), all of it slow on a busy Mac.
        await _prompt(server, client, session_id, "req-code", skill_mode="code")
        await _wait_until(lambda: _status_complete(client, "req-code"), timeout=30,
                          what="code prompt")
        await _prompt(server, client, session_id, "req-asst")
        await _wait_until(lambda: _status_complete(client, "req-asst"), timeout=30,
                          what="assistant prompt")
        code, assistant = _RecordingClient.instructions[-2:]
        assert "## SKILLS" in code and "`deploy` (global): Use for deploy work." in code
        assert "(Code mode)" in code
        assert "`deploy`" not in assistant
    finally:
        await _stop(run_task)


@pytest.mark.anyio
async def test_invalid_skill_mode_rejected(harness) -> None:
    run_task, server, client, session_id = await _start(harness)
    try:
        await _prompt(server, client, session_id, "req-bad", skill_mode="chat")
        await _wait_until(lambda: any(m.get("id") == "req-bad" and m.get("type") == "error"
                                      for m in client.sent), what="error")
        error = next(m for m in client.sent if m.get("id") == "req-bad" and m["type"] == "error")
        assert "Invalid skill_mode: chat (expected: code, research, assistant)" in str(error)
        await _prompt(server, client, session_id, "req-many", skills=["a"] * 17)
        await _wait_until(lambda: any(m.get("id") == "req-many" and m.get("type") == "error"
                                      for m in client.sent), what="error")
    finally:
        await _stop(run_task)


@pytest.mark.anyio
async def test_skill_ipc_is_registered_on_the_real_server(harness) -> None:
    run_task, server, client, _ = await _start(harness)
    client.is_local_owner = True  # the Mac app's own loopback connection
    try:
        assert {"skill.list", "skill.get", "skill.decide", "skill.import_preview"} <= set(
            server.handlers)
        await server.handlers["skill.list"](
            IncomingRequest(id="req-skills", method="skill.list", params={}), client)
        await _wait_until(lambda: any(m.get("id") == "req-skills" for m in client.sent),
                          what="skill.list reply")
        reply = next(m for m in client.sent if m.get("id") == "req-skills")
        import json as _json
        [skill] = _json.loads(reply["result"]["content"])["skills"]
        assert skill["name"] == "deploy" and skill["status"] == "enabled"
    finally:
        await _stop(run_task)


@pytest.mark.anyio
@pytest.mark.parametrize("startup", ["plain", "slow_restore", "late_inbox"])
async def test_a_background_run_reports_in_the_inbox(harness, monkeypatch, startup: str) -> None:
    """Session 2 acceptance on the real server: run.start → run.background → the result
    reaches inbox.list. slow_restore: the Inbox's startup load is still running (a busy Mac;
    seen at load 195), so the run is moved, and ends, before the Inbox watches. late_inbox:
    the backend is still starting the services before the Inbox (seen at load 143). Both once
    came back "stopped" (read back as "the app quit") although the run was done."""
    import json as _json
    import time as _time

    from agent_host.adapters.background.inbox_store import JsonInboxStore
    from agent_host.core.background.service import BackgroundService

    if startup == "late_inbox":
        start = BackgroundService.start

        async def late_start(self):  # type: ignore[no-untyped-def]
            await asyncio.sleep(1.0)  # the mission and usage stores start first
            await start(self)

        monkeypatch.setattr(BackgroundService, "start", late_start)
    if startup == "slow_restore":
        load = JsonInboxStore.load

        def slow_load(self):  # type: ignore[no-untyped-def]
            _time.sleep(1.0)  # in its worker thread, as the real load runs
            return load(self)

        monkeypatch.setattr(JsonInboxStore, "load", slow_load)
    # The slow variants go in mid-startup on purpose: the Inbox must be robust to it.
    run_task, server, client, _ = await _start(harness, mid_startup=startup != "plain")
    client.is_local_owner = True

    async def call(request_id: str, method: str, **params: object) -> dict:
        await server.handlers[method](IncomingRequest(id=request_id, method=method,
                                                      params=params), client)
        await _wait_until(lambda: any(m.get("id") == request_id for m in client.sent),
                          what=method)
        reply = next(m for m in client.sent if m.get("id") == request_id)
        assert reply.get("type") == "result", reply
        return _json.loads(reply["result"]["content"])

    try:
        started = await call("req-start", "run.start", task="Ship the build",
                             skill_mode="code")
        run_id = started["run"]["id"]
        moved = await call("req-bg", "run.background", id=run_id)
        assert moved["run"]["background"] is True

        async def inbox() -> dict:
            return await call(f"req-list-{len(client.sent)}", "inbox.list")

        deadline = asyncio.get_running_loop().time() + 10
        while True:
            listed = await inbox()
            results = [i for i in listed["items"] if i["run_id"] == run_id]
            if results:
                break
            assert asyncio.get_running_loop().time() < deadline, listed
            await asyncio.sleep(0.05)
        [item] = results
        assert item["kind"] == "result" and item["background"] is True
        assert item["result"]["outcome"] == "done"
        # The run's own skill_mode reaches its prompt once Session 1's executor forwards it
        # (feat/runs-steering f07c861); the prompt-param contract is pinned above.
    finally:
        await _stop(run_task)
