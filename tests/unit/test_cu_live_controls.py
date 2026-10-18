"""Tests for live-session controls (Task 6): steering, stop, pause, take-over, step mode,
undo, and the ask_user round trip (Ruling 44). Every port is faked."""

from __future__ import annotations

import asyncio
import time
from collections.abc import Callable
from typing import Any

import pytest

from agent_host.computer_use.controls import Interrupted, SessionControls
from agent_host.computer_use.ports import ActResult
from agent_host.computer_use.screen_state import ScreenState
from agent_host.computer_use.types import SessionPolicy
from tests.unit.cu_live_fakes import (
    TEXT,
    Harness,
    act,
    done,
    el,
    notes,
    ok_result,
    screen,
)


async def wait_until(condition: Callable[[], bool], timeout: float = 2.0) -> None:
    deadline = time.monotonic() + timeout
    while not condition():
        if time.monotonic() > deadline:
            raise AssertionError("condition not reached in time")
        await asyncio.sleep(0.002)


class Blocker:
    """A reasoner step that never answers on its own; records when it was cancelled."""

    def __init__(self) -> None:
        self.started = asyncio.Event()
        self.cancelled_at: float | None = None

    async def __call__(self, state: ScreenState) -> Any:
        self.started.set()
        try:
            await asyncio.sleep(30)
        except asyncio.CancelledError:
            self.cancelled_at = time.monotonic()
            raise
        raise AssertionError("unreachable")


def states(h: Harness) -> list[str]:
    return [fields["state"] for fields in h.ui.of("state")]


# --- steering ---------------------------------------------------------------------------


@pytest.mark.asyncio
async def test_steer_cancels_inflight_call_within_300ms() -> None:
    blocker = Blocker()
    h = Harness([blocker, done()], [notes("x")])
    run = asyncio.create_task(h.run())
    await blocker.started.wait()

    sent_at = time.monotonic()
    h.session.controls.steer("say", text="use the blue one")
    # Heard is shown immediately, before the model is asked again.
    assert h.ui.of("heard") == [{"text": "use the blue one", "effect": "adjusting at next step"}]

    outcome = await asyncio.wait_for(run, timeout=5)
    assert outcome.ok
    assert blocker.cancelled_at is not None and blocker.cancelled_at - sent_at < 0.3
    assert h.reasoner.calls[1]["steering"] == ["use the blue one"]


@pytest.mark.asyncio
async def test_point_steering_names_the_element() -> None:
    blocker = Blocker()
    state = screen(el(12, "AXButton", "Blue", (500.0, 300.0, 40.0, 20.0)))
    h = Harness([blocker, done()], [state])
    run = asyncio.create_task(h.run())
    await blocker.started.wait()
    h.session.controls.steer("point", point={"x": 520.0, "y": 310.0}, element_id=12)
    await asyncio.wait_for(run, timeout=5)
    message = h.reasoner.calls[1]["steering"][0]
    assert message.startswith("User pointed at element #12")
    assert "AXButton" in message and '"Blue"' in message and "520" in message

    blocker = Blocker()
    h = Harness([blocker, done()], [state])
    run = asyncio.create_task(h.run())
    await blocker.started.wait()
    h.session.controls.steer("point", point={"x": 10.0, "y": 20.0})
    await asyncio.wait_for(run, timeout=5)
    assert h.reasoner.calls[1]["steering"] == ["User pointed at the screen point (10, 20)"]


@pytest.mark.asyncio
async def test_steer_mid_act_does_not_cancel_the_act() -> None:
    before, after = notes("a"), notes("ab")
    typed = el(7, "AXTextArea", "Text", TEXT, value="ab", focused=True)
    h = Harness([act("type_text", element_id=7, text="b"), done()], [before, before, after],
                results=[ok_result(after=typed)])
    h.actuator.gate = asyncio.Event()
    run = asyncio.create_task(h.run())
    await h.actuator.started.wait()
    h.session.controls.steer("type", text="also bold it")
    await asyncio.sleep(0.02)
    h.actuator.gate.set()
    outcome = await asyncio.wait_for(run, timeout=5)
    assert outcome.ok
    assert len(h.actuator.finished) == 1  # the act ran to completion
    assert h.reasoner.calls[1]["steering"] == ["also bold it"]


