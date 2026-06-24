# tests/unit/test_computer_use_ports.py
import asyncio

from agent_host.computer_use.ports import MockOSActionClient, ScriptedGeminiCU, CUTurn
from agent_host.computer_use.types import Screenshot, ExecResult


def test_mock_os_records_and_returns():
    m = MockOSActionClient(screens=[Screenshot("img", 100, 100)])
    s = asyncio.run(m.capture())
    assert s.width_pt == 100
    r = asyncio.run(m.execute({"type": "click", "x": 1, "y": 2}))
    assert isinstance(r, ExecResult) and r.ok and m.executed == [{"type": "click", "x": 1, "y": 2}]


def test_scripted_gemini_yields_turns_then_done():
    g = ScriptedGeminiCU([CUTurn("looking", [("click_at", {"x": 1, "y": 1})], False), CUTurn("done", [], True)])
    t1 = asyncio.run(g.next_actions("t", Screenshot("a", 1, 1), []))
    assert not t1.done and t1.calls
    t2 = asyncio.run(g.next_actions("t", Screenshot("a", 1, 1), []))
    assert t2.done
