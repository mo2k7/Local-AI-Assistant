"""RunControl: the per-run steering inbox, pinned rules, checkpoints and interrupt scope."""

from __future__ import annotations

import asyncio
from typing import Any

import pytest
from google.genai import types

from agent_host.contracts.types.runs import RunEventKind, RunId, SteerHow
from agent_host.core.runs.control import (
    PINNED_RULES_HEADER,
    RunControl,
    StepInterrupted,
    inject_steer_parts,
)

_RUN = RunId("run-" + "b" * 32)


class _Clock:
    def __init__(self) -> None:
        self.now = 1_000

    def wall_ms(self) -> int:
        return self.now

    def monotonic_ms(self) -> int:
        return self.now


def _control(**kwargs: Any) -> tuple[RunControl, list[tuple[RunEventKind, dict[str, Any]]]]:
    events: list[tuple[RunEventKind, dict[str, Any]]] = []
    control = RunControl(_RUN, emit=lambda kind, payload: events.append((kind, payload)),
                         clock=_Clock(), **kwargs)
    return control, events


def _user(text: str) -> types.Content:
    return types.Content(role="user", parts=[types.Part.from_text(text=text)])


def _model(text: str) -> types.Content:
    return types.Content(role="model", parts=[types.Part.from_text(text=text)])


def _texts(content: types.Content) -> list[str]:
    return [part.text or "" for part in content.parts or []]


def _statuses(events: list[tuple[RunEventKind, dict[str, Any]]]) -> list[tuple[str, Any]]:
    return [(p["status"], p["step"]) for k, p in events if k is RunEventKind.STEER_STATUS]


@pytest.mark.asyncio
async def test_steer_reports_sent_then_applied_with_the_step():
    control, events = _control()
    steer_id = control.steer("Skip refurbished models", SteerHow.NEXT_STEP)
    assert steer_id.startswith("steer-") and len(steer_id) == len("steer-") + 12
    assert events[0] == (RunEventKind.STEER, {
        "steer_id": steer_id, "text": "Skip refurbished models", "how": "next_step"})
    history = [_user("Compare laptops")]
    await control.before_model_call(step=3, history=history)
    assert _texts(history[-1])[-1] == "[Owner steering] Skip refurbished models"
    assert _statuses(events) == [("sent", None), ("applied", 3)]


@pytest.mark.asyncio
async def test_steers_merge_into_the_last_user_turn_never_a_second_user_turn():
    control, _ = _control()
    control.steer("one", SteerHow.NEXT_STEP)
    control.steer("two", SteerHow.NEXT_STEP)
    history = [_user("task"), _model("calling a tool"), _user("tool result")]
    await control.before_model_call(step=2, history=history)
    assert len(history) == 3
    assert _texts(history[-1]) == ["tool result", "[Owner steering] one", "[Owner steering] two"]
    history.append(_model("answer"))
    control.steer("three", SteerHow.NEXT_STEP)
    await control.before_model_call(step=3, history=history)
    assert history[-1].role == "user" and _texts(history[-1]) == ["[Owner steering] three"]


def test_inject_steer_parts_does_not_mutate_the_previous_content_object():
    original = _user("tool result")
    history = [original]
    inject_steer_parts(history, ["[Owner steering] x"])
    assert _texts(original) == ["tool result"] and history[0] is not original


@pytest.mark.asyncio
async def test_queue_waits_for_turn_end():
    control, events = _control()
    control.steer("Also list prices in euros", SteerHow.QUEUE)
    history = [_user("task")]
    await control.before_model_call(step=1, history=history)
    assert _texts(history[-1]) == ["task"]
    assert control.at_turn_end(step=1) == ["[Owner steering] Also list prices in euros"]
    assert _statuses(events) == [("sent", None), ("queued", None), ("applied", 2)]
    assert control.at_turn_end(step=2) == []


@pytest.mark.asyncio
async def test_next_step_pending_at_turn_end_is_applied_there():
    control, events = _control()
    control.steer("Use a table", SteerHow.NEXT_STEP)
    assert control.at_turn_end(step=4) == ["[Owner steering] Use a table"]
    assert _statuses(events)[-1] == ("applied", 5)


