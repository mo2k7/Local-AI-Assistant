# tests/unit/test_computer_use_runner.py
import asyncio

from agent_host.computer_use.runner import ComputerUseRunner
from agent_host.computer_use.session import ComputerUseSession
from agent_host.computer_use.ports import MockOSActionClient, ScriptedGeminiCU, CUTurn
from agent_host.computer_use.types import Screenshot, SessionPolicy


def test_runner_forwards_all_events():
    emitted = []

    async def emit(ev):
        emitted.append(ev)

    def factory():
        os_c = MockOSActionClient([Screenshot("s", 1000, 1000)])
        gem = ScriptedGeminiCU([
            CUTurn("c", [("click_at", {"x": 1, "y": 1})], False),
            CUTurn("done", [], True),
        ])
        return ComputerUseSession(gem, os_c, SessionPolicy())

    asyncio.run(ComputerUseRunner(factory, emit).run("t"))
    assert [e.kind for e in emitted][-1] == "done"
    assert any(e.kind == "step" for e in emitted)
