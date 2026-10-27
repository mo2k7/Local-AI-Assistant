"""Pause after this step: a run (``run.pause``) or the owner's chat prompt (``prompt.pause``)
finishes the step it is on, then waits at the next step boundary until the owner continues
(``run.continue`` / ``prompt.continue``) or stops it. Time spent paused is not working time.
"""

from __future__ import annotations

import asyncio
from typing import Any

import pytest

from agent_host.contracts.ports.runs import RunEndedError
from agent_host.contracts.types.ipc_messages import IncomingRequest
from agent_host.contracts.types.result import Success
from agent_host.contracts.types.runs import RunBudget, RunEventKind, RunId, RunSpec, RunState
from agent_host.core.runs.executor import RunOutcome
from agent_host.core.runs.run_manager import RunHandle
from tests.unit.runs_harness import ModelCall, RecordingClient, RunHarness, call, text
from tests.unit.test_run_manager import _Clock, _Executor, _manager, _settle


class _Steps:
    """A run body: step 1 holds until released, then the boundary before step 2."""

    def __init__(self) -> None:
        self.release = asyncio.Event()
        self.reached_step_2 = False

    async def __call__(self, run: RunHandle) -> RunOutcome:
        await self.release.wait()
        await run.control.before_model_call(step=2, history=[])
        self.reached_step_2 = True
        return RunOutcome(RunState.DONE)


def _status_texts(manager: Any, run_id: RunId) -> list[str]:
    return [str(e.payload.get("text")) for e in manager._runs[run_id].events
            if e.kind is RunEventKind.STATUS]


@pytest.mark.asyncio
async def test_a_run_pauses_at_the_next_step_and_continues() -> None:
    steps, audit = _Steps(), []
    manager = _manager(_Executor(steps), audit=audit)
    run_id = await manager.start(RunSpec(task="Tidy Downloads"))
    await _settle(manager, run_id, RunState.WORKING)
    asked = await manager.pause(run_id)
    assert (asked.state, asked.reason) == (RunState.WORKING, "Pauses after this step")
    steps.release.set()
    await _settle(manager, run_id, RunState.PAUSED)
    assert manager.get(run_id).reason == "Paused after step 1"
    await asyncio.sleep(0.02)
    assert not steps.reached_step_2  # it waits at the boundary: no next model call
    resumed = await manager.continue_run(run_id)
    assert resumed.state is RunState.WORKING
    await _settle(manager, run_id, RunState.DONE)
    assert steps.reached_step_2
    assert _status_texts(manager, run_id)[-3:] == ["Pauses after this step", "Paused after step 1",
                                                    "Continued"]
    assert [name for name, _ in audit if name in {"run.pause", "run.continue"}] == [
        "run.pause", "run.continue"]


@pytest.mark.asyncio
async def test_continue_before_the_boundary_cancels_the_pause() -> None:
    steps = _Steps()
    manager = _manager(_Executor(steps))
    run_id = await manager.start(RunSpec(task="Tidy Downloads"))
    await _settle(manager, run_id, RunState.WORKING)
    await manager.pause(run_id)
    assert (await manager.continue_run(run_id)).reason == ""
    steps.release.set()
    await _settle(manager, run_id, RunState.DONE)
    assert "Paused after step 1" not in _status_texts(manager, run_id)


@pytest.mark.asyncio
async def test_stopping_a_paused_run_stops_it() -> None:
    steps = _Steps()
    manager = _manager(_Executor(steps))
    run_id = await manager.start(RunSpec(task="Tidy Downloads"))
    await _settle(manager, run_id, RunState.WORKING)
    await manager.pause(run_id)
    steps.release.set()
    await _settle(manager, run_id, RunState.PAUSED)
    await manager.stop(run_id)
    await _settle(manager, run_id, RunState.STOPPED)
    assert (manager.get(run_id).reason, steps.reached_step_2) == ("Stopped by you", False)


