"""Shared fakes and builders for the live computer-use session tests (Tasks 5 and 6).

Every port is faked; nothing touches the real screen, input or the model.
"""

from __future__ import annotations

import asyncio
import inspect
from collections.abc import Callable
from dataclasses import replace
from typing import Any

from agent_host.computer_use.actions import PlannedAction, validate_action
from agent_host.computer_use.guard import Guard, GuardVerdict
from agent_host.computer_use.live_session import LiveSession, SessionOutcome
from agent_host.computer_use.ports import ActResult
from agent_host.computer_use.reasoner import HistoryItem, InvalidTurn
from agent_host.computer_use.screen_state import Element, ScreenState
from agent_host.computer_use.types import SessionPolicy

# --- builders ---------------------------------------------------------------------------


def el(
    id: int,
    role: str,
    label: str,
    frame: tuple[float, float, float, float] = (100.0, 100.0, 80.0, 24.0),
    *,
    value: str = "",
    focused: bool = False,
    enabled: bool = True,
    secure: bool = False,
    subrole: str = "",
) -> Element:
    return Element(
        id=id,
        role=role,
        subrole=subrole,
        label=label,
        value=value,
        frame=frame,
        enabled=enabled,
        focused=focused,
        selected=False,
        secure=secure,
        text_selection=None,
        actions=("AXPress",),
    )


PNG_1PX = (
    "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg=="
)


def screen(
    *elements: Element,
    app: str = "TextEdit",
    bundle: str = "com.apple.TextEdit",
    url: str = "",
    title: str = "Untitled",
    tier: str = "ax",
    screenshot: str = PNG_1PX,
) -> ScreenState:
    # A tiny real PNG by default; an empty one is legal (Rulings 21/31) and means the
    # model must not use coordinates that turn.
    return ScreenState(
        screenshot_png_b64=screenshot,
        width_pt=1440,
        height_pt=900,
        scale=2.0,
        app_name=app,
        bundle_id=bundle,
        window_title=title,
        url=url,
        elements=tuple(elements),
        truncated=False,
        tier=tier,
    )


TEXT = (320.0, 200.0, 800.0, 520.0)


def notes(value: str, *, id: int = 7) -> ScreenState:
    return screen(el(id, "AXTextArea", "Text", TEXT, value=value, focused=True))


# --- fakes ------------------------------------------------------------------------------

Step = Callable[[ScreenState], PlannedAction | InvalidTurn]


def act(name: str, **args: Any) -> Step:
    def step(state: ScreenState) -> PlannedAction:
        return validate_action(name, {"intent": f"do {name}", **args}, state)

    return step


def done(evidence: str | None = None) -> Step:
    def step(state: ScreenState) -> PlannedAction:
        proof = evidence if evidence is not None else next(
            (e.label for e in state.elements if e.label and not e.secure), state.window_title)
        return validate_action("done", {"intent": "finish", "summary": "Finished", "evidence": proof}, state)
    return step


class Log:
    def __init__(self) -> None:
        self.events: list[tuple[str, Any]] = []

    def add(self, kind: str, data: Any) -> None:
        self.events.append((kind, data))


class FakeReasoner:
    def __init__(self, steps: list[Step | PlannedAction | InvalidTurn]) -> None:
        self.steps = list(steps)
        self.calls: list[dict[str, Any]] = []

    async def next_action(self, task, state, history, steering, pointed_at=None):
        self.calls.append(
            {"task": task, "state": state, "history": list(history), "steering": list(steering),
             "pointed_at": pointed_at}
        )
        if not self.steps:
            raise AssertionError("reasoner called more often than scripted")
        step = self.steps.pop(0)
        result = step(state) if callable(step) else step
        if inspect.isawaitable(result):
            result = await result
        return result


class FakeScreen:
    """Returns the scripted states in order (the last one repeats). An entry may be an
    exception to raise or the string "hang" to never answer."""

    def __init__(self, states: list[Any], log: Log | None = None) -> None:
        self.states = list(states)
        self.count = 0
        self.log = log
        self.last_state: Any = None
        self.audit_recheck: Any = None
        #: ``want_image`` of every perceive, in order (A2: only a capture that is read
        #: asks for the screenshot).
        self.want_image: list[bool] = []

    @property
    def image_captures(self) -> int:
        """How many perceives asked for a screenshot (each costs a capture + encode)."""
        return sum(self.want_image)

    async def perceive(self, *, want_image: bool = True) -> ScreenState:
        self.count += 1
        self.want_image.append(want_image)
        if self.audit_recheck is not None:
            # The async fake audit makes no external UI change. Explicitly
            # provide its new durability-boundary freshness observation without
            # consuming the script's next post-act screen.
            item, self.audit_recheck = self.audit_recheck, None
        else:
            item = self.states.pop(0) if len(self.states) > 1 else self.states[0]
        self.last_state = item
        if self.log is not None:
            self.log.add("perceive", item)
        if item == "hang":
            await asyncio.sleep(30)
        if isinstance(item, BaseException):
            raise item
        if not want_image and isinstance(item, ScreenState):
            # What the app does: no capture, no encode, still the elements and the scan.
            # image_omitted is what the backend's adapter adds (IPCScreenSource).
            return replace(item, screenshot_png_b64="", image_omitted=True)
        return item


