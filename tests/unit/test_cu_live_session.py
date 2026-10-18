"""Tests for the live computer-use session loop (Task 5): perceive → plan → guard →
pre-check → audit → act → post-check, with every port faked."""

from __future__ import annotations

import asyncio
from collections.abc import Callable
from typing import Any

import pytest

from agent_host.computer_use.actions import PlannedAction, validate_action
from agent_host.computer_use.guard import Guard, GuardVerdict
from agent_host.computer_use.live_session import LiveSession, SessionOutcome
from agent_host.computer_use.ports import (
    ActResult,
    PerceptionError,
    act_result_from_payload,
    screen_state_from_payload,
)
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


def screen(
    *elements: Element,
    app: str = "TextEdit",
    bundle: str = "com.apple.TextEdit",
    url: str = "",
    title: str = "Untitled",
    tier: str = "ax",
) -> ScreenState:
    # An empty screenshot is legal (Rulings 21/31): the session must not care.
    return ScreenState(
        screenshot_png_b64="",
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


def done(evidence: str = "The text area shows it") -> Step:
    return act("done", summary="Finished", evidence=evidence)


class Log:
    def __init__(self) -> None:
        self.events: list[tuple[str, Any]] = []

    def add(self, kind: str, data: Any) -> None:
        self.events.append((kind, data))


class FakeReasoner:
    def __init__(self, steps: list[Step | PlannedAction | InvalidTurn]) -> None:
        self.steps = list(steps)
        self.calls: list[dict[str, Any]] = []

    async def next_action(self, task, state, history, steering):
        self.calls.append(
            {"task": task, "state": state, "history": list(history), "steering": list(steering)}
        )
        if not self.steps:
            raise AssertionError("reasoner called more often than scripted")
        step = self.steps.pop(0)
        return step(state) if callable(step) else step


class FakeScreen:
    """Returns the scripted states in order (the last one repeats). An entry may be an
    exception to raise or the string "hang" to never answer."""

    def __init__(self, states: list[Any], log: Log | None = None) -> None:
        self.states = list(states)
        self.count = 0
        self.log = log

    async def perceive(self) -> ScreenState:
        self.count += 1
        item = self.states.pop(0) if len(self.states) > 1 else self.states[0]
        if self.log is not None:
            self.log.add("perceive", item)
        if item == "hang":
            await asyncio.sleep(30)
        if isinstance(item, BaseException):
            raise item
        return item


def ok_result(after: Element | None = None) -> ActResult:
    return ActResult(ok=True, error="", used="ax", precheck={"found": True}, after=after)


class FakeActuator:
    def __init__(self, results: list[ActResult] | None = None, log: Log | None = None) -> None:
        self.results = list(results or [])
        self.payloads: list[dict[str, Any]] = []
        self.log = log

    async def act(self, payload: dict) -> ActResult:
        self.payloads.append(payload)
        if self.log is not None:
            self.log.add("act", payload)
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
        self.delay = delay

    async def ask(self, verdict: GuardVerdict, frame) -> str:
        self.asked.append(verdict)
        if self.delay:
            await asyncio.sleep(self.delay)
        return self.decisions.pop(0) if self.decisions else "deny"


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
            policy or SessionPolicy(perceive_timeout_s=0.5),
        )

    def audit(self, record: dict) -> None:
        self.audits.append(record)
        self.log.add("audit", record)

    async def run(self, task: str = "Add the reminder") -> SessionOutcome:
        return await asyncio.wait_for(self.session.run(task), timeout=10)

    def history(self, call: int) -> list[HistoryItem]:
        return self.reasoner.calls[call]["history"]


# --- the brief's tests ------------------------------------------------------------------


