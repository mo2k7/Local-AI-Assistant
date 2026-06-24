# tests/unit/test_computer_use_session.py
import asyncio

from agent_host.computer_use.session import ComputerUseSession
from agent_host.computer_use.ports import MockOSActionClient, ScriptedGeminiCU, CUTurn
from agent_host.computer_use.types import Screenshot, SessionPolicy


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


def test_governor_caps_runaway():
    os_c = MockOSActionClient(screens=[Screenshot("s", 1000, 1000)])
    # never-done model that keeps clicking
    gem = ScriptedGeminiCU([CUTurn("again", [("click_at", {"x": 1, "y": 1})], False)])
    events = _collect(ComputerUseSession(gem, os_c, SessionPolicy(max_steps=3)), "loop")
    assert events[-1].kind == "error" and "max_steps" in events[-1].error
    assert len(os_c.executed) <= 3
