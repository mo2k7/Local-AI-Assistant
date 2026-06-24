# agent_host/computer_use/ports.py
from dataclasses import dataclass
from typing import Protocol

from agent_host.computer_use.types import Screenshot, ExecResult


@dataclass
class CUTurn:
    text: str
    calls: list[tuple[str, dict]]
    done: bool


class OSActionClient(Protocol):
    async def capture(self) -> Screenshot: ...
    async def execute(self, action: dict) -> ExecResult: ...


class GeminiCUClient(Protocol):
    async def next_actions(self, task: str, screenshot: Screenshot, history: list) -> CUTurn: ...


class MockOSActionClient:
    def __init__(self, screens: list[Screenshot]):
        self._screens = list(screens)
        self._i = 0
        self.executed: list[dict] = []

    async def capture(self) -> Screenshot:
        s = self._screens[min(self._i, len(self._screens) - 1)]
        self._i += 1
        return s

    async def execute(self, action: dict) -> ExecResult:
        self.executed.append(action)
        return ExecResult(ok=True)


class ScriptedGeminiCU:
    def __init__(self, turns: list[CUTurn]):
        self._turns = list(turns)
        self._i = 0

    async def next_actions(self, task, screenshot, history) -> CUTurn:
        t = self._turns[min(self._i, len(self._turns) - 1)]
        self._i += 1
        return t