@pytest.mark.asyncio
async def test_happy_path_type_then_done_with_evidence() -> None:
    before, after_typing = notes("Meeting notes"), notes("Meeting notes\nDentist 3pm")
    typed = el(7, "AXTextArea", "Text", TEXT, value="Meeting notes\nDentist 3pm", focused=True)
    h = Harness(
        [act("type_text", element_id=7, text="\nDentist 3pm"), done("#7 ends with Dentist 3pm")],
        [before, before, after_typing],
        results=[ok_result(after=typed)],
    )
    outcome = await h.run()

    assert outcome == SessionOutcome(
        ok=True,
        summary="Finished",
        evidence="#7 ends with Dentist 3pm",
        steps=1,
        error="",
        verified="exact",
    )
    assert h.actuator.payloads == [
        {
            "type": "type_text",
            "element_id": 7,
            "text": "\nDentist 3pm",
            "mode": "insert",
            "expect_role": "AXTextArea",
            "expect_label": "Text",
        }
    ]
    second = h.history(1)
    assert len(second) == 1 and second[0].ok and second[0].action.name == "type_text"
    # Shown before acting: arrow, then the purple outline, then the "acting" step.
    shown = [
        (kind, fields.get("color") or fields.get("status"))
        for kind, fields in h.ui.events
        if kind in ("arrow_to", "outline") or fields.get("status") == "acting"
    ]
    assert shown == [("arrow_to", None), ("outline", "purple"), ("step", "acting")]
    assert h.ui.of("step")[0]["status"] == "planning"
    assert h.ui.of("done") == [{"summary": "Finished"}]
    assert h.ui.of("outline")[0]["color"] == "purple"
    assert h.ui.of("arrow_to")[0] == {"x": 720.0, "y": 460.0, "label": "Text"}


@pytest.mark.asyncio
async def test_stale_element_triggers_reperceive_not_click() -> None:
    planned = screen(el(6, "AXButton", "Share", (1060.0, 160.0, 48.0, 24.0)))
    moved = screen(el(6, "AXButton", "Share", (1060.0, 220.0, 48.0, 24.0)))  # 60 pt lower
    h = Harness(
        [act("click", element_id=6), done()],
        [planned, moved, moved, moved],
    )
    outcome = await h.run()

    assert outcome.ok
    assert h.actuator.payloads == []  # never clicked whatever is now at the old frame
    note = h.history(1)[0]
    assert not note.ok and "changed" in note.note and "nothing was done" in note.note
    # Pre-check perceive, then one confirming re-perceive, then a fresh plan.
    assert h.screen.count >= 3
    assert h.reasoner.calls[1]["state"] is moved


@pytest.mark.asyncio
async def test_precheck_retargets_to_the_fresh_element_id() -> None:
    planned = screen(el(6, "AXButton", "Bold", (500.0, 160.0, 48.0, 24.0)))
    renumbered = screen(
        el(1, "AXButton", "Italic", (560.0, 160.0, 48.0, 24.0)),
        el(12, "AXButton", "Bold", (503.0, 162.0, 48.0, 24.0)),  # within 8 pt
    )
    clicked = screen(el(12, "AXButton", "Bold", (503.0, 162.0, 48.0, 24.0)),
                     title="Untitled — Edited")
    h = Harness([act("click", element_id=6), done()], [planned, renumbered, clicked])
    await h.run()
    assert h.actuator.payloads[0]["element_id"] == 12
    assert h.actuator.payloads[0]["expect_label"] == "Bold"


@pytest.mark.asyncio
async def test_disabled_element_is_stale() -> None:
    planned = screen(el(6, "AXButton", "Send", (500.0, 160.0, 48.0, 24.0)))
    disabled = screen(el(6, "AXButton", "Send", (500.0, 160.0, 48.0, 24.0), enabled=False))
    h = Harness([act("click", element_id=6), done()], [planned, disabled],
                decisions=["once"])
    await h.run()
    assert h.actuator.payloads == []


@pytest.mark.asyncio
async def test_app_precheck_refusal_is_replanned_not_retried() -> None:
    state = screen(el(6, "AXButton", "Bold", (500.0, 160.0, 48.0, 24.0)))
    refused = ActResult(ok=False, error="Element 6 moved; nothing was done.", used="ax",
                        precheck={"found": False, "frame": None, "enabled": True}, after=None)
    h = Harness([act("click", element_id=6), done()], [state], results=[refused])
    outcome = await h.run()
    assert outcome.ok
    assert len(h.actuator.payloads) == 1  # no blind retry
    note = h.history(1)[0]
    assert not note.ok and "nothing was done" in note.note


@pytest.mark.asyncio
async def test_type_text_postcheck_detects_missing_text() -> None:
    state = notes("Meeting notes")
    unchanged = el(7, "AXTextArea", "Text", TEXT, value="Meeting notes", focused=True)
    h = Harness(
        [act("type_text", element_id=7, text="Dentist"), done()],
        [state],
        results=[ok_result(after=unchanged)],
    )
    await h.run()
    item = h.history(1)[0]
    assert not item.ok
    assert "did not appear" in item.note