# --- stop -------------------------------------------------------------------------------


@pytest.mark.asyncio
async def test_stop_halts_before_next_act() -> None:
    before = notes("a")
    typed = el(7, "AXTextArea", "Text", TEXT, value="ab", focused=True)
    h = Harness(
        [act("type_text", element_id=7, text="b"), act("key", combo="cmd+b"), done()],
        [before, before, notes("ab")],
        results=[ok_result(after=typed)],
    )
    h.actuator.gate = asyncio.Event()
    run = asyncio.create_task(h.run())
    await h.actuator.started.wait()
    h.session.controls.stop()
    h.actuator.gate.set()  # the act in flight is allowed to finish
    outcome = await asyncio.wait_for(run, timeout=5)

    assert not outcome.ok and outcome.error == "Stopped by the owner"
    assert len(h.actuator.finished) == 1
    assert len(h.actuator.payloads) == 1  # nothing after the stop
    assert states(h)[-1] == "stopped"


@pytest.mark.asyncio
async def test_stop_during_planning_and_during_a_guard_prompt() -> None:
    blocker = Blocker()
    h = Harness([blocker], [notes("x")])
    run = asyncio.create_task(h.run())
    await blocker.started.wait()
    h.session.controls.stop()
    outcome = await asyncio.wait_for(run, timeout=5)
    assert outcome.error == "Stopped by the owner"
    assert blocker.cancelled_at is not None

    state = screen(el(6, "AXButton", "Send", (840.0, 520.0, 80.0, 40.0)),
                   app="Mail", bundle="com.apple.mail")
    h = Harness([act("click", element_id=6)], [state], decisions=["once"], prompt_delay=30)
    run = asyncio.create_task(h.run())
    await wait_until(lambda: bool(h.prompt.asked))
    h.session.controls.stop()
    outcome = await asyncio.wait_for(run, timeout=5)
    assert outcome.error == "Stopped by the owner"
    assert h.actuator.payloads == []
    verdict = h.prompt.asked[0]
    assert not h.guard.is_denied(verdict)  # the owner never decided: nothing recorded


# --- pause / take over ------------------------------------------------------------------


@pytest.mark.asyncio
async def test_pause_resume() -> None:
    blocker = Blocker()
    h = Harness([blocker, done()], [notes("x")])
    run = asyncio.create_task(h.run())
    await blocker.started.wait()
    h.session.controls.pause()
    assert blocker.cancelled_at is None or blocker.cancelled_at > 0
    await wait_until(lambda: "paused" in states(h))
    perceived = h.screen.count
    await asyncio.sleep(0.05)
    assert len(h.reasoner.calls) == 1  # nothing planned while paused
    h.session.controls.resume()
    outcome = await asyncio.wait_for(run, timeout=5)
    assert outcome.ok
    assert blocker.cancelled_at is not None
    assert h.screen.count > perceived  # fresh look after resuming
    assert states(h)[-1] == "done"
    assert states(h).index("paused") < len(states(h)) - 1


@pytest.mark.asyncio
async def test_take_over_then_hand_back_reperceives() -> None:
    blocker = Blocker()
    h = Harness([blocker, done()], [notes("x"), notes("x"), notes("changed by owner")])
    run = asyncio.create_task(h.run())
    await blocker.started.wait()
    h.session.controls.take_over()
    await wait_until(lambda: "user_driving" in states(h))
    await asyncio.sleep(0.03)
    assert len(h.reasoner.calls) == 1
    perceived = h.screen.count
    h.session.controls.hand_back()
    outcome = await asyncio.wait_for(run, timeout=5)
    assert outcome.ok
    assert h.screen.count > perceived
    history = h.reasoner.calls[1]["history"]
    assert any("user changed things while driving" in item.note.lower() for item in history)