@pytest.mark.asyncio
async def test_interrupt_inside_a_step_scope_raises_step_interrupted():
    control, events = _control()
    entered = asyncio.Event()

    async def step() -> None:
        async with control.step_scope():
            entered.set()
            await asyncio.sleep(10)

    task = asyncio.create_task(step())
    await entered.wait()
    control.steer("Stop, use the cache", SteerHow.INTERRUPT)
    with pytest.raises(StepInterrupted, match="Interrupted by the owner before it finished."):
        await task
    assert _statuses(events) == [("sent", None), ("interrupted", None)]
    history = [_user("task")]
    await control.before_model_call(step=2, history=history)
    assert _texts(history[-1])[-1] == "[Owner steering] Stop, use the cache"
    assert _statuses(events)[-1] == ("applied", 2)


@pytest.mark.asyncio
async def test_interrupted_task_keeps_running_after_the_scope():
    control, _ = _control()
    entered = asyncio.Event()

    async def step() -> str:
        try:
            async with control.step_scope():
                entered.set()
                await asyncio.sleep(10)
        except StepInterrupted:
            await asyncio.sleep(0)  # the task is not cancelled any more
            return "continued"
        return "finished"

    task = asyncio.create_task(step())
    await entered.wait()
    control.steer("now", SteerHow.INTERRUPT)
    assert await task == "continued"


@pytest.mark.asyncio
async def test_interrupt_outside_a_step_behaves_like_next_step():
    control, events = _control()
    control.steer("Change course", SteerHow.INTERRUPT)
    assert _statuses(events) == [("sent", None)]
    history = [_user("task")]
    await control.before_model_call(step=2, history=history)
    assert _statuses(events) == [("sent", None), ("applied", 2)]


@pytest.mark.asyncio
async def test_step_scope_never_swallows_a_real_cancel():
    control, _ = _control()
    entered = asyncio.Event()

    async def step() -> None:
        async with control.step_scope():
            entered.set()
            await asyncio.sleep(10)

    plain = asyncio.create_task(step())
    await entered.wait()
    plain.cancel()
    with pytest.raises(asyncio.CancelledError):
        await plain

    entered.clear()
    both = asyncio.create_task(step())
    await entered.wait()
    control.steer("redirect", SteerHow.INTERRUPT)
    both.cancel()  # the owner pressed Stop as well: Stop wins
    with pytest.raises(asyncio.CancelledError):
        await both


@pytest.mark.asyncio
async def test_an_interrupt_that_lands_after_the_step_finished_leaves_no_pending_cancel():
    control, _ = _control()

    async def step() -> str:
        async with control.step_scope():
            control.steer("late", SteerHow.INTERRUPT)  # cancel requested, never delivered
        await asyncio.sleep(0)
        return "ok"

    assert await asyncio.create_task(step()) == "ok"


def test_pinned_block_lists_rules_in_order_until_unpinned():
    control, events = _control()
    assert control.pinned_block() == ""
    first = control.pin("Don't touch tests")
    second = control.pin("Use metric units")
    assert first.rule_id.startswith("rule-") and len(first.rule_id) == len("rule-") + 8
    assert control.pinned_block() == (
        f"{PINNED_RULES_HEADER}\n- Don't touch tests\n- Use metric units")
    assert PINNED_RULES_HEADER == ("Standing rules from the owner (added during this task; "
                                   "follow them until the task ends):")
    assert control.unpin(first.rule_id) is True and control.unpin(first.rule_id) is False
    assert control.pinned_rules == (second,)
    pins = [p for k, p in events if k is RunEventKind.PIN]
    assert pins == [
        {"rule_id": first.rule_id, "text": "Don't touch tests", "pinned": True},
        {"rule_id": second.rule_id, "text": "Use metric units", "pinned": True},
        {"rule_id": first.rule_id, "text": "Don't touch tests", "pinned": False},
    ]


def test_pin_limits():
    control, _ = _control()
    for i in range(20):
        control.pin(f"rule {i}")
    with pytest.raises(ValueError):
        control.pin("one too many")
    with pytest.raises(ValueError):
        control.pin("   ")


def test_steer_text_limits():
    control, _ = _control()
    with pytest.raises(ValueError):
        control.steer("", SteerHow.NEXT_STEP)
    with pytest.raises(ValueError):
        control.steer("x" * 4001, SteerHow.NEXT_STEP)