@pytest.mark.asyncio
async def test_type_text_postcheck_skips_secure_fields() -> None:
    state = screen(el(3, "AXTextField", "Password", (500.0, 300.0, 300.0, 30.0),
                      subrole="AXSecureTextField", secure=True, focused=True))
    after = el(3, "AXTextField", "Password", (500.0, 300.0, 300.0, 30.0),
               subrole="AXSecureTextField", secure=True, focused=True)
    h = Harness([act("type_text", element_id=3, text="hunter2"), done()], [state],
                results=[ok_result(after=after)], decisions=["once"])
    await h.run()
    assert len(h.prompt.asked) == 1 and h.prompt.asked[0].category == "credential"
    assert h.history(1)[0].ok


@pytest.mark.asyncio
async def test_guard_deny_is_told_to_model_and_never_reasked() -> None:
    state = screen(el(6, "AXButton", "Next", (840.0, 520.0, 80.0, 40.0)),
                   app="Google Chrome", bundle="com.google.Chrome",
                   url="https://accounts.example.com/signin")
    h = Harness(
        [act("click", element_id=6), act("double_click", element_id=6), done()],
        [state],
        decisions=["deny"],
    )
    outcome = await h.run()

    assert outcome.ok
    assert h.actuator.payloads == []
    assert len(h.prompt.asked) == 1  # the re-proposal is refused without asking again
    first, second = h.history(2)
    assert not first.ok and "denied by the user" in first.note
    assert not second.ok and "still denied" in second.note
    # The red outline came before the prompt; the decision is audited.
    assert any(fields.get("color") == "red" for fields in h.ui.of("outline"))
    guard_audits = [a for a in h.audits if a["type"] == "computer_guard"]
    assert [a["decision"] for a in guard_audits] == ["deny"]


@pytest.mark.asyncio
async def test_guard_once_acts_and_task_scope_skips_the_next_prompt() -> None:
    state = screen(el(6, "AXButton", "Send", (840.0, 520.0, 80.0, 40.0)),
                   app="Mail", bundle="com.apple.mail")
    sent = screen(el(6, "AXButton", "Send", (840.0, 520.0, 80.0, 40.0)),
                  app="Mail", bundle="com.apple.mail", title="Sent")
    h = Harness(
        [act("click", element_id=6), act("click", element_id=6), done()],
        [state, state, sent, sent, sent],
        decisions=["task"],
    )
    await h.run()
    assert len(h.prompt.asked) == 1
    assert len(h.actuator.payloads) == 2


@pytest.mark.asyncio
async def test_audit_happens_before_act() -> None:
    state = notes("a")
    typed = el(7, "AXTextArea", "Text", TEXT, value="ab", focused=True)
    h = Harness(
        [act("type_text", element_id=7, text="b"), act("key", combo="cmd+s"), done()],
        [state, state, notes("ab"), notes("ab"), screen(el(7, "AXTextArea", "Text", TEXT,
                                                             value="ab"), title="Saved")],
        results=[ok_result(after=typed), ok_result()],
        decisions=["once"],
    )
    await h.run()
    events = [kind for kind, _ in h.log.events if kind in ("audit", "act")]
    acts = [i for i, kind in enumerate(events) if kind == "act"]
    assert len(acts) == 2
    for index in acts:
        assert events[index - 1] == "audit"
    key_step = h.history(2)[1]
    assert key_step.ok and "No visible change" in key_step.note
    action_audits = [a for a in h.audits if a["type"] == "computer_action"]
    assert [a["action"] for a in action_audits] == ["type_text", "key"]
    # Free text sits under "text" (the audit adapter hashes it); never a screenshot.
    assert action_audits[0]["text"]["text"] == "b"
    assert "text" not in action_audits[0]["payload"]
    # Screen-derived labels are free text as well (mail subjects, document names).
    assert action_audits[0]["text"]["expect_label"] == "Text"
    assert "expect_label" not in action_audits[0]["payload"]
    assert action_audits[0]["payload"]["expect_role"] == "AXTextArea"
    assert all("screenshot" not in str(a) for a in h.audits)