@pytest.mark.asyncio
async def test_time_spent_paused_is_not_counted_against_the_time_budget() -> None:
    clock = _Clock()

    async def body(run: RunHandle) -> RunOutcome:
        await run.control.before_model_call(step=2, history=[])  # parks here
        clock.mono += 3_000  # three more working seconds
        await run.control.before_model_call(step=3, history=[])
        return RunOutcome(RunState.DONE)

    manager = _manager(_Executor(body), clock=clock)
    run_id = await manager.start(RunSpec(task="Watch prices", budget=RunBudget(max_seconds=10)))
    await manager.pause(run_id)
    await _settle(manager, run_id, RunState.PAUSED)
    clock.mono += 3_600_000  # an hour on pause
    await manager.continue_run(run_id)
    await _settle(manager, run_id, RunState.DONE, RunState.NEEDS_YOU)
    assert manager.get(run_id).state is RunState.DONE  # 3 working seconds, not 3,603


@pytest.mark.asyncio
async def test_pause_and_continue_refuse_what_they_cannot_do() -> None:
    steps = _Steps()
    manager = _manager(_Executor(steps))
    run_id = await manager.start(RunSpec(task="Tidy Downloads"))
    await _settle(manager, run_id, RunState.WORKING)
    with pytest.raises(ValueError, match="Only a paused run can continue"):
        await manager.continue_run(run_id)
    await manager.pause(run_id)
    assert (await manager.pause(run_id)).reason == "Pauses after this step"  # once is enough
    steps.release.set()
    await manager.continue_run(run_id)
    await _settle(manager, run_id, RunState.DONE)
    with pytest.raises(RunEndedError):
        await manager.pause(run_id)


# -- the wire ------------------------------------------------------------------------------

class _Notes:
    def __init__(self) -> None:
        self.entered, self.release = asyncio.Event(), asyncio.Event()

    async def execute(self, arguments: dict[str, Any], *, ctx: Any) -> Any:
        self.entered.set()
        await self.release.wait()
        return Success({"ok": True, "output": "saved"})


def _notes_then_answer(c: ModelCall) -> dict[str, Any]:
    if not c.function_responses():
        return call("manage_notes", action="create", content="x")
    return text("All done.")


@pytest.mark.asyncio
async def test_run_pause_and_continue_over_ipc(monkeypatch, tmp_path) -> None:
    notes = _Notes()
    async with RunHarness(monkeypatch, tmp_path, _notes_then_answer,
                          plugins={"manage_notes": notes}) as h:
        run_id = (await h.call("run.start", {"task": "Summarize into a note"}))["run"]["id"]
        await asyncio.wait_for(notes.entered.wait(), 5)
        asked = await h.call("run.pause", {"id": run_id})
        assert (asked["run"]["state"], asked["run"]["reason"]) == ("working", "Pauses after this step")
        notes.release.set()
        await h.wait_for(lambda: h.run_manager.get(run_id).state is RunState.PAUSED)
        assert len(h.model_calls) == 1
        assert (await h.call("run.continue", {"id": run_id}))["run"]["state"] == "working"
        await h.wait_for(lambda: h.run_manager.get(run_id).state is RunState.DONE)
        assert len(h.model_calls) == 2
        again = await h.call("run.continue", {"id": run_id})
        assert again["error"]["data"]["reason"] == "not_in_flight"
        missing = await h.call("run.pause", {"id": "run-" + "0" * 32})
        assert missing["error"]["data"]["reason"] == "not_found"


_RID = "chat-pause-1"


def _pause_states(h: RunHarness) -> list[tuple[str, Any]]:
    return [(m["system"]["payload"]["state"], m["system"]["payload"]["step"])
            for m in h.client.sent if m.get("id") == _RID and m.get("type") == "system"
            and m["system"].get("domain") == "steer" and m["system"].get("action") == "pause"]


@pytest.mark.asyncio
async def test_a_chat_prompt_pauses_after_its_step_and_continues(monkeypatch, tmp_path) -> None:
    notes = _Notes()
    async with RunHarness(monkeypatch, tmp_path, _notes_then_answer,
                          plugins={"manage_notes": notes}) as h:
        await h.prompt(_RID, "Summarize this into a note")
        await asyncio.wait_for(notes.entered.wait(), 5)
        assert await h.call("prompt.pause", {"request_id": _RID}) == {"state": "requested"}
        notes.release.set()
        await h.wait_for(lambda: ("paused", 1) in _pause_states(h))
        await asyncio.sleep(0.05)
        assert len(h.model_calls) == 1 and not h.completed(_RID)
        assert await h.call("prompt.continue", {"request_id": _RID}) == {"state": "running"}
        await h.wait_for(lambda: h.completed(_RID))
        assert len(h.model_calls) == 2
        assert _pause_states(h) == [("requested", None), ("paused", 1), ("running", 1)]


