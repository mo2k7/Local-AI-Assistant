"""Steering semantics end to end: run.* → RunManager → orchestrator → the model (brief 1B)."""

from __future__ import annotations

import asyncio
import threading
from typing import Any

import pytest

from agent_host.contracts.types.result import Success
from agent_host.core.runs.control import INTERRUPTED_TEXT, PINNED_RULES_HEADER
from agent_host.ipc.protocol import IncomingRequest
from tests.unit.runs_harness import ModelCall, RunHarness, call, text


class _Notes:
    """A tool step the test can hold open (asyncio side)."""

    def __init__(self, *, hold: bool = True) -> None:
        self.entered, self.release = asyncio.Event(), asyncio.Event()
        self.calls = 0
        if not hold:
            self.release.set()

    async def execute(self, arguments: dict[str, Any], *, ctx: Any) -> Any:
        self.calls += 1
        self.entered.set()
        await self.release.wait()
        return Success({"ok": True, "output": "saved"})


def _notes_call() -> dict[str, Any]:
    return call("manage_notes", action="create", content="x")


async def _start(h: RunHarness, task: str) -> str:
    run_id = (await h.call("run.start", {"task": task}))["run"]["id"]
    await h.call("run.subscribe", {"id": run_id})
    return run_id


async def _done(h: RunHarness, run_id: str, state: str = "done") -> None:
    await h.wait_for(lambda: h.run_manager.get(run_id).state.value == state, timeout=10)


def _statuses(h: RunHarness, run_id: str, steer_id: str) -> list[tuple[str, Any]]:
    return [(m["system"]["payload"]["status"], m["system"]["payload"]["step"])
            for m in h.client.sent if m.get("id") == run_id and m.get("type") == "system"
            and m["system"].get("action") == "steer_status"
            and m["system"]["payload"]["steer_id"] == steer_id]


async def _steer(h: RunHarness, run_id: str, note: str, how: str) -> str:
    return (await h.call("run.steer", {"id": run_id, "text": note, "how": how}))["steer_id"]


@pytest.mark.asyncio
async def test_steer_injected_at_next_tool_boundary_not_mid_stream(monkeypatch, tmp_path):
    streaming, release = threading.Event(), threading.Event()

    def script(c: ModelCall) -> dict[str, Any]:
        if c.index == 1:
            streaming.set()
            release.wait(5)  # the model is mid-stream while the owner types
            return _notes_call()
        return text("done")

    async with RunHarness(monkeypatch, tmp_path, script,
                          plugins={"manage_notes": _Notes(hold=False)}) as h:
        run_id = await _start(h, "Summarize the notes")
        await asyncio.to_thread(streaming.wait, 5)
        await _steer(h, run_id, "Only the last week", "next_step")
        release.set()
        await _done(h, run_id)
        first, second = h.model_calls[:2]
        note = "[Owner steering] Only the last week"
        assert note not in first.user_texts()
        assert second.user_texts()[-1] == note


@pytest.mark.asyncio
async def test_interrupt_cancels_current_tool_then_injects(monkeypatch, tmp_path):
    notes = _Notes()

    def script(c: ModelCall) -> dict[str, Any]:
        return _notes_call() if c.index == 1 else text("done")

    async with RunHarness(monkeypatch, tmp_path, script, plugins={"manage_notes": notes}) as h:
        run_id = await _start(h, "Summarize the notes")
        await asyncio.wait_for(notes.entered.wait(), 5)
        steer_id = await _steer(h, run_id, "Stop, use the archive", "interrupt")
        await _done(h, run_id)
        second = h.model_calls[1]
        assert {"ok": False, "output": INTERRUPTED_TEXT} in second.function_responses()
        assert second.user_texts()[-1] == "[Owner steering] Stop, use the archive"
        assert _statuses(h, run_id, steer_id) == [
            ("sent", None), ("interrupted", None), ("applied", 2)]


