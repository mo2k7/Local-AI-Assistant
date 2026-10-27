"""A stopped run says who stopped it. Only the owner's own stop reads "Stopped by you"; a
cancel he never made (the backend shutting down or restarting under a working agent) says so
truthfully, and the run can still be resumed."""

from __future__ import annotations

import asyncio
from typing import Any

import pytest

from agent_host.contracts.types.result import Success
from agent_host.contracts.types.runs import RunId, RunSpec, RunState
from agent_host.core.runs.run_manager import RESTARTED_REASON
from tests.unit.runs_harness import ModelCall, RunHarness, call, text
from tests.unit.test_run_manager import _Executor, _manager, _settle


def test_the_restart_reason_is_not_the_owners() -> None:
    assert RESTARTED_REASON == "Stopped when the agent restarted"


async def _forever(run: Any) -> Any:
    await asyncio.Event().wait()


@pytest.mark.asyncio
async def test_a_cancel_nobody_asked_for_is_not_stopped_by_you() -> None:
    executor = _Executor(_forever)
    manager = _manager(executor)
    run_id = await manager.start(RunSpec(task="Tidy Downloads"))
    await _settle(manager, run_id, RunState.WORKING)
    driver = manager._runs[run_id].driver
    assert driver is not None
    driver.cancel()  # what a backend shutdown does to a working agent
    await _settle(manager, run_id, RunState.STOPPED)
    assert manager.get(run_id).reason == RESTARTED_REASON
    resumed = await manager.resume(run_id)  # Resume is offered
    assert resumed.state is not RunState.STOPPED


@pytest.mark.asyncio
async def test_the_owners_stop_still_says_stopped_by_you() -> None:
    manager = _manager(_Executor(_forever))
    run_id = await manager.start(RunSpec(task="Tidy Downloads"))
    await _settle(manager, run_id, RunState.WORKING)
    await manager.stop(run_id)
    await _settle(manager, run_id, RunState.STOPPED)
    assert manager.get(run_id).reason == "Stopped by you"


class _Holds:
    def __init__(self) -> None:
        self.entered, self.release = asyncio.Event(), asyncio.Event()

    async def execute(self, arguments: dict[str, Any], *, ctx: Any) -> Any:
        self.entered.set()
        await self.release.wait()
        return Success({"ok": True, "output": "saved"})


def _hold_then_answer(c: ModelCall) -> dict[str, Any]:
    if not c.function_responses():
        return call("manage_notes", action="create", content="x")
    return text("Done.")


@pytest.mark.asyncio
async def test_a_shutdown_cancel_of_the_runs_prompt_is_not_stopped_by_you(monkeypatch, tmp_path) -> None:
    """On the real backend: the run's prompt task is cancelled the way run_server's shutdown
    cancels every active prompt; the orchestrator answers -32800."""
    notes = _Holds()
    async with RunHarness(monkeypatch, tmp_path, _hold_then_answer, plugins={"manage_notes": notes}) as h:
        run_id = (await h.call("run.start", {"task": "Summarize this into a note"}))["run"]["id"]
        await asyncio.wait_for(notes.entered.wait(), 10)
        task = h.orchestrator._active_prompt_tasks[run_id]
        task.cancel()
        await h.wait_for(lambda: h.run_manager.get(run_id).state.value == "stopped", timeout=10)
        assert h.run_manager.get(run_id).reason == RESTARTED_REASON
        assert not h.run_manager._runs[RunId(run_id)].stop_reason  # nobody asked for it
