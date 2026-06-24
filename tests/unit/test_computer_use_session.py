# tests/unit/test_computer_use_session.py
import asyncio

from agent_host.computer_use.session import ComputerUseSession
from agent_host.computer_use.ports import MockOSActionClient, ScriptedGeminiCU, CUTurn
from agent_host.computer_use.types import Screenshot, SessionPolicy, ExecResult


def _collect(session, task):
    async def go():
        return [e async for e in session.run(task)]
    return asyncio.run(go())


def test_runs_actions_then_completes():
    os_c = MockOSActionClient(screens=[Screenshot("s", 1000, 1000)])
    gem = ScriptedGeminiCU([
        CUTurn("clicking", [("click_at", {"x": 500, "y": 500})], False),
        CUTurn("all done", [], True),
    ])
    events = _collect(ComputerUseSession(gem, os_c, SessionPolicy()), "do a thing")
    # one click dispatched, denormalized against 1000x1000
    assert os_c.executed == [{"type": "click", "x": 500, "y": 500, "button": "left", "count": 1}]
    assert events[-1].kind == "done"
    assert any(e.kind == "step" and e.action and e.action["type"] == "click" for e in events)


class _FailingExecOSClient(MockOSActionClient):
    """capture works, but execute reports a failure for every action."""

    async def execute(self, action: dict) -> ExecResult:
        self.executed.append(action)
        return ExecResult(ok=False, error="boom")


class _CaptureRaisesOSClient(MockOSActionClient):
    """capture raises (e.g. timeout / disconnect)."""

    async def capture(self) -> Screenshot:
        raise TimeoutError("no screen")


def test_execute_failure_continues_loop():
    # One failing click, then the model says it's done. The failed step must be
    # reported via its error and the loop must keep going (re-plan next turn).
    os_c = _FailingExecOSClient(screens=[Screenshot("s", 1000, 1000)])
    gem = ScriptedGeminiCU([
        CUTurn("clicking", [("click_at", {"x": 500, "y": 500})], False),
        CUTurn("ok done", [], True),
    ])
    events = _collect(ComputerUseSession(gem, os_c, SessionPolicy()), "do a thing")
    # the click was dispatched and its failure surfaced on a step event
    assert os_c.executed == [{"type": "click", "x": 500, "y": 500, "button": "left", "count": 1}]
    failed = [e for e in events if e.kind == "step" and e.error == "boom"]
    assert failed, "expected a step event carrying the execute error"
    # the loop continued past the failure and terminated on the model's done turn
    assert events[-1].kind == "done"


def test_capture_raises_emits_error_and_stops():
    os_c = _CaptureRaisesOSClient(screens=[Screenshot("s", 1000, 1000)])
    gem = ScriptedGeminiCU([CUTurn("never reached", [], True)])
    events = _collect(ComputerUseSession(gem, os_c, SessionPolicy()), "do a thing")
    assert len(events) == 1
    assert events[0].kind == "error"
    assert "capture_failed" in events[0].error
    # nothing was executed because we never got a screen
    assert os_c.executed == []


def test_governor_caps_runaway():
    os_c = MockOSActionClient(screens=[Screenshot("s", 1000, 1000)])
    # never-done model that keeps clicking
    gem = ScriptedGeminiCU([CUTurn("again", [("click_at", {"x": 1, "y": 1})], False)])
    events = _collect(ComputerUseSession(gem, os_c, SessionPolicy(max_steps=3)), "loop")
    assert events[-1].kind == "error" and "max_steps" in events[-1].error
    assert len(os_c.executed) <= 3