@pytest.mark.asyncio
async def test_interrupt_stops_a_running_shell_command_through_its_stop_path(
        monkeypatch, tmp_path):
    def script(c: ModelCall) -> dict[str, Any]:
        return call("shell", action="run", command="pwd") if c.index == 1 else text("ok")

    async with RunHarness(monkeypatch, tmp_path, script) as h:
        await h.server.handlers["device.register"](IncomingRequest(
            id="req-dev", method="device.register",
            params={"device_id": "mac-1", "platform": "macOS", "device_name": "Mac",
                    "app_version": "1.0",
                    "capabilities": ["shell", "shell.install_protection.v1"]}), h.client)
        run_id = await _start(h, "Summarize the folder")

        def shell(action: str) -> list[dict[str, Any]]:
            return [m["system"]["payload"] for m in h.client.sent
                    if m.get("id") == run_id and m.get("type") == "system"
                    and m["system"].get("domain") == "shell" and m["system"]["action"] == action]

        await h.wait_for(lambda: bool(shell("run")))
        await _steer(h, run_id, "Never mind, skip the scan", "interrupt")
        await h.wait_for(lambda: bool(shell("stop")))  # the app's Ctrl-C for that command
        assert shell("stop")[0]["run_id"] == shell("run")[0]["run_id"]
        await h.wait_for(lambda: len(h.model_calls) >= 2, timeout=10)
        assert h.model_calls[1].user_texts()[-1] == "[Owner steering] Never mind, skip the scan"
        await h.call("run.stop", {"id": run_id})


@pytest.mark.asyncio
async def test_queue_waits_for_turn_end(monkeypatch, tmp_path):
    notes = _Notes()

    def script(c: ModelCall) -> dict[str, Any]:
        return _notes_call() if c.index == 1 else text(f"answer {c.index}")

    async with RunHarness(monkeypatch, tmp_path, script, plugins={"manage_notes": notes}) as h:
        run_id = await _start(h, "Summarize the notes")
        await asyncio.wait_for(notes.entered.wait(), 5)
        steer_id = await _steer(h, run_id, "Then add a table", "queue")
        notes.release.set()
        await _done(h, run_id)
        note = "[Owner steering] Then add a table"
        assert note not in h.model_calls[1].user_texts()  # not at the tool boundary
        assert h.model_calls[2].user_texts()[-1] == note   # after the turn's answer
        assert _statuses(h, run_id, steer_id) == [("sent", None), ("queued", None), ("applied", 3)]


@pytest.mark.asyncio
async def test_pinned_rule_present_in_every_following_model_call(monkeypatch, tmp_path):
    first, second = _Notes(), _Notes()
    plugins = iter([first, second])
    current: dict[str, _Notes] = {}

    class Router:
        async def execute(self, arguments: dict[str, Any], *, ctx: Any) -> Any:
            current["notes"] = next(plugins)
            return await current["notes"].execute(arguments, ctx=ctx)

    def script(c: ModelCall) -> dict[str, Any]:
        return _notes_call() if c.index <= 2 else text("done")

    async with RunHarness(monkeypatch, tmp_path, script, plugins={"manage_notes": Router()}) as h:
        run_id = await _start(h, "Summarize the notes")
        await asyncio.wait_for(first.entered.wait(), 5)
        rule_id = (await h.call("run.pin", {"id": run_id, "rule": "Don't touch tests"}))["rule_id"]
        first.release.set()
        await asyncio.wait_for(second.entered.wait(), 5)
        await h.call("run.unpin", {"id": run_id, "rule_id": rule_id})
        second.release.set()
        await _done(h, run_id)
        block = f"{PINNED_RULES_HEADER}\n- Don't touch tests"
        calls = h.model_calls
        assert block not in calls[0].system_instruction
        assert block in calls[1].system_instruction
        assert block not in calls[2].system_instruction


