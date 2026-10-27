"""The orchestrator consults a run's hooks at step boundaries (and only there)."""

from __future__ import annotations

import asyncio
import threading
from typing import Any

import pytest
from google.genai import types

from agent_host.contracts.types.result import Success
from agent_host.contracts.types.runs import RunId, SteerHow
from agent_host.core.orchestrator import inject_owner_notes
from agent_host.core.runs.control import INTERRUPTED_TEXT, PINNED_RULES_HEADER, RunControl
from tests.unit.runs_harness import ModelCall, RunHarness, call, text

_RID = "run-" + "c" * 32


class _Clock:
    def wall_ms(self) -> int:
        return 1

    def monotonic_ms(self) -> int:
        return 1


def _control() -> RunControl:
    return RunControl(RunId(_RID), emit=lambda *_: None, clock=_Clock())


def _attach(h: RunHarness, control: RunControl | None) -> None:
    hooks = {} if control is None else {_RID: control}
    h.orchestrator._run_hooks = hooks.get


def _note_call() -> dict[str, Any]:
    return call("manage_notes", action="create", content="fixture")


@pytest.mark.asyncio
async def test_no_hooks_means_the_first_call_is_unchanged(monkeypatch, tmp_path):
    def script(c: ModelCall) -> dict[str, Any]:
        return text("done")

    async with RunHarness(monkeypatch, tmp_path, script) as h:
        _attach(h, None)
        await h.prompt(_RID, "Say hi")
        await h.wait_for(lambda: h.completed(_RID))
        assert h.model_calls[0].kind == "first" and h.model_calls[0].prompt
        assert all(PINNED_RULES_HEADER not in c.system_instruction for c in h.model_calls)


@pytest.mark.asyncio
async def test_boundary_runs_before_every_model_call_including_the_first(monkeypatch, tmp_path):
    steps: list[int] = []

    async def gate(step: int) -> None:
        steps.append(step)

    control = RunControl(RunId(_RID), emit=lambda *_: None, clock=_Clock(), gate=gate)
    control.steer("Prefer short answers", SteerHow.NEXT_STEP)

    def script(c: ModelCall) -> dict[str, Any]:
        return _note_call() if c.index == 1 else text("done")

    plugin = _NotesPlugin()
    async with RunHarness(monkeypatch, tmp_path, script, plugins={"manage_notes": plugin}) as h:
        _attach(h, control)
        await h.prompt(_RID, "Summarize this into a note")
        await h.wait_for(lambda: h.completed(_RID))
        first, second = h.model_calls
        assert first.kind == "continuation"  # runs always send their whole conversation
        assert first.user_texts()[-1] == "[Owner steering] Prefer short answers"
        assert "Summarize this into a note" in first.task_text
        assert steps == [1, 2]
        assert [c.label for c in control.checkpoints] == ["After manage_notes"]
        assert control.history is not None and len(control.history) >= 3


@pytest.mark.asyncio
async def test_pinned_block_is_appended_to_the_system_instruction_of_each_call(
        monkeypatch, tmp_path):
    control = _control()

    def script(c: ModelCall) -> dict[str, Any]:
        if c.index == 1:
            control.pin("Don't touch tests")  # pinned mid-run, before call 2
            return _note_call()
        return text("done")

    async with RunHarness(monkeypatch, tmp_path, script,
                          plugins={"manage_notes": _NotesPlugin()}) as h:
        _attach(h, control)
        await h.prompt(_RID, "Summarize this into a note")
        await h.wait_for(lambda: h.completed(_RID))
        first, second = h.model_calls
        assert PINNED_RULES_HEADER not in first.system_instruction
        assert second.system_instruction.endswith(
            f"{PINNED_RULES_HEADER}\n- Don't touch tests")


@pytest.mark.asyncio
async def test_step_interrupted_tool_becomes_a_tool_result_and_the_loop_continues(
        monkeypatch, tmp_path):
    control = _control()
    plugin = _NotesPlugin(block=True)

    def script(c: ModelCall) -> dict[str, Any]:
        return _note_call() if c.index == 1 else text("done")

    async with RunHarness(monkeypatch, tmp_path, script,
                          plugins={"manage_notes": plugin}) as h:
        _attach(h, control)
        await h.prompt(_RID, "Summarize this into a note")
        await asyncio.wait_for(plugin.entered.wait(), 5)
        control.steer("Write it in French instead", SteerHow.INTERRUPT)
        await h.wait_for(lambda: h.completed(_RID))
        second = h.model_calls[1]
        assert {"ok": False, "output": INTERRUPTED_TEXT} in second.function_responses()
        assert second.user_texts()[-1] == "[Owner steering] Write it in French instead"
        assert plugin.cancelled


