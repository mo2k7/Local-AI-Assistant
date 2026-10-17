# agent_host/computer_use/ports.py
from collections.abc import Mapping
from dataclasses import dataclass, field
from typing import Any, Protocol

from agent_host.computer_use.types import ExecResult, Screenshot, VoiceSignal


@dataclass
class CUTurn:
    text: str
    calls: list[tuple[str, dict]]
    done: bool
    # Any safety_decision the model attached to a call. Every action in such a
    # turn needs explicit user approval before it runs (see session.py).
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


# ── Per-action human approval ────────────────────────────────────────────
# The model is an untrusted principal. Inside an (already user-approved)
# session the loop runs autonomously EXCEPT for actions that need a human in
# the loop: every run_shell, every action from a turn carrying a Gemini
# safety_decision, and typed text matching high-stakes hints. The session
# awaits this port BEFORE the action is audited/executed and fails closed on
# anything other than an explicit approval.

APPROVAL_APPROVED = "approved"
APPROVAL_DENIED = "denied"
APPROVAL_TIMEOUT = "timeout"
APPROVAL_DECISIONS = frozenset({APPROVAL_APPROVED, APPROVAL_DENIED, APPROVAL_TIMEOUT})


@dataclass(frozen=True)
class ApprovalRequest:
    """One pending decision the user must make before an action runs.

    ``summary`` is what the user is shown verbatim: the EXACT shell command,
    URL, or text that will be typed. ``action`` is the exact translated action
    dict that will execute if approved (nothing is re-derived afterwards).
    """
    kind: str                                  # primary reason (see reasons)
    action_type: str                           # translated action "type"
    summary: str                               # exact command / URL / text
    action: Mapping[str, Any]                  # the action that would execute
    reasons: tuple[str, ...] = ()              # run_shell / safety_decision / high_stakes_text
    safety: tuple[Mapping[str, Any], ...] = ()  # Gemini safety_decision(s) on this turn


class ActionApprovalClient(Protocol):
    """Ask the human to approve one action. Must return one of
    ``APPROVAL_DECISIONS``; anything else is treated as denied."""

    async def request_approval(self, request: ApprovalRequest) -> str: ...


class DenyAllApprover:
    """Fail-closed default: with no human channel wired, nothing that needs
    approval ever runs."""

    async def request_approval(self, request: ApprovalRequest) -> str:
        return APPROVAL_DENIED


class ScriptedApprover:
    """Deterministic approver for headless tests: replays ``decisions`` in
    order, then ``default``; records every request it was shown."""

    def __init__(self, decisions: list[str] | None = None,
                 default: str = APPROVAL_DENIED):
        self._decisions = list(decisions or [])
        self._default = default
        self.requests: list[ApprovalRequest] = []

    async def request_approval(self, request: ApprovalRequest) -> str:
        self.requests.append(request)
        if self._decisions:
            return self._decisions.pop(0)
        return self._default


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
