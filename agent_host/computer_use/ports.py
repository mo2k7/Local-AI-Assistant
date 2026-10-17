# agent_host/computer_use/ports.py
from dataclasses import dataclass, field
from typing import Protocol

from agent_host.computer_use.types import ExecResult, Screenshot, VoiceSignal


@dataclass
class CUTurn:
    text: str
    calls: list[tuple[str, dict]]
    done: bool
    # Any safety_decision the model attached to a call (flag, don't block).
    safety: list[dict] = field(default_factory=list)
    # §9 ternary outcome: when set, the model wants to SAY something and keep
    # the session alive (a spoken clarifying question), distinct from `done`
    # (final answer, session ends) and actions.
    ask_user: str | None = None

    @property
    def kind(self) -> str:
        if self.ask_user is not None:
            return "ask_user"
        if self.calls:
            return "actions"
        return "done"


class OSActionClient(Protocol):
    async def capture(self) -> Screenshot: ...
    async def execute(self, action: dict) -> ExecResult: ...


class GeminiCUClient(Protocol):
    async def next_actions(
        self, task: str, transcript: object, user_interjection: str | None = None
    ) -> CUTurn: ...


class VoiceControlClient(Protocol):
    """The third faculty (ears + mouth), bolted onto the loop as an out-of-band
    channel — NOT a mode the session enters. ``poll_signal`` must be
    non-blocking so a hard_stop can preempt a reasoning call already in flight;
    ``speak`` renders a spoken line; ``wait_for_reply`` blocks (bounded) for the
    user's answer to a spoken question."""

    async def poll_signal(self) -> VoiceSignal | None: ...
    async def speak(self, text: str) -> None: ...
    async def wait_for_reply(self, timeout: float) -> VoiceSignal | None: ...


class NullVoiceControl:
    """Default for typed-only sessions: no ears, no mouth. Every poll is silent,
    so the loop behaves exactly as it did before voice existed."""

    async def poll_signal(self) -> VoiceSignal | None:
        return None

    async def speak(self, text: str) -> None:
        return None

    async def wait_for_reply(self, timeout: float) -> VoiceSignal | None:
        return None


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
    """Deterministic reasoner for headless tests: replays a fixed list of turns
    regardless of the transcript, so the session loop is exercised end-to-end
    without a Mac or an API key."""

    def __init__(self, turns: list[CUTurn]):
        self._turns = list(turns)
        self._i = 0

    async def next_actions(self, task, transcript, user_interjection=None) -> CUTurn:
        t = self._turns[min(self._i, len(self._turns) - 1)]
        self._i += 1
        return t