@pytest.mark.asyncio
async def test_interrupt_while_the_model_thinks_reasks_with_the_note(monkeypatch, tmp_path):
    control = _control()
    holding, release = threading.Event(), threading.Event()

    def script(c: ModelCall) -> dict[str, Any]:
        if c.index == 1:
            holding.set()
            release.wait(5)
            return text("stale answer")
        return text("fresh answer")

    async with RunHarness(monkeypatch, tmp_path, script) as h:
        _attach(h, control)
        await h.prompt(_RID, "Summarize the plan")
        await asyncio.to_thread(holding.wait, 5)
        control.steer("Only the first step", SteerHow.INTERRUPT)
        await h.wait_for(lambda: len(h.model_calls) == 2)
        release.set()
        await h.wait_for(lambda: h.completed(_RID))
        assert h.model_calls[1].user_texts()[-1] == "[Owner steering] Only the first step"
        results = [m["result"]["content"] for m in h.sent_for(_RID, "result")]
        assert results == ["fresh answer"]


@pytest.mark.asyncio
async def test_queued_steer_at_final_answer_continues_instead_of_finishing(
        monkeypatch, tmp_path):
    control = _control()

    def script(c: ModelCall) -> dict[str, Any]:
        if c.index == 1:
            control.steer("Add a summary line", SteerHow.QUEUE)
            return text("First answer")
        return text("Answer with summary")

    async with RunHarness(monkeypatch, tmp_path, script) as h:
        _attach(h, control)
        await h.prompt(_RID, "Summarize the plan")
        await h.wait_for(lambda: h.completed(_RID))
        assert len(h.model_calls) == 2
        second = h.model_calls[1]
        assert second.contents is not None and second.contents[-2].role == "model"
        assert second.user_texts()[-1] == "[Owner steering] Add a summary line"
        results = [m["result"]["content"] for m in h.sent_for(_RID, "result")]
        assert results == ["Answer with summary"]


@pytest.mark.asyncio
async def test_initial_history_resumes_through_the_continuation_api(monkeypatch, tmp_path):
    control = _control()
    resumed = [
        types.Content(role="user", parts=[types.Part.from_text(text="Summarize earlier task")]),
        types.Content(role="model", parts=[types.Part.from_text(text="Earlier step")]),
        types.Content(role="user", parts=[types.Part.from_text(text="[Owner steering] redo")]),
    ]
    from agent_host.contracts.types.runs import CheckpointRef
    control._checkpoints.append((CheckpointRef("ckpt-0001", 1, "After step 1", 1), 3))
    control.request_rewind("ckpt-0001", resumed_history=resumed)

    async with RunHarness(monkeypatch, tmp_path, lambda c: text("redone")) as h:
        _attach(h, control)
        await h.prompt(_RID, "Summarize earlier task")
        await h.wait_for(lambda: h.completed(_RID))
        (only,) = h.model_calls
        assert only.kind == "continuation"
        assert [c.role for c in only.contents or []] == ["user", "model", "user"]
        assert only.user_texts() == ["Summarize earlier task", "[Owner steering] redo"]


class _NotesPlugin:
    def __init__(self, *, block: bool = False) -> None:
        self.block = block
        self.entered = asyncio.Event()
        self.cancelled = False

    async def execute(self, arguments: dict[str, Any], *, ctx: Any) -> Any:
        self.entered.set()
        if self.block:
            try:
                await asyncio.sleep(30)
            except asyncio.CancelledError:
                self.cancelled = True
                raise
        return Success({"ok": True, "output": "Saved the note"})


def _texts(content: types.Content) -> list[str]:
    return [part.text or "" for part in content.parts or []]


def _turn(role: str, value: str) -> types.Content:
    return types.Content(role=role, parts=[types.Part.from_text(text=value)])


def test_notes_merge_into_the_last_user_turn_never_a_second_user_turn():
    history = [_turn("user", "task"), _turn("model", "calling a tool"),
               _turn("user", "tool result")]
    inject_owner_notes(history, ["[Owner steering] one", "[Owner steering] two"])
    assert len(history) == 3
    assert _texts(history[-1]) == ["tool result", "[Owner steering] one", "[Owner steering] two"]
    history.append(_turn("model", "answer"))
    inject_owner_notes(history, ["[Owner steering] three"])
    assert history[-1].role == "user" and _texts(history[-1]) == ["[Owner steering] three"]


def test_inject_owner_notes_does_not_mutate_the_previous_content_object():
    original = _turn("user", "tool result")
    history = [original]
    inject_owner_notes(history, ["[Owner steering] x"])
    assert _texts(original) == ["tool result"] and history[0] is not original
    inject_owner_notes(history, [])
    assert len(history) == 1