@pytest.mark.asyncio
async def test_invalid_model_turns_never_count_as_done() -> None:
    bad_done = PlannedAction(name="done", args={"summary": "Did it", "evidence": ""},
                             intent="finish")
    h = Harness(
        [
            InvalidTurn(reason="No action was taken: reply with one call.", raw_text="Done!"),
            bad_done,  # hand-built: re-validation rejects the missing evidence
            InvalidTurn(reason="Unknown action 'click_at'.", raw_text=""),
        ],
        [notes("x")],
    )
    outcome = await h.run()
    assert not outcome.ok
    assert outcome.summary == ""
    assert "3" in outcome.error and "valid action" in outcome.error
    told = h.history(2)
    assert [item.ok for item in told] == [False, False]
    assert "No action was taken" in told[0].note and "evidence" in told[1].note
    assert h.ui.of("done") == []
    assert h.ui.of("error")


@pytest.mark.asyncio
async def test_invalid_turn_counter_resets_after_a_valid_action() -> None:
    bad = InvalidTurn(reason="No action.", raw_text="")
    h = Harness(
        [bad, bad, act("wait", ms=0), bad, bad, done()],
        [notes("x")],
    )
    outcome = await h.run()
    assert outcome.ok


@pytest.mark.asyncio
async def test_perceive_timeout_reports_and_retries_once() -> None:
    state = notes("x")
    h = Harness([done()], ["hang", state],
                policy=SessionPolicy(perceive_timeout_s=0.05))
    outcome = await h.run()
    assert outcome.ok
    assert any("trying again" in str(fields.get("text", "")) for _, fields in h.ui.events)

    failing = Harness([done()], ["hang", "hang"], policy=SessionPolicy(perceive_timeout_s=0.05))
    outcome = await failing.run()
    assert not outcome.ok
    assert outcome.error == "Could not read the screen after 2 attempts"
    assert failing.reasoner.calls == []
    assert failing.ui.of("error")[-1]["text"] == "Could not read the screen after 2 attempts"

    app_error = Harness([done()], [PerceptionError("Screen Recording permission is not granted"),
                                   state])
    assert (await app_error.run()).ok


@pytest.mark.asyncio
async def test_done_needs_a_final_perceive() -> None:
    h = Harness([done()], [notes("x"), PerceptionError("app hung"),
                           PerceptionError("app hung")])
    outcome = await h.run()
    assert not outcome.ok
    assert h.ui.of("done") == []


@pytest.mark.asyncio
async def test_canvas_tier_reports_visual_verification() -> None:
    canvas = screen(app="Figma", bundle="com.figma.Desktop", tier="canvas")
    h = Harness(
        [act("click", x=600, y=400, why_coordinates="canvas app"), done("The shape is blue")],
        [canvas],
    )
    outcome = await h.run()
    assert outcome.ok and outcome.verified == "visual"
    assert len(h.actuator.payloads) == 1  # no "no visible effect" retry on a canvas
    assert h.history(1)[0].ok


# --- more of the loop -------------------------------------------------------------------


@pytest.mark.asyncio
async def test_click_with_no_visible_effect_is_retried_once() -> None:
    state = screen(el(3, "AXButton", "Refresh", (500.0, 160.0, 48.0, 24.0)))
    h = Harness([act("click", element_id=3), done()], [state])
    await h.run()
    assert len(h.actuator.payloads) == 2
    item = h.history(1)[0]
    assert not item.ok and "no visible effect" in item.note


@pytest.mark.asyncio
async def test_guarded_action_is_never_retried() -> None:
    state = screen(el(3, "AXButton", "Send", (500.0, 160.0, 48.0, 24.0)),
                   app="Mail", bundle="com.apple.mail")
    h = Harness([act("click", element_id=3), done()], [state], decisions=["once"])
    await h.run()
    assert len(h.actuator.payloads) == 1  # "Allow once" covers exactly one action
    assert "no visible effect" in h.history(1)[0].note


@pytest.mark.asyncio
async def test_failed_act_is_reported_to_the_model() -> None:
    state = screen(el(3, "AXButton", "Bold", (500.0, 160.0, 48.0, 24.0)))
    failed = ActResult(ok=False, error="AXPress failed", used="ax",
                       precheck={"found": True, "frame": [500.0, 160.0, 48.0, 24.0],
                                 "enabled": True}, after=None)
    h = Harness([act("click", element_id=3), done()], [state], results=[failed])
    await h.run()
    item = h.history(1)[0]
    assert not item.ok and "AXPress failed" in item.note


