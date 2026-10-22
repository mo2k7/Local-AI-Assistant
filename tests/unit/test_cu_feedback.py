"""Owner feedback transactions: no real screen, input, model or credentials."""

import asyncio

import pytest

from tests.unit.cu_live_fakes import Harness, act, done, notes
from tests.unit.test_cu_live_controls import Blocker, wait_until


@pytest.mark.asyncio
async def test_editing_cancels_old_plan_and_send_reobserves_then_continues():
    blocked = Blocker()
    before, after = notes("before"), notes("OWNER NOTE")
    h = Harness([blocked, done()], [before, after])
    run = asyncio.create_task(h.run())
    await blocked.started.wait()
    assert h.session.feedback("begin", "f1") == "editing"
    await wait_until(lambda: blocked.cancelled_at is not None)
    assert not h.session.controls.runnable
    assert len(h.reasoner.calls) == 1
    assert h.session.feedback("submit", "f1", text="Keep OWNER NOTE") == "accepted"
    assert (await run).ok
    assert h.reasoner.calls[1]["state"] == after
    assert h.reasoner.calls[1]["steering"] == ["Keep OWNER NOTE"]
    assert h.actuator.payloads == []
    assert h.ui.of("feedback")[-1]["status"] == "applied"


@pytest.mark.parametrize("hold,release", [("pause", "resume"), ("take_over", "hand_back")])
def test_send_and_cancel_only_release_the_feedback_hold(hold, release):
    h = Harness([], [notes("x")])
    c = h.session.controls
    h.session.feedback("begin", "first")
    getattr(c, hold)()
    h.session.feedback("submit", "first", text="change direction")
    assert not c.runnable
    getattr(c, release)()
    assert c.runnable
    h.session.feedback("begin", "second")
    getattr(c, hold)()
    h.session.feedback("cancel", "second")
    assert not c.runnable


def test_retries_are_idempotent_and_cannot_release_a_newer_hold():
    h = Harness([], [notes("x")])
    h.session.feedback("begin", "first")
    h.session.feedback("submit", "first", text="once")
    h.session.feedback("begin", "second")
    assert h.session.feedback("submit", "first", text="once") == "accepted"
    assert h.session.steering == ("once",)
    assert not h.session.controls.runnable
    for phase, text in [("submit", "different"), ("cancel", None)]:
        with pytest.raises(ValueError):
            h.session.feedback(phase, "first", text=text)
    assert h.session.controls.feedback_id == "second"
    h.session.controls.stop()
    with pytest.raises(ValueError):
        h.session.feedback("submit", "second", text="too late")
    assert h.session.steering == ("once",)


@pytest.mark.asyncio
async def test_question_stays_open_while_answer_is_edited():
    h = Harness([act("ask_user", question="Which one?"), done()], [notes("x")])
    run = asyncio.create_task(h.run())
    await wait_until(lambda: bool(h.ui.of("ask")))
    ask_id = h.ui.of("ask")[0]["ask_id"]
    h.session.feedback("begin", "answer")
    await asyncio.sleep(0)
    assert not h.ui.of("ask_resolved")
    h.session.feedback("submit", "answer", text="The blue one", ask_id=ask_id)
    assert (await run).ok
    assert h.ui.of("ask_resolved")[0]["reason"] == "answered"


@pytest.mark.asyncio
async def test_feedback_abandons_guard_without_recording_denial_or_executing():
    h = Harness([act("run_shell", command="echo example"), done()], [notes("x")],
                prompt_delay=30)
    run = asyncio.create_task(h.run())
    await wait_until(lambda: bool(h.prompt.asked))
    h.session.feedback("begin", "guard")
    h.session.feedback("submit", "guard", text="Read the document instead")
    assert (await run).ok
    assert h.actuator.payloads == []
    assert not [r for r in h.audits if r["type"] == "computer_guard"]


def test_empty_and_stale_question_feedback_retains_hold():
    h = Harness([], [notes("x")])
    h.session.feedback("begin", "draft")
    for text, ask_id in [(" ", None), ("answer", "old-question")]:
        with pytest.raises(ValueError):
            h.session.feedback("submit", "draft", text=text, ask_id=ask_id)
        assert not h.session.controls.runnable
    assert not h.session.steering


@pytest.mark.asyncio
async def test_feedback_during_action_waits_and_does_not_replay_old_work():
    h = Harness([act("scroll", element_id=7, direction="down"), done()], [notes("x")])
    h.actuator.gate = asyncio.Event()
    running = asyncio.create_task(h.run())
    await h.actuator.started.wait()
    h.session.feedback("begin", "during-action")
    captures = h.screen.count
    h.actuator.gate.set()
    await wait_until(lambda: bool(h.actuator.finished))
    await asyncio.sleep(0)
    assert h.screen.count == captures
    assert len(h.reasoner.calls) == 1
    h.session.feedback("submit", "during-action", text="Reinspect before continuing")
    assert (await running).ok
    assert len(h.actuator.payloads) == 1
    assert h.reasoner.calls[1]["steering"] == ["Reinspect before continuing"]


@pytest.mark.asyncio
@pytest.mark.parametrize("not_started", [True, False])
async def test_native_hold_distinguishes_not_dispatched_from_possible_partial_action(not_started):
    from agent_host.computer_use.ports import ActResult

    refused = ActResult(False, "owner_hold: paused by the owner", "ax",
                        {"dispatched": not not_started}, None)
    h = Harness([act("scroll", element_id=7, direction="down"), done(), done(), done()],
                [notes("x")], results=[refused])
    h.actuator.gate = asyncio.Event()
    running = asyncio.create_task(h.run())
    await h.actuator.started.wait()
    h.session.feedback("begin", "queued-action")
    h.actuator.gate.set()
    await wait_until(lambda: bool(h.actuator.finished))
    h.session.feedback("submit", "queued-action", text="Inspect current state")
    outcome = await running
    assert outcome.ok is not_started
    assert h.session._uncertain_action is not not_started
    assert len(h.actuator.payloads) == 1


@pytest.mark.asyncio
async def test_feedback_rpc_checks_owner_and_payload_before_changing_session():
    from tests.unit.test_cu_live_ipc import BLOCK, Client, Model, Req, make, run, until

    infra, _, _, owner = make(Model([BLOCK]))
    running = asyncio.create_task(run(infra, owner))
    await until(lambda: infra._computer_live is not None)
    other = Client("intruder")
    request = Req("feedback", {"phase": "begin", "feedback_id": "draft"})
    await infra.handle_computer_feedback(request, other)
    assert other.errors()
    assert infra._computer_live.controls.feedback_id is None
    await infra.handle_computer_feedback(request, owner)
    assert infra._computer_live.controls.feedback_id == "draft"
    await infra.handle_computer_feedback(
        Req("bad", {"phase": "submit", "feedback_id": "draft", "text": {"injected": True}}),
        owner,
    )
    assert owner.errors()
    assert not infra._computer_live.controls.runnable
    await infra.handle_computer_feedback(
        Req("good", {"phase": "submit", "feedback_id": "draft", "text": "Read only"}), owner,
    )
    assert infra._computer_live.steering == ("Read only",)
    infra._computer_live.controls.stop()
    assert not (await running)["ok"]