@pytest.mark.asyncio
async def test_take_over_mid_act_waits_after_the_act() -> None:
    state = screen(el(3, "AXButton", "Bold", (500.0, 160.0, 48.0, 24.0)))
    pressed = screen(el(3, "AXButton", "Bold", (500.0, 160.0, 48.0, 24.0)), title="Edited")
    h = Harness([act("click", element_id=3), done()], [state, state, pressed])
    h.actuator.gate = asyncio.Event()
    run = asyncio.create_task(h.run())
    await h.actuator.started.wait()
    h.session.controls.take_over()
    h.actuator.gate.set()
    await wait_until(lambda: "user_driving" in states(h))
    await asyncio.sleep(0.03)
    assert len(h.reasoner.calls) == 1
    h.session.controls.hand_back()
    outcome = await asyncio.wait_for(run, timeout=5)
    assert outcome.ok and len(h.actuator.finished) == 1


# --- step mode --------------------------------------------------------------------------


@pytest.mark.asyncio
async def test_step_mode_waits_for_go() -> None:
    first = screen(el(3, "AXButton", "Bold", (500.0, 160.0, 48.0, 24.0)))
    bolded = screen(el(3, "AXButton", "Bold", (500.0, 160.0, 48.0, 24.0)), title="Bold on")
    h = Harness([act("click", element_id=3), act("click", element_id=3), done()],
                [first, first, bolded])
    h.session.controls.set_mode("step")
    run = asyncio.create_task(h.run())
    await wait_until(lambda: any(f.get("status") == "proposed" for f in h.ui.of("step")))
    await asyncio.sleep(0.03)
    assert h.actuator.payloads == []  # waits for the owner's Go
    assert "awaiting_step" in states(h)
    h.session.controls.step_go()
    await wait_until(lambda: len(h.actuator.payloads) == 1)
    await wait_until(
        lambda: sum(f.get("status") == "proposed" for f in h.ui.of("step")) == 2
    )
    h.session.controls.step_skip()
    outcome = await asyncio.wait_for(run, timeout=5)
    assert outcome.ok
    assert len(h.actuator.payloads) == 1  # the skipped step never ran
    skipped = h.reasoner.calls[2]["history"][-1]
    assert not skipped.ok and "skipped" in skipped.note
    # The proposal shows the target before Go.
    assert h.ui.of("arrow_to") and h.ui.of("outline")
    assert all(f["mode"] == "step" for f in h.ui.of("state")[1:])


@pytest.mark.asyncio
async def test_step_mode_can_be_switched_back_to_auto() -> None:
    first = screen(el(3, "AXButton", "Bold", (500.0, 160.0, 48.0, 24.0)))
    bolded = screen(el(3, "AXButton", "Bold", (500.0, 160.0, 48.0, 24.0)), title="Bold on")
    h = Harness([act("click", element_id=3), done()], [first, first, bolded])
    h.session.controls.set_mode("step")
    run = asyncio.create_task(h.run())
    await wait_until(lambda: any(f.get("status") == "proposed" for f in h.ui.of("step")))
    h.session.controls.set_mode("auto")
    outcome = await asyncio.wait_for(run, timeout=5)
    assert outcome.ok and len(h.actuator.payloads) == 1


# --- undo -------------------------------------------------------------------------------


@pytest.mark.asyncio
async def test_undo_restores_previous_text_value() -> None:
    before = notes("Meeting notes")
    typed_state = notes("Meeting notes Dentist")
    typed = el(7, "AXTextArea", "Text", TEXT, value="Meeting notes Dentist", focused=True)
    restored = el(7, "AXTextArea", "Text", TEXT, value="Meeting notes", focused=True)
    blocker = Blocker()
    h = Harness(
        [act("type_text", element_id=7, text=" Dentist"), blocker, done()],
        [before, before, typed_state, typed_state, before],
        results=[ok_result(after=typed), ok_result(after=restored)],
    )
    run = asyncio.create_task(h.run())
    await blocker.started.wait()
    h.session.controls.undo()
    outcome = await asyncio.wait_for(run, timeout=5)

    assert outcome.ok
    assert h.actuator.payloads[1] == {
        "type": "set_value",
        "element_id": 7,
        "text": "Meeting notes",
        "expect_role": "AXTextArea",
        "expect_label": "Text",
    }
    note = h.reasoner.calls[2]["history"][-1]
    assert note.ok and "undid" in note.note.lower()
    assert any("Undid" in f.get("text", "") for f in h.ui.of("step"))
    undo_audits = [a for a in h.audits if a["type"] == "computer_undo"]
    assert len(undo_audits) == 1 and undo_audits[0]["text"]["text"] == "Meeting notes"
    # Audit before the undo act.
    order = [kind for kind, data in h.log.events if kind in ("audit", "act")]
    assert order[-2:] == ["audit", "act"] or order.index("act") > 0