@pytest.mark.asyncio
async def test_ask_user_waits_for_the_answer_as_steering() -> None:
    state = notes("x")
    h = Harness([act("ask_user", question="Which colour?"), done()], [state])

    async def answer() -> None:
        while not h.ui.of("step") or not any(
            "Which colour?" in s.get("text", "") for s in h.ui.of("step")
        ):
            await asyncio.sleep(0.005)
        h.session.add_steering("blue")

    outcome, _ = await asyncio.gather(h.run(), answer())
    assert outcome.ok
    assert h.reasoner.calls[1]["steering"] == ["blue"]
    assert h.history(1)[0].action.name == "ask_user"


@pytest.mark.asyncio
async def test_ask_user_without_an_answer_fails() -> None:
    h = Harness([act("ask_user", question="Which?")], [notes("x")],
                policy=SessionPolicy(perceive_timeout_s=0.5, ask_timeout_s=0.05))
    outcome = await h.run()
    assert not outcome.ok and "answer" in outcome.error


@pytest.mark.asyncio
async def test_governor_limits_steps() -> None:
    h = Harness([act("wait", ms=0)] * 5, [notes("a"), notes("b"), notes("c"), notes("d")],
                policy=SessionPolicy(max_steps=2, perceive_timeout_s=0.5))
    outcome = await h.run()
    assert not outcome.ok and "step" in outcome.error.lower()
    assert len(h.reasoner.calls) == 2


@pytest.mark.asyncio
async def test_session_starts_a_new_guard_task() -> None:
    guard = Guard()
    state = screen(el(6, "AXButton", "Send", (840.0, 520.0, 80.0, 40.0)),
                   app="Mail", bundle="com.apple.mail")
    verdict = guard.check(validate_action("click", {"intent": "x", "element_id": 6}, state),
                          state)
    assert verdict is not None
    guard.record(verdict, "task")
    h = Harness([act("click", element_id=6), done()], [state], decisions=["deny"], guard=guard)
    await h.run()
    assert len(h.prompt.asked) == 1  # the previous task's allowance did not carry over


@pytest.mark.asyncio
async def test_model_error_fails_the_session_cleanly() -> None:
    class Boom:
        async def next_action(self, *args: Any) -> Any:
            raise RuntimeError("The model 'gemini-x' returned an error")

    h = Harness([], [notes("x")])
    h.session._reasoner = Boom()  # type: ignore[attr-defined]
    outcome = await h.run()
    assert not outcome.ok and "gemini-x" in outcome.error
    assert h.ui.of("error")


@pytest.mark.asyncio
async def test_guard_timeout_and_unoffered_task_scope_are_denials() -> None:
    state = screen(el(6, "AXButton", "Send", (840.0, 520.0, 80.0, 40.0)),
                   app="Mail", bundle="com.apple.mail")
    h = Harness([act("click", element_id=6), done()], [state], decisions=["timeout"])
    await h.run()
    assert h.actuator.payloads == []
    assert "did not answer" in h.history(1)[0].note

    # "Allow for this task" is not offered for a delete: treated as a denial.
    trash = screen(el(6, "AXButton", "Delete", (840.0, 520.0, 80.0, 40.0)))
    h = Harness([act("click", element_id=6), done()], [trash], decisions=["task"])
    await h.run()
    assert h.actuator.payloads == []
    assert [a["decision"] for a in h.audits if a["type"] == "computer_guard"] == ["deny"]

    # An unknown answer from the prompt is a denial too.
    h = Harness([act("click", element_id=6), done()], [trash], decisions=["yes please"])
    await h.run()
    assert h.actuator.payloads == []


@pytest.mark.asyncio
async def test_malformed_screen_state_is_retried_and_non_action_replies_are_invalid() -> None:
    state = notes("x")
    h = Harness([object(), done()], [ValueError("bad payload"), state])
    outcome = await h.run()
    assert outcome.ok
    assert any("unreadable" in str(f.get("text", "")) for _, f in h.ui.events)
    assert h.history(1)[0].action.name == "invalid_reply"


@pytest.mark.asyncio
async def test_time_limit_stops_the_session() -> None:
    h = Harness([act("wait", ms=0)] * 3, [notes("a"), notes("b")],
                policy=SessionPolicy(max_seconds=0.0, perceive_timeout_s=0.5))
    outcome = await h.run()
    assert not outcome.ok and "without finishing" in outcome.error


