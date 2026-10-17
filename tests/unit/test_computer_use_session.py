# tests/unit/test_computer_use_session.py
import asyncio

from agent_host.computer_use.session import ComputerUseSession
from agent_host.computer_use.ports import (
    APPROVAL_APPROVED,
    CUTurn,
    MockOSActionClient,
    ScriptedApprover,
    ScriptedGeminiCU,
)
from agent_host.computer_use.types import Screenshot, SessionPolicy, ExecResult


def _collect(session, task):
    async def go():
        return [e async for e in session.run(task)]
    return asyncio.run(go())


def _screens(n=1, prefix="s"):
    # distinct frames so the no-progress governor never trips incidentally
    return [Screenshot(f"{prefix}{i}", 1000, 1000) for i in range(n)]


def test_runs_actions_then_completes():
    os_c = MockOSActionClient(screens=_screens(3))
    gem = ScriptedGeminiCU([
        CUTurn("clicking", [("click_at", {"x": 500, "y": 500})], False),
        CUTurn("all done", [], True),
    ])
    events = _collect(ComputerUseSession(gem, os_c, SessionPolicy()), "do a thing")
    assert os_c.executed == [{"type": "click", "x": 500, "y": 500, "button": "left", "count": 1}]
    assert events[-1].kind == "done" and events[-1].text == "all done"
    assert any(e.kind == "step" and e.action and e.action["type"] == "click" for e in events)


class _FailingExecOSClient(MockOSActionClient):
    async def execute(self, action: dict) -> ExecResult:
        self.executed.append(action)
        return ExecResult(ok=False, error="boom")


class _CaptureRaisesOSClient(MockOSActionClient):
    async def capture(self) -> Screenshot:
        raise TimeoutError("no screen")


def test_execute_failure_continues_loop():
    os_c = _FailingExecOSClient(screens=_screens(3))
    gem = ScriptedGeminiCU([
        CUTurn("clicking", [("click_at", {"x": 500, "y": 500})], False),
        CUTurn("ok done", [], True),
    ])
    events = _collect(ComputerUseSession(gem, os_c, SessionPolicy()), "do a thing")
    assert os_c.executed == [{"type": "click", "x": 500, "y": 500, "button": "left", "count": 1}]
    assert [e for e in events if e.kind == "step" and e.error == "boom"]
    assert events[-1].kind == "done"


def test_initial_capture_raises_emits_error_and_stops():
    os_c = _CaptureRaisesOSClient(screens=_screens(1))
    gem = ScriptedGeminiCU([CUTurn("never reached", [], True)])
    events = _collect(ComputerUseSession(gem, os_c, SessionPolicy()), "do a thing")
    assert len(events) == 1
    assert events[0].kind == "error" and "capture_failed" in events[0].error
    assert os_c.executed == []


def test_governor_caps_runaway():
    os_c = MockOSActionClient(screens=_screens(1))  # identical frame each time
    gem = ScriptedGeminiCU([CUTurn("again", [("click_at", {"x": 1, "y": 1})], False)])
    events = _collect(ComputerUseSession(gem, os_c, SessionPolicy(max_steps=3)), "loop")
    assert events[-1].kind == "error" and "max_steps" in events[-1].error
    assert len(os_c.executed) <= 3


def test_multi_turn_transcript_accumulates_exchanges():
    # Three action turns then done: the model should be re-fed a growing
    # transcript, and each action's post-frame recorded.
    os_c = MockOSActionClient(screens=_screens(6))
    gem = ScriptedGeminiCU([
        CUTurn("t1", [("navigate", {"url": "https://en.wikipedia.org"})], False),
        CUTurn("t2", [("type_text_at", {"x": 10, "y": 10, "text": "mouse"})], False),
        CUTurn("t3", [("click_at", {"x": 5, "y": 5})], False),
        CUTurn("the first sentence is ...", [], True),
    ])
    events = _collect(ComputerUseSession(gem, os_c, SessionPolicy()), "read wikipedia")
    types_ = [a["type"] for a in os_c.executed]
    assert types_ == ["navigate", "type_text", "click"]
    assert events[-1].kind == "done"


def test_grounding_nudge_fires_once_when_done_without_action():
    # Model tries to answer immediately (no actions). §10: nudge once, then
    # honor whatever it says next.
    os_c = MockOSActionClient(screens=_screens(2))
    gem = ScriptedGeminiCU([
        CUTurn("NVDA is $123", [], True),          # ungrounded answer
        CUTurn("Actually, I should check.", [], True),  # after nudge, still done
    ])
    events = _collect(ComputerUseSession(gem, os_c, SessionPolicy()), "check NVDA price")
    nudges = [e for e in events if e.kind == "step" and "grounding check" in e.text]
    assert len(nudges) == 1
    assert events[-1].kind == "done"


def test_grounding_nudge_suppressed_after_real_action():
    os_c = MockOSActionClient(screens=_screens(3))
    gem = ScriptedGeminiCU([
        CUTurn("navigating", [("navigate", {"url": "https://finance.example"})], False),
        CUTurn("NVDA is $123 (read from screen)", [], True),
    ])
    events = _collect(ComputerUseSession(gem, os_c, SessionPolicy()), "check NVDA price")
    assert not [e for e in events if e.kind == "step" and "grounding check" in e.text]
    assert events[-1].kind == "done"


def test_safety_decision_flags_step_high_stakes_and_audits():
    audited = []
    os_c = MockOSActionClient(screens=_screens(3))
    turn = CUTurn("submitting", [("click_at", {"x": 1, "y": 1})], False,
                  safety=[{"function": "click_at", "decision": {"decision": "require_confirmation"}}])
    gem = ScriptedGeminiCU([turn, CUTurn("done", [], True)])
    events = _collect(
        ComputerUseSession(gem, os_c, SessionPolicy(), audit=lambda a: audited.append(a),
                           approver=ScriptedApprover([APPROVAL_APPROVED])),
        "buy the thing",
    )
    step = next(e for e in events if e.kind == "step" and e.action)
    assert step.high_stakes is True
    assert any(isinstance(a, dict) and a.get("type") == "safety_decision" for a in audited)


def test_reason_failure_emits_error():
    class _Boom:
        async def next_actions(self, *a, **k):
            raise RuntimeError("api exploded")

    os_c = MockOSActionClient(screens=_screens(1))
    events = _collect(ComputerUseSession(_Boom(), os_c, SessionPolicy()), "x")
    assert events[-1].kind == "error" and "reason_failed" in events[-1].error