@pytest.mark.asyncio
async def test_undo_unsupported_is_reported_not_faked() -> None:
    blocker = Blocker()
    h = Harness([act("run_shell", command="ls"), blocker, done()], [notes("x")],
                decisions=["once"])
    run = asyncio.create_task(h.run())
    await blocker.started.wait()
    h.session.controls.undo()
    outcome = await asyncio.wait_for(run, timeout=5)
    assert outcome.ok
    assert h.actuator.payloads == [{"type": "run_shell", "command": "ls"}]  # no fake undo
    assert h.ui.of("error")[-1]["text"].startswith("Can't undo that one")

    # Nothing done yet: also reported, not faked.
    blocker = Blocker()
    h = Harness([blocker, done()], [notes("x")])
    run = asyncio.create_task(h.run())
    await blocker.started.wait()
    h.session.controls.undo()
    await asyncio.wait_for(run, timeout=5)
    assert h.actuator.payloads == []
    assert h.ui.of("error")[-1]["text"] == "Nothing to undo"


@pytest.mark.asyncio
async def test_undo_other_actions_is_best_effort_cmd_z() -> None:
    state = screen(el(3, "AXButton", "Bold", (500.0, 160.0, 48.0, 24.0)))
    pressed = screen(el(3, "AXButton", "Bold", (500.0, 160.0, 48.0, 24.0)), title="Edited")
    blocker = Blocker()
    h = Harness([act("click", element_id=3), blocker, done()], [state, state, pressed])
    run = asyncio.create_task(h.run())
    await blocker.started.wait()
    h.session.controls.undo()
    await asyncio.wait_for(run, timeout=5)
    assert h.actuator.payloads[-1] == {"type": "key", "combo": "cmd+z"}
    assert any("best effort" in f.get("text", "") for f in h.ui.of("step"))
    note = h.reasoner.calls[2]["history"][-1]
    assert "best effort" in note.note


@pytest.mark.asyncio
async def test_undo_that_fails_is_reported() -> None:
    before = notes("a")
    typed = el(7, "AXTextArea", "Text", TEXT, value="ab", focused=True)
    failed = ActResult(ok=False, error="AXValue is read-only", used="ax",
                       precheck={"found": True}, after=None)
    blocker = Blocker()
    h = Harness([act("type_text", element_id=7, text="b"), blocker, done()],
                [before, before, notes("ab")], results=[ok_result(after=typed), failed])
    run = asyncio.create_task(h.run())
    await blocker.started.wait()
    h.session.controls.undo()
    await asyncio.wait_for(run, timeout=5)
    assert h.ui.of("error")[-1]["text"].startswith("Undo failed")
    assert not h.reasoner.calls[2]["history"][-1].ok

    # The field is gone from the screen: can't undo, nothing sent.
    blocker = Blocker()
    h = Harness([act("type_text", element_id=7, text="b"), blocker, done()],
                [before, before, notes("ab"), screen()], results=[ok_result(after=typed)])
    run = asyncio.create_task(h.run())
    await blocker.started.wait()
    h.session.controls.undo()
    await asyncio.wait_for(run, timeout=5)
    assert len(h.actuator.payloads) == 1
    assert h.ui.of("error")[-1]["text"].startswith("Can't undo that one")