@pytest.mark.asyncio
async def test_steer_status_sent_then_applied_at_boundary(monkeypatch, tmp_path):
    notes = _Notes()

    def script(c: ModelCall) -> dict[str, Any]:
        return _notes_call() if c.index == 1 else text("done")

    async with RunHarness(monkeypatch, tmp_path, script, plugins={"manage_notes": notes}) as h:
        run_id = await _start(h, "Summarize the notes")
        await asyncio.wait_for(notes.entered.wait(), 5)
        steer_id = await _steer(h, run_id, "Be brief", "next_step")
        assert _statuses(h, run_id, steer_id) == [("sent", None)]
        notes.release.set()
        await _done(h, run_id)
        assert _statuses(h, run_id, steer_id) == [("sent", None), ("applied", 2)]


@pytest.mark.asyncio
async def test_steer_after_run_end_reports_dropped(monkeypatch, tmp_path):
    notes = _Notes()

    def script(c: ModelCall) -> dict[str, Any]:
        return _notes_call()

    async with RunHarness(monkeypatch, tmp_path, script, plugins={"manage_notes": notes}) as h:
        run_id = await _start(h, "Summarize forever")
        await asyncio.wait_for(notes.entered.wait(), 5)
        steer_id = await _steer(h, run_id, "Add dates", "next_step")
        await h.call("run.stop", {"id": run_id})
        await _done(h, run_id, "stopped")
        await h.wait_for(lambda: ("dropped", None) in _statuses(h, run_id, steer_id))
        late = await h.call("run.steer", {"id": run_id, "text": "too late", "how": "queue"})
        assert late["error"]["data"]["reason"] == "not_in_flight"


@pytest.mark.asyncio
async def test_next_step_steer_pending_at_final_answer_continues_the_run(monkeypatch, tmp_path):
    answering, release = threading.Event(), threading.Event()

    def script(c: ModelCall) -> dict[str, Any]:
        if c.index == 1:
            answering.set()
            release.wait(5)
            return text("Here is the summary.")
        return text("Here is the summary, in French.")

    async with RunHarness(monkeypatch, tmp_path, script) as h:
        run_id = await _start(h, "Summarize the plan")
        await asyncio.to_thread(answering.wait, 5)
        await _steer(h, run_id, "In French please", "next_step")
        release.set()
        await _done(h, run_id)
        assert len(h.model_calls) == 2
        assert h.model_calls[1].user_texts()[-1] == "[Owner steering] In French please"


@pytest.mark.asyncio
async def test_steer_to_a_run_in_computer_use_reaches_the_live_session(monkeypatch, tmp_path):
    from agent_host.core.handlers.infrastructure import InfrastructureHandlers
    from agent_host.core.orchestrator import PromptOrchestrator

    in_session, finish = asyncio.Event(), asyncio.Event()
    steered: list[str] = []

    async def launch(self: Any, **kwargs: Any) -> dict[str, Any]:
        in_session.set()
        await finish.wait()
        return {"ok": True, "output": "Done on screen", "steps": 2}

    monkeypatch.setattr(InfrastructureHandlers, "run_computer_session", launch)
    monkeypatch.setattr(InfrastructureHandlers, "steer_live_computer",
                        lambda self, note: steered.append(note) or True)
    monkeypatch.setattr(PromptOrchestrator, "_computer_use_unsupported_reason", lambda *_: None)

    def script(c: ModelCall) -> dict[str, Any]:
        return call("computer_use", task="Open Notes") if c.index == 1 else text("ok")

    async with RunHarness(monkeypatch, tmp_path, script) as h:
        run_id = await _start(h, "Summarize on screen")
        await h.wait_for(lambda: h.run_manager.get(run_id).approvals_waiting == 1)
        await h.server.handlers["tool.confirm"](IncomingRequest(
            id="ok", method="tool.confirm", params={"request_id": run_id, "approved": True}),
            h.client)
        await asyncio.wait_for(in_session.wait(), 5)
        steer_id = await _steer(h, run_id, "Use the Work folder", "next_step")
        assert steered == ["Use the Work folder"]
        assert _statuses(h, run_id, steer_id)[-1][0] == "applied"
        finish.set()
        await _done(h, run_id)
        assert "[Owner steering] Use the Work folder" not in h.model_calls[1].user_texts()