@pytest.mark.asyncio
async def test_checkpoint_taken_after_each_completed_step():
    control, events = _control()
    history = [_user("task")]
    await control.before_model_call(step=1, history=history)
    assert control.checkpoints == ()
    history += [_model("call files"), _user("files result")]
    control.label_step(1, "After files")
    await control.before_model_call(step=2, history=history)
    (ref,) = control.checkpoints
    assert (ref.checkpoint, ref.step, ref.label, ref.created_ms) == (
        "ckpt-0001", 1, "After files", 1_000)
    assert control.checkpoint_history_len("ckpt-0001") == 3
    assert (RunEventKind.CHECKPOINT,
            {"checkpoint": "ckpt-0001", "step": 1, "label": "After files"}) in events
    history += [_model("call shell"), _user("shell result")]
    await control.before_model_call(step=3, history=history)
    assert [c.label for c in control.checkpoints] == ["After files", "After step 2"]


@pytest.mark.asyncio
async def test_no_checkpoint_when_nothing_was_added_since_the_last_one():
    control, _ = _control()
    history = [_user("task"), _model("m"), _user("r")]
    await control.before_model_call(step=2, history=history)
    await control.before_model_call(step=3, history=history)
    assert len(control.checkpoints) == 1


@pytest.mark.asyncio
async def test_request_rewind_truncates_history_at_next_boundary():
    control, _ = _control()
    history = [_user("task")]
    await control.before_model_call(step=1, history=history)
    history += [_model("a"), _user("ra")]
    await control.before_model_call(step=2, history=history)
    history += [_model("b"), _user("rb")]
    await control.before_model_call(step=3, history=history)
    assert [c.checkpoint for c in control.checkpoints] == ["ckpt-0001", "ckpt-0002"]
    control.request_rewind("ckpt-0001", resumed_history=None)
    assert [c.checkpoint for c in control.checkpoints] == ["ckpt-0001"]
    history += [_model("c"), _user("rc")]
    control.steer("redo it differently", SteerHow.NEXT_STEP)
    await control.before_model_call(step=4, history=history)
    assert len(history) == 3
    assert _texts(history[-1]) == ["ra", "[Owner steering] redo it differently"]
    assert [c.checkpoint for c in control.checkpoints] == ["ckpt-0001"]
    with pytest.raises(KeyError):
        control.request_rewind("ckpt-9999", resumed_history=None)


def test_rewind_of_an_ended_run_hands_the_orchestrator_its_history_once():
    control, _ = _control()
    resumed = [_user("task"), _model("a"), _user("ra")]
    control._checkpoints.append((_ref("ckpt-0001"), 3))  # as if step 1 had completed
    control.request_rewind("ckpt-0001", resumed_history=resumed)
    assert control.initial_history() is resumed
    assert control.initial_history() is None


def _ref(name: str) -> Any:
    from agent_host.contracts.types.runs import CheckpointRef
    return CheckpointRef(name, 1, "After step 1", 1)


@pytest.mark.asyncio
async def test_gate_runs_before_anything_else():
    order: list[str] = []

    async def gate(step: int) -> None:
        order.append(f"gate {step}")

    control, events = _control(gate=gate)
    control.steer("x", SteerHow.NEXT_STEP)
    await control.before_model_call(step=1, history=[_user("task")])
    assert order == ["gate 1"] and _statuses(events)[-1] == ("applied", 1)
    assert control.current_step == 1


def test_drop_pending_reports_dropped_for_every_unapplied_steer():
    control, events = _control()
    a = control.steer("a", SteerHow.NEXT_STEP)
    b = control.steer("b", SteerHow.QUEUE)
    assert control.drop_pending() == 2
    dropped = [(p["steer_id"], p["status"]) for k, p in events
               if k is RunEventKind.STEER_STATUS and p["status"] == "dropped"]
    assert dropped == [(a, "dropped"), (b, "dropped")]
    assert control.drop_pending() == 0


def test_attach_history_exposes_the_live_list():
    control, _ = _control()
    history = [_user("task")]
    control.attach_history(history)
    assert control.history is history
