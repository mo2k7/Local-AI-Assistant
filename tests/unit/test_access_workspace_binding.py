"""Access modes reach the tools (agent environment E2): a prompt that names its workspace
(``workspace_id``) runs bound to it, and so does a run (its ``RunSpec.workspace_id``), so
the owner's mode for that workspace applies to every tool the task calls. A prompt that
names none stays unbound: today's cards, never a borrowed looser mode."""

from __future__ import annotations

import asyncio
import time
from typing import Any

import pytest

from agent_host.contracts.ports.access import current_workspace
from agent_host.contracts.types.result import Success
from agent_host.contracts.types.runs import RunSpec, RunState
from agent_host.core.runs.prompt_executor import PromptRunExecutor
from agent_host.core.runs.run_manager import RunManager
from agent_host.core.tool_scheduler import ConcurrencyGovernor, GovernorConfig
from tests.unit.runs_harness import ModelCall, RunHarness, call, text


class _Clock:
    def wall_ms(self) -> int:
        return time.time_ns() // 1_000_000

    def monotonic_ms(self) -> int:
        return time.monotonic_ns() // 1_000_000


class _SeesWorkspace:
    """A tool that records the workspace its call runs bound to."""

    def __init__(self) -> None:
        self.seen: list[str | None] = []

    async def execute(self, arguments: dict[str, Any], *, ctx: Any) -> Any:
        self.seen.append(current_workspace())
        return Success({"ok": True, "output": "Saved"})


def _note_then_answer(c: ModelCall) -> dict[str, Any]:
    if not c.function_responses():
        return call("manage_notes", action="create", content="x")
    return text("done")


@pytest.mark.asyncio
@pytest.mark.parametrize(("params", "expected"), [
    ({"workspace_id": "site"}, "site"),
    ({"workspace_id": "general"}, "general"),
    ({}, None),
])
async def test_a_chat_prompt_runs_bound_to_the_workspace_it_names(monkeypatch, tmp_path,
                                                                   params, expected) -> None:
    tool = _SeesWorkspace()
    async with RunHarness(monkeypatch, tmp_path, _note_then_answer,
                          plugins={"manage_notes": tool}) as h:
        await h.prompt("p1", "Save a note", **params)
        await h.wait_for(lambda: h.completed("p1"))
    assert tool.seen == [expected]
    assert current_workspace() is None  # the binding never leaks out of the prompt's task


@pytest.mark.asyncio
async def test_an_invalid_workspace_is_refused_before_anything_runs(monkeypatch, tmp_path) -> None:
    tool = _SeesWorkspace()
    async with RunHarness(monkeypatch, tmp_path, _note_then_answer,
                          plugins={"manage_notes": tool}) as h:
        await h.prompt("p1", "Save a note", workspace_id="../other")
        errors = h.sent_for("p1", "error")
    assert errors and "workspace_id" in str(errors[0]) and tool.seen == []


@pytest.mark.asyncio
async def test_a_run_is_bound_to_its_specs_workspace(monkeypatch, tmp_path) -> None:
    tool = _SeesWorkspace()
    async with RunHarness(monkeypatch, tmp_path, _note_then_answer,
                          plugins={"manage_notes": tool}) as h:
        orchestrator = h.orchestrator
        executor = PromptRunExecutor(
            handle_prompt=h.server.handlers["prompt"], handle_cancel=h.server.handlers["cancel"],
            memory=orchestrator._memory_manager, active_tasks=orchestrator._active_prompt_tasks)
        manager = RunManager(executor=executor, clock=_Clock(), requeue_delay_ms=50,
                             governor=ConcurrencyGovernor(GovernorConfig(baseline=4, floor=1,
                                                                         ceiling=4)))
        orchestrator._run_hooks = manager.hooks_for
        site = await manager.start(RunSpec(task="Save a note", workspace_id="site"), client=h.client)
        general = await manager.start(RunSpec(task="Save a note"), client=h.client)
        deadline = time.monotonic() + 10
        while {manager.get(site).state, manager.get(general).state} != {RunState.DONE}:
            assert time.monotonic() < deadline, "runs didn't finish"
            await asyncio.sleep(0.01)
    assert sorted(tool.seen, key=str) == ["general", "site"]