@pytest.mark.asyncio
async def test_chat_pause_is_the_owners_and_only_while_it_runs(monkeypatch, tmp_path) -> None:
    notes = _Notes()
    async with RunHarness(monkeypatch, tmp_path, _notes_then_answer,
                          plugins={"manage_notes": notes}) as h:
        await h.prompt(_RID, "Summarize this into a note")
        await asyncio.wait_for(notes.entered.wait(), 5)
        other = await h.call("prompt.pause", {"request_id": _RID}, client=RecordingClient())
        assert other["error"]["data"]["reason"] == "not_owner"
        idle = await h.call("prompt.continue", {"request_id": _RID})
        assert idle["error"]["data"]["reason"] == "invalid_params"
        notes.release.set()
        await h.wait_for(lambda: h.completed(_RID))
        late = await h.call("prompt.pause", {"request_id": _RID})
        assert late["error"]["data"]["reason"] == "not_in_flight"


class _AtCompletion(RecordingClient):
    """The owner's window, pressing Pause and sending a correction the moment it hears the
    prompt ended, completed or failed (the tightest a real ⌘⌥P can be)."""

    def __init__(self, harness: RunHarness) -> None:
        super().__init__()
        self.harness = harness
        self.replies: list[dict[str, Any]] = []

    async def send(self, data: bytes) -> None:
        await super().send(data)
        message = self.sent[-1]
        ended = message.get("type") == "error" or (message.get("type"), message.get("status")) == (
            "status", "complete")
        if message.get("id") == _RID and ended and not self.replies:
            for method, params in (("prompt.pause", {"request_id": _RID}),
                                   ("prompt.steer", {"request_id": _RID, "text": "one more thing"})):
                self.replies.append(await self.harness.call(method, params, client=self))


def _notes_then_fail(c: ModelCall) -> dict[str, Any]:
    if not c.function_responses():
        return call("manage_notes", action="create", content="x")
    raise RuntimeError("the model call failed")


@pytest.mark.asyncio
@pytest.mark.parametrize("script", [_notes_then_answer, _notes_then_fail], ids=["complete", "error"])
async def test_a_prompt_that_said_it_ended_takes_no_more_control(monkeypatch, tmp_path, script) -> None:
    """Once the owner is told a prompt ended (complete, or an error), a pause or a correction
    is refused (not_in_flight): it was never accepted for a prompt with no step left. (Under
    load the completion's outbox bookkeeping left a window where both were still accepted.)"""
    notes = _Notes()
    notes.release.set()
    async with RunHarness(monkeypatch, tmp_path, script, plugins={"manage_notes": notes}) as h:
        h.client = owner = _AtCompletion(h)
        await h.prompt(_RID, "Summarize this into a note")
        await h.wait_for(lambda: len(owner.replies) == 2, timeout=30)
        assert [r.get("error", {}).get("data", {}).get("reason") for r in owner.replies] == [
            "not_in_flight", "not_in_flight"]
        assert _pause_states(h) == []  # no pause was ever announced for it


@pytest.mark.asyncio
async def test_stopping_a_paused_chat_prompt_ends_it(monkeypatch, tmp_path) -> None:
    notes = _Notes()
    async with RunHarness(monkeypatch, tmp_path, _notes_then_answer,
                          plugins={"manage_notes": notes}) as h:
        await h.prompt(_RID, "Summarize this into a note")
        await asyncio.wait_for(notes.entered.wait(), 5)
        await h.call("prompt.pause", {"request_id": _RID})
        notes.release.set()
        await h.wait_for(lambda: ("paused", 1) in _pause_states(h))
        await h.server.handlers["cancel"](
            IncomingRequest(id="cancel-1", method="cancel", params={"request_id": _RID}), h.client)

        async def ended() -> bool:
            reply = await h.call("prompt.continue", {"request_id": _RID})
            return reply.get("error", {}).get("data", {}).get("reason") == "not_in_flight"

        for _ in range(200):
            if await ended():
                break
            await asyncio.sleep(0.02)
        else:
            raise AssertionError("the paused prompt didn't end on Stop")
        assert len(h.model_calls) == 1  # it never went on to step 2