@pytest.mark.asyncio
async def test_typed_text_read_back_from_the_fresh_screen_when_after_is_missing() -> None:
    before = notes("Meeting")
    renumbered = screen(el(2, "AXButton", "Bold", (10.0, 10.0, 40.0, 20.0)),
                        el(9, "AXTextArea", "Text", TEXT, value="Meeting Dentist"))
    h = Harness([act("type_text", element_id=7, text="Dentist"), done()],
                [before, before, renumbered], results=[ok_result(after=None)])
    await h.run()
    assert h.history(1)[0].ok
    # A long field (value capped at 200 chars) can't disprove the text.
    long_value = "x" * 200
    long_field = el(7, "AXTextArea", "Text", TEXT, value=long_value, focused=True)
    h = Harness([act("type_text", element_id=7, text="tail"), done()],
                [notes(long_value)], results=[ok_result(after=long_field)])
    await h.run()
    assert h.history(1)[0].ok and "too long" in h.history(1)[0].note
    # No way to read the field back: reported, not failed.
    h = Harness([act("type_text", element_id=7, text="hi"), done()],
                [notes(""), notes(""), screen()], results=[ok_result(after=None)])
    await h.run()
    assert h.history(1)[0].ok and "could not be read back" in h.history(1)[0].note


@pytest.mark.asyncio
async def test_retried_click_failure_is_reported() -> None:
    state = screen(el(3, "AXButton", "Refresh", (500.0, 160.0, 48.0, 24.0)))
    failed = ActResult(ok=False, error="AXPress failed", used="ax", precheck={"found": True},
                       after=None)
    h = Harness([act("click", element_id=3), done()], [state], results=[ok_result(), failed])
    await h.run()
    assert len(h.actuator.payloads) == 2
    assert "retried click failed" in h.history(1)[0].note
    assert len(h.session.history) == 1
    assert h.session.steering == ()


@pytest.mark.asyncio
async def test_acting_without_progress_stops_the_session() -> None:
    # The same screen after four executed actions in a row: stuck, not progressing.
    h = Harness([act("wait", ms=0)] * 8, [notes("same")])
    outcome = await h.run()
    assert not outcome.ok and "stopped changing" in outcome.error
    # Model or owner waits that execute nothing never count as no progress.
    bad = InvalidTurn(reason="No action.", raw_text="")
    h = Harness([bad, bad, act("wait", ms=0), bad, bad, act("wait", ms=0), done()],
                [notes("same")])
    assert (await h.run()).ok


@pytest.mark.asyncio
async def test_precheck_rejects_match_in_another_app() -> None:
    planned = screen(el(6, "AXButton", "Send", (840.0, 520.0, 80.0, 40.0)),
                     app="Mail", bundle="com.apple.mail")
    other_app = screen(el(6, "AXButton", "Send", (840.0, 520.0, 80.0, 40.0)),
                       app="Messages", bundle="com.apple.MobileSMS")
    h = Harness([act("click", element_id=6), done()], [planned, other_app],
                decisions=["once"])
    await h.run()
    assert h.actuator.payloads == []
    assert "changed" in h.history(1)[0].note
    # Same app, another web host: also stale.
    page_a = screen(el(6, "AXLink", "Next", (10.0, 10.0, 60.0, 20.0)),
                    app="Safari", bundle="com.apple.Safari", url="https://a.example/1")
    page_b = screen(el(6, "AXLink", "Next", (10.0, 10.0, 60.0, 20.0)),
                    app="Safari", bundle="com.apple.Safari", url="https://b.example/1")
    h = Harness([act("click", element_id=6), done()], [page_a, page_b], decisions=["task"])
    await h.run()
    assert h.actuator.payloads == []
    # An unparsable URL on both screens is the same (empty) host.
    odd = screen(el(6, "AXButton", "Bold", (10.0, 10.0, 60.0, 20.0)), url="http://[::1")
    odd_after = screen(el(6, "AXButton", "Bold", (10.0, 10.0, 60.0, 20.0)), url="http://[::1",
                       title="Changed")
    h = Harness([act("click", element_id=6), done()], [odd, odd, odd_after])
    await h.run()
    assert len(h.actuator.payloads) == 1