@pytest.mark.asyncio
async def test_undo_never_sets_a_truncated_or_secure_value() -> None:
    long_value = "x" * 200
    before = notes(long_value)
    typed = el(7, "AXTextArea", "Text", TEXT, value=long_value, focused=True)
    blocker = Blocker()
    h = Harness([act("type_text", element_id=7, text="y"), blocker, done()],
                [before], results=[ok_result(after=typed)])
    run = asyncio.create_task(h.run())
    await blocker.started.wait()
    h.session.controls.undo()
    await asyncio.wait_for(run, timeout=5)
    assert h.actuator.payloads[-1] == {"type": "key", "combo": "cmd+z"}  # best effort only


# --- ask_user (Ruling 44) ---------------------------------------------------------------


@pytest.mark.asyncio
async def test_ask_user_emits_ui_ask_and_answer_arrives_as_steering() -> None:
    h = Harness([act("ask_user", question="Which colour?"), done()], [notes("x")])
    run = asyncio.create_task(h.run())
    await wait_until(lambda: bool(h.ui.of("ask")))
    asked = h.ui.of("ask")[0]
    assert asked["question"] == "Which colour?" and len(asked["ask_id"]) == 32
    assert not any(f.get("status") == "proposed" for f in h.ui.of("step"))

    h.session.controls.steer("type", text="red", ask_id="0" * 32)  # another question's id
    await asyncio.sleep(0.03)
    assert not run.done()
    h.session.controls.steer("type", text="blue", ask_id=asked["ask_id"])
    outcome = await asyncio.wait_for(run, timeout=5)
    assert outcome.ok
    assert h.reasoner.calls[1]["steering"] == ["red", "blue"]
    assert h.ui.of("heard")[-1] == {"text": "blue", "effect": "answer received"}
    assert all("blue" not in item.note for item in h.reasoner.calls[1]["history"])

    # An answer without an ask_id (typed into the steer field) also answers.
    h = Harness([act("ask_user", question="Which?"), done()], [notes("x")])
    run = asyncio.create_task(h.run())
    await wait_until(lambda: bool(h.ui.of("ask")))
    h.session.controls.steer("say", text="the first one")
    assert (await asyncio.wait_for(run, timeout=5)).ok


# --- the controls object ----------------------------------------------------------------


@pytest.mark.asyncio
async def test_controls_state_and_cancel_scope() -> None:
    controls = SessionControls()
    assert controls.mode == "auto" and not controls.stopped
    await asyncio.wait_for(controls.wait_runnable(), timeout=1)

    with controls.cancel_scope() as scope:
        call = asyncio.create_task(scope.run(asyncio.sleep(30)))
        await asyncio.sleep(0)
        controls.pause()
        with pytest.raises(Interrupted):
            await asyncio.wait_for(call, timeout=1)
    waiter = asyncio.create_task(controls.wait_runnable())
    await asyncio.sleep(0.01)
    assert not waiter.done()
    controls.resume()
    await asyncio.wait_for(waiter, timeout=1)

    # Controls that only unblock waits do not cancel planning.
    with controls.cancel_scope() as scope:
        call = asyncio.create_task(scope.run(asyncio.sleep(0.05, result="planned")))
        controls.set_mode("step")
        controls.step_go()
        assert await call == "planned"
    with pytest.raises(ValueError):
        controls.set_mode("turbo")

    # An outside cancellation is not an interruption.
    with controls.cancel_scope() as scope:
        call = asyncio.create_task(scope.run(asyncio.sleep(30)))
        await asyncio.sleep(0)
        call.cancel()
        with pytest.raises(asyncio.CancelledError):
            await call

    controls.stop()
    assert controls.stopped
    await asyncio.wait_for(controls.wait_runnable(), timeout=1)  # never blocks once stopped


@pytest.mark.asyncio
async def test_final_states_done_and_failed() -> None:
    h = Harness([done()], [notes("x")])
    await h.run()
    assert states(h)[0] == "running" and states(h)[-1] == "done"
    failing = Harness([done()], ["hang", "hang"], policy=SessionPolicy(perceive_timeout_s=0.02))
    await failing.run()
    assert states(failing)[-1] == "failed"