def ok_result(after: Element | None = None) -> ActResult:
    return ActResult(ok=True, error="", used="ax", precheck={"found": True}, after=after)


class FakeActuator:
    def __init__(self, results: list[ActResult] | None = None, log: Log | None = None) -> None:
        self.results = list(results or [])
        self.payloads: list[dict[str, Any]] = []
        self.perceive_ids: list[int | None] = []
        self.log = log
        #: When set, each act waits for this event (to test controls arriving mid-act).
        self.gate: asyncio.Event | None = None
        self.started = asyncio.Event()
        self.finished: list[dict[str, Any]] = []

    async def act(self, payload: dict, *, perceive_id: int | None = None) -> ActResult:
        self.payloads.append(payload)
        self.perceive_ids.append(perceive_id)
        if self.log is not None:
            self.log.add("act", payload)
        self.started.set()
        if self.gate is not None:
            await self.gate.wait()
        self.finished.append(payload)
        return self.results.pop(0) if self.results else ok_result()


class FakeUi:
    def __init__(self) -> None:
        self.events: list[tuple[str, dict[str, Any]]] = []

    def emit(self, kind: str, **fields: Any) -> None:
        self.events.append((kind, fields))

    def kinds(self) -> list[str]:
        return [kind for kind, _ in self.events]

    def of(self, kind: str) -> list[dict[str, Any]]:
        return [fields for k, fields in self.events if k == kind]


class FakeGuardPrompt:
    def __init__(self, decisions: list[str] | None = None, delay: float = 0.0) -> None:
        self.decisions = list(decisions or [])
        self.asked: list[GuardVerdict] = []
        self.actions: list[Any] = []
        self.owner_auth: list[bool] = []
        self.delay = delay

    async def ask(self, verdict: GuardVerdict, frame, action=None, *, owner_auth: bool = False) -> str:
        self.asked.append(verdict)
        self.actions.append(action)
        self.owner_auth.append(owner_auth)
        if self.delay:
            await asyncio.sleep(self.delay)
        return self.decisions.pop(0) if self.decisions else "deny"


def harness_policy(**overrides: Any) -> SessionPolicy:
    """The policy every harness session runs with unless a test passes its own: a short
    perceive timeout and NO settle re-read (``settle_ms=0``), so a test whose click leaves the
    screen unchanged doesn't sleep 300 ms. Settle tests opt in explicitly (``settle_ms=...``);
    the product default stays ``SessionPolicy().settle_ms`` (300)."""
    return SessionPolicy(**{"perceive_timeout_s": 0.5, "settle_ms": 0, **overrides})


class Harness:
    def __init__(
        self,
        steps: list[Any],
        states: list[Any],
        *,
        results: list[ActResult] | None = None,
        decisions: list[str] | None = None,
        policy: SessionPolicy | None = None,
        guard: Guard | None = None,
        prompt_delay: float = 0.0,
        shell_redactor: Callable[[str], str] | None = None,
        access_mode: Callable[[], Any] | None = None,
    ) -> None:
        self.log = Log()
        self.reasoner = FakeReasoner(steps)
        self.screen = FakeScreen(states, self.log)
        self.actuator = FakeActuator(results, self.log)
        self.ui = FakeUi()
        self.guard = guard or Guard()
        self.prompt = FakeGuardPrompt(decisions, prompt_delay)
        self.audits: list[dict[str, Any]] = []
        self.session = LiveSession(
            self.reasoner,
            self.screen,
            self.actuator,
            self.ui,
            self.guard,
            self.prompt,
            self.audit,
            policy or harness_policy(),
            shell_output_redactor=shell_redactor,
            access_mode=access_mode,
        )

    async def audit(self, record: dict) -> None:
        self.audits.append(record)
        self.log.add("audit", record)
        if record["type"] == "computer_action":
            target = self.screen
            while hasattr(target, "inner"):
                target = target.inner
            if isinstance(target, FakeScreen):
                target.audit_recheck = target.last_state

    async def run(self, task: str = "Add the reminder") -> SessionOutcome:
        return await asyncio.wait_for(self.session.run(task), timeout=10)

    def history(self, call: int) -> list[HistoryItem]:
        return self.reasoner.calls[call]["history"]