@pytest.mark.asyncio
async def test_guard_rechecked_on_the_fresh_screen() -> None:
    # Planned as a harmless "OK"; by the time it is pressed it confirms a delete.
    planned = screen(el(3, "AXButton", "OK", (800.0, 450.0, 80.0, 30.0)), app="Finder",
                     bundle="com.apple.finder")
    dialog = screen(
        el(1, "AXSheet", "", (500.0, 300.0, 400.0, 200.0)),
        el(2, "AXStaticText", "This item will be deleted immediately.",
           (520.0, 320.0, 360.0, 40.0)),
        el(3, "AXButton", "OK", (800.0, 450.0, 80.0, 30.0)),
        app="Finder",
        bundle="com.apple.finder",
    )
    h = Harness([act("click", element_id=3), done()], [planned, dialog])
    await h.run()
    assert h.actuator.payloads == []
    assert h.prompt.asked == []  # never acted, re-planned instead
    assert "changed" in h.history(1)[0].note


@pytest.mark.asyncio
async def test_guarded_key_after_owner_wait_rechecks_focus() -> None:
    search = el(1, "AXSearchField", "Search", (400.0, 100.0, 300.0, 30.0), focused=True)
    to_field = el(2, "AXTextField", "To", (400.0, 200.0, 300.0, 30.0), focused=True)
    planned = screen(search, app="Mail", bundle="com.apple.mail")
    moved_focus = screen(
        el(1, "AXSearchField", "Search", (400.0, 100.0, 300.0, 30.0)), to_field,
        app="Mail", bundle="com.apple.mail",
    )
    h = Harness([act("key", combo="return"), done()], [planned, moved_focus],
                decisions=["once"])
    await h.run()
    assert len(h.prompt.asked) == 1
    assert h.actuator.payloads == []  # Return would now go to another field
    # Same focus after the wait: it runs.
    sent = screen(search, app="Mail", bundle="com.apple.mail", title="Results")
    h = Harness([act("key", combo="return"), done()], [planned, planned, sent],
                decisions=["once"])
    await h.run()
    assert h.actuator.payloads == [{"type": "key", "combo": "return"}]


@pytest.mark.asyncio
async def test_owner_wait_does_not_count_toward_time_limit() -> None:
    policy = SessionPolicy(max_seconds=0.25, perceive_timeout_s=0.5, ask_timeout_s=5.0)
    h = Harness([act("ask_user", question="Which?"), done()], [notes("x")], policy=policy)

    async def answer_late() -> None:
        await asyncio.sleep(0.4)
        h.session.add_steering("the first one")

    outcome, _ = await asyncio.gather(h.run(), answer_late())
    assert outcome.ok

    state = screen(el(6, "AXButton", "Send", (840.0, 520.0, 80.0, 40.0)),
                   app="Mail", bundle="com.apple.mail")
    sent = screen(el(6, "AXButton", "Send", (840.0, 520.0, 80.0, 40.0)),
                  app="Mail", bundle="com.apple.mail", title="Sent")
    h = Harness([act("click", element_id=6), done()], [state, state, sent],
                decisions=["once"], policy=policy, prompt_delay=0.4)
    outcome = await h.run()
    assert outcome.ok and len(h.actuator.payloads) == 1


# --- payload helpers (for the IPC adapter) -----------------------------------------------


def test_screen_state_payload_distinguishes_app_error_from_malformed() -> None:
    with pytest.raises(PerceptionError, match="permission"):
        screen_state_from_payload({"op_id": "x", "error": "Screen Recording permission"})
    with pytest.raises(ValueError) as info:
        screen_state_from_payload({"op_id": "x", "tier": "ax"})
    assert not isinstance(info.value, PerceptionError)


def test_act_result_from_payload() -> None:
    result = act_result_from_payload(
        {
            "op_id": "o",
            "ok": True,
            "error": "",
            "used": "ax",
            "precheck": {"found": True, "frame": [1, 2, 3, 4], "enabled": True},
            "after": {
                "id": 7, "role": "AXTextArea", "subrole": "", "label": "Text",
                "value": "hi", "frame": [1, 2, 3, 4], "enabled": True, "focused": True,
                "selected": False, "secure": False, "text_selection": None, "actions": [],
            },
        }
    )
    assert result.ok and result.after is not None and result.after.value == "hi"
    assert act_result_from_payload(
        {"ok": False, "error": "nope", "used": "events", "precheck": {}, "after": None}
    ).after is None
    with pytest.raises(ValueError):
        act_result_from_payload({"ok": "yes"})
    for bad in ("nope", {"ok": True, "error": 3}, {"ok": True, "precheck": []}):
        with pytest.raises(ValueError):
            act_result_from_payload(bad)  # type: ignore[arg-type]
