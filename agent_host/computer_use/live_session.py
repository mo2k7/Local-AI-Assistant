# agent_host/computer_use/live_session.py
"""The live computer-use loop: perceive → plan → guard → pre-check → audit → act →
post-check, one verified step at a time.

Every step starts from a fresh ``ScreenState`` (element ids are only valid within one
perceive). The model's reply is re-validated against that state, classified by the
``Guard`` (a stop for the owner on anything destructive), and checked again just before
acting: the target must still be in a fresh perceive, within ``precheck_tolerance_pt`` of
where it was and enabled, or nothing is done and the model re-plans on the new screen.
The action is written to the audit log before it is sent, and its effect is checked
afterwards (typed text must appear; a click or key must change something).

Nothing the model says is ever taken as success by itself: ``done`` needs evidence and a
final successful perceive, and ``max_invalid_turns`` replies in a row without a valid
action fail the session with a clear message.

Ring rule: standard library plus this package only. The ports (screen, actuator, ui,
guard prompt, audit) are Protocols in ``ports.py``; the IPC adapters implement them.
"""

import asyncio
import logging
import math
import time
import uuid
from collections.abc import Sequence
from dataclasses import dataclass, replace
from typing import Any, Literal, Protocol
from urllib.parse import urlsplit

from agent_host.computer_use.actions import (
    InvalidAction,
    PlannedAction,
    to_payload,
    validate_action,
)
from agent_host.computer_use.controls import (
    WAIT_INTERRUPTING,
    Interrupted,
    SessionControls,
    SteerEvent,
)
from agent_host.computer_use.governor import SafetyGovernor
from agent_host.computer_use.guard import Decision, Guard, GuardVerdict
from agent_host.computer_use.ports import (
    Actuator,
    Auditor,
    GuardPrompt,
    PerceptionError,
    ScreenSource,
    UiSink,
)
from agent_host.computer_use.reasoner import HistoryItem, InvalidTurn
from agent_host.computer_use.screen_state import Element, ScreenState
from agent_host.computer_use.types import SessionPolicy

logger = logging.getLogger(__name__)

PERCEIVE_FAILED = "Could not read the screen after 2 attempts"
#: Name of the history entry that tells the model its reply was not a valid action.
INVALID_REPLY = "invalid_reply"
#: Payload fields holding free text (model-typed text, commands, URLs, and labels or
#: titles read off the screen): audited under ``"text"``, which the adapter hashes.
_FREE_TEXT_FIELDS = ("text", "command", "match", "url", "expect_label", "expect_to_label",
                     "title")
_DECISIONS = frozenset({"deny", "timeout", "once", "task"})
#: Actions whose effect is checked by a change on screen (retry: single clicks only).
_EFFECT_CHECKED = frozenset({"click", "double_click", "right_click", "key"})
_MAX_NOTE_CHARS = 300


@dataclass(frozen=True)
class SessionOutcome:
    """How a session ended. ``verified`` says how ``done`` was confirmed."""

    ok: bool
    summary: str
    evidence: str
    steps: int
    error: str
    verified: Literal["exact", "visual", "none"]


class Planner(Protocol):
    """What the session needs from the reasoner (``Reasoner`` satisfies it)."""

    async def next_action(
        self,
        task: str,
        state: ScreenState,
        history: Sequence[HistoryItem],
        steering: Sequence[str],
    ) -> PlannedAction | InvalidTurn: ...


class _SessionFailed(Exception):
    """Ends the session with ``message`` shown to the owner."""

    def __init__(self, message: str) -> None:
        super().__init__(message)
        self.message = message


class _Stopped(Exception):
    """The owner pressed stop (or the kill switch)."""


class _Superseded(Exception):
    """A plan made before an owner control (steer, pause, take-over, undo) is out of date."""


STOPPED_BY_OWNER = "Stopped by the owner"
HEARD_EFFECT = "adjusting at next step"
ANSWER_EFFECT = "answer received"
#: Actions recorded for undo (scroll, wait and right-click change no content).
_UNDO_TRACKED = frozenset(
    {"click", "double_click", "type_text", "select_text", "key", "drag", "run_shell",
     "navigate", "open_app", "focus_window"}
)
#: Steps that cannot be taken back: undo reports it instead of pretending.
_NOT_UNDOABLE_ACTIONS = frozenset({"run_shell", "navigate", "open_app", "focus_window"})
_NOT_UNDOABLE_CATEGORIES = frozenset(
    {"send_submit", "purchase", "shell", "credential", "permission", "settings",
     "discard_unsaved"}
)
#: Values this long may be cut off (the app caps them), so they can't be restored.
_MAX_RESTORABLE_CHARS = 199


@dataclass(frozen=True)
class _UndoEntry:
    action: PlannedAction
    target: Element | None
    previous_value: str | None  # set only when it can be restored exactly
    category: str | None


def _one_line(text: object, limit: int = _MAX_NOTE_CHARS) -> str:
    flat = " ".join(str(text).split())
    return flat if len(flat) <= limit else flat[:limit] + "…"


def _centre(frame: tuple[float, float, float, float]) -> tuple[float, float]:
    x, y, w, h = frame
    return (x + w / 2, y + h / 2)


def _host(url: str) -> str:
    try:
        return (urlsplit(url).hostname or "").lower() if url else ""
    except ValueError:
        return ""


def _verdict_key(verdict: GuardVerdict | None) -> tuple[str, str] | None:
    return None if verdict is None else (verdict.category.value, verdict.target_key)


def _describe(el: Element) -> str:
    label = _one_line(el.label, 60)
    return f'#{el.id} {el.role} "{label}"' if label else f"#{el.id} {el.role}"


class LiveSession:
    """One live computer-use task on the owner's Mac."""

    def __init__(
        self,
        reasoner: Planner,
        screen: ScreenSource,
        actuator: Actuator,
        ui: UiSink,
        guard: Guard,
        guard_prompt: GuardPrompt,
        audit: Auditor,
        policy: SessionPolicy,
    ) -> None:
        self._reasoner = reasoner
        self._screen = screen
        self._actuator = actuator
        self._ui = ui
        self._guard = guard
        self._prompt = guard_prompt
        self._audit = audit
        self._policy = policy
        self._governor = SafetyGovernor(policy)
        self._history: list[HistoryItem] = []
        self._steering: list[str] = []
        self._steering_arrived = asyncio.Event()
        self._step = 0
        self._executed = 0
        self._started = time.monotonic()
        self._owner_wait = 0.0  # time spent waiting for the owner (not counted as work)
        self._last_step_acted = False
        self._latest_state: ScreenState | None = None
        self._undo_stack: list[_UndoEntry] = []
        self._pending_ask_id: str | None = None
        self._answers = 0
        self._activity = "running"
        self._shown_state: tuple[str, str] | None = None
        self._plan_generation = 0
        self.controls = SessionControls(on_change=self._publish_state, on_steer=self._on_steer)

    # -- owner input -------------------------------------------------------------------

    def add_steering(self, text: str, ask_id: str | None = None) -> bool:
        """An owner message (said, typed, or the answer to ``ask_user``) for the model.

        Returns whether it answered the pending ``ask_user`` question: any message while
        one is pending does, unless it carries the ``ask_id`` of a different question.
        """
        message = str(text).strip()
        if not message:
            return False
        self._steering.append(message)
        answered = self._pending_ask_id is not None and ask_id in (None, self._pending_ask_id)
        if answered:
            self._answers += 1
        self._steering_arrived.set()
        return answered

    def _on_steer(self, event: SteerEvent) -> None:
        """``controls.steer``: compose the steering line and show "heard" immediately."""
        if event.kind == "point":
            message = self._pointed_message(event)
            answered = self.add_steering(message, ask_id="point") if message else False
        else:
            message = (event.text or "").strip()
            answered = self.add_steering(message, ask_id=event.ask_id) if message else False
        if message:
            self._ui.emit("heard", text=message, effect=ANSWER_EFFECT if answered else HEARD_EFFECT)

    def _pointed_message(self, event: SteerEvent) -> str:
        state = self._latest_state
        target = (
            state.element(event.element_id)
            if state is not None and event.element_id is not None
            else None
        )
        if target is not None:
            x, y = _centre(target.frame)
            label = _one_line(target.label, 60).replace('"', "'")
            return (
                f'User pointed at element #{target.id} ({_one_line(target.role, 40)} "{label}" '
                f"at {x:.0f},{y:.0f})"
            )
        if event.point is not None:
            return f"User pointed at the screen point ({event.point[0]:g}, {event.point[1]:g})"
        return ""

    # -- state shown to the owner ------------------------------------------------------

    def _set_activity(self, activity: str) -> None:
        self._activity = activity
        self._publish_state()

    def _publish_state(self) -> None:
        controls = self.controls if hasattr(self, "controls") else None
        state = self._activity
        if controls is not None and self._activity in ("running", "awaiting_step",
                                                         "awaiting_guard"):
            if controls.stopped:
                state = "stopped"
            elif controls.user_driving:
                state = "user_driving"
            elif controls.paused:
                state = "paused"
        mode = controls.mode if controls is not None else "auto"
        if (state, mode) != self._shown_state:
            self._shown_state = (state, mode)
            self._ui.emit("state", state=state, mode=mode)

    @property
    def history(self) -> tuple[HistoryItem, ...]:
        return tuple(self._history)

    @property
    def steering(self) -> tuple[str, ...]:
        return tuple(self._steering)

    # -- the loop ----------------------------------------------------------------------

    async def run(self, task: str) -> SessionOutcome:
        """Run ``task`` until ``done``, a failure, or a governor limit."""
        self._guard.new_task()  # "Allow for this task" never carries over (Ruling 29)
        self._started = time.monotonic()
        self._set_activity("running")
        try:
            outcome = await self._loop(task)
            final = "done"
        except _Stopped:
            self._governor.stop()
            outcome = SessionOutcome(
                ok=False, summary="", evidence="", steps=self._executed,
                error=STOPPED_BY_OWNER, verified="none",
            )
            final = "stopped"
        except _SessionFailed as failure:
            outcome = self._failed(failure.message)
            final = "failed"
        except Exception as exc:  # model/API/IPC errors end the session, cleanly
            logger.warning("computer-use session failed: %s", exc, exc_info=True)
            outcome = self._failed(f"The session stopped: {_one_line(exc)}")
            final = "failed"
        self._audit(
            {
                "type": "computer_session_end",
                "ok": outcome.ok,
                "steps": outcome.steps,
                "verified": outcome.verified,
                "error": outcome.error,
                "text": {"summary": outcome.summary, "evidence": outcome.evidence},
            }
        )
        self._set_activity(final)
        return outcome

    def _failed(self, message: str) -> SessionOutcome:
        self._ui.emit("error", text=message)
        return SessionOutcome(
            ok=False, summary="", evidence="", steps=self._executed, error=message,
            verified="none",
        )

    async def _loop(self, task: str) -> SessionOutcome:
        state: ScreenState | None = None
        acted_last = False
        invalid = 0
        while True:
            if await self._checkpoint():
                state = None  # paused, driven, handed back or undone: look again
            if state is None:
                state = await self._perceive()
            # No-progress counts only screens that followed an executed action: waiting
            # for the model or the owner does not change the screen and is not a loop.
            progress_key = state.fingerprint() if acted_last else f"idle-{self._step}"
            working = time.monotonic() - self._started - self._owner_wait
            go_on, why = self._governor.should_continue(self._step, working, progress_key)
            if not go_on:
                raise _SessionFailed(self._governor_message(why))
            self._step += 1
            acted_last = False
            self._ui.emit(
                "step", index=self._step, text="Planning the next step", status="planning"
            )

            self._plan_generation = self.controls.generation
            try:
                with self.controls.cancel_scope() as scope:
                    reply = await scope.run(
                        self._reasoner.next_action(
                            task, state, list(self._history), list(self._steering)
                        )
                    )
            except Interrupted:
                state = None  # steer / pause / take-over / undo / stop: handled up top
                continue
            if not self._is_current():
                state = None
                continue
            action, problem = self._validated(reply, state)
            if action is None:
                invalid += 1
                self._history.append(
                    HistoryItem(
                        PlannedAction(name=INVALID_REPLY, args={}, intent=""), False, problem
                    )
                )
                self._ui.emit(
                    "step", index=self._step, text="The reply was not a valid action",
                    status="failed",
                )
                if invalid >= self._policy.max_invalid_turns:
                    raise _SessionFailed(
                        f"The model did not produce a valid action {invalid} times in a row"
                    )
                state = None
                continue
            invalid = 0

            if action.name == "done":
                if self.controls.stopped:
                    raise _Stopped
                return await self._finish(action)
            if action.name == "ask_user":
                try:
                    await self._ask_owner(action)
                except Interrupted:
                    pass
                state = None
                continue
            if self.controls.mode == "step":
                decision = await self._propose(action, state)
                if decision == "skip":
                    self._history.append(HistoryItem(
                        action, False, "The owner skipped this step; nothing was done."))
                    self._ui.emit("step", index=self._step, text=action.intent,
                                  status="skipped")
                    continue
                if decision != "go":
                    state = None
                    continue

            try:
                next_state = await self._attempt(action, state)
            except Interrupted:
                self._history.append(HistoryItem(
                    action, False, "Not done: the owner interrupted before deciding."))
                next_state = None
            except _Superseded:
                next_state = None
            acted_last = next_state is not None and self._last_step_acted
            state = next_state

    async def _checkpoint(self) -> bool:
        """Honour the owner's controls between steps. Returns whether to look again."""
        look_again = False
        while True:
            if self.controls.stopped:
                raise _Stopped
            if not self.controls.runnable:
                self._publish_state()
                waited_from = time.monotonic()
                try:
                    await self.controls.wait_runnable()
                finally:
                    self._owner_wait += time.monotonic() - waited_from
                look_again = True
                self._publish_state()
                continue
            if self.controls.take_handed_back():
                self._history.append(HistoryItem(
                    PlannedAction(name="owner_took_over", args={}, intent=""), True,
                    "The user changed things while driving; this is a fresh look at the "
                    "screen.",
                ))
                look_again = True
                continue
            if self.controls.take_undo_request():
                await self._undo()
                look_again = True
                continue
            return look_again

    def _is_current(self) -> bool:
        """Whether no owner control arrived since this step was planned."""
        return self.controls.generation == self._plan_generation and self.controls.runnable

    def _ensure_current(self) -> None:
        if self.controls.stopped:
            raise _Stopped
        if not self._is_current():
            raise _Superseded

    async def _propose(self, action: PlannedAction, state: ScreenState) -> str:
        """Step mode: show the planned step and wait for the owner's Go or Skip."""
        self._point_at(action, state)
        self._ui.emit("step", index=self._step, text=action.intent, status="proposed")
        self._set_activity("awaiting_step")
        waited_from = time.monotonic()
        try:
            decision = await self.controls.wait_step()
        finally:
            self._owner_wait += time.monotonic() - waited_from
            self._set_activity("running")
        if decision == "go" and not self._is_current():
            return "interrupted"
        return decision

    def _governor_message(self, why: str) -> str:
        if why == "max_steps":
            return f"Stopped after {self._policy.max_steps} steps without finishing"
        if why == "max_seconds":
            return f"Stopped after {self._policy.max_seconds:g} s without finishing"
        if why == "no_progress":
            return "Stopped: the screen stopped changing, so the task was not progressing"
        return "Stopped"

    # -- perception --------------------------------------------------------------------

    async def _perceive(self) -> ScreenState:
        """One perceive with a timeout, retried once (Ruling 15)."""
        timeout = self._policy.perceive_timeout_s
        for attempt in (1, 2):
            try:
                state = await asyncio.wait_for(self._screen.perceive(), timeout=timeout)
                self._latest_state = state
                return state
            except TimeoutError:
                reason = f"Reading the screen timed out after {timeout:g} s"
            except PerceptionError as exc:
                reason = f"The app could not read the screen ({_one_line(exc, 120)})"
            except ValueError as exc:
                logger.warning("malformed screen_state: %s", exc)
                reason = "The app sent an unreadable screen description"
            if attempt == 1:
                self._ui.emit(
                    "step", index=max(self._step, 1), text=f"{reason}; trying again",
                    status="planning",
                )
        raise _SessionFailed(PERCEIVE_FAILED)

    # -- validation, guard, pre-check --------------------------------------------------

    @staticmethod
    def _validated(
        reply: object, state: ScreenState
    ) -> tuple[PlannedAction | None, str]:
        """Re-validate the reply against ``state``; never trust the planner's object."""
        if isinstance(reply, InvalidTurn):
            return None, reply.reason
        if not isinstance(reply, PlannedAction):
            return None, "The reply was not an action. Nothing was done."
        try:
            args = {**reply.args, "intent": reply.intent}
            return validate_action(reply.name, args, state), ""
        except InvalidAction as exc:
            return None, exc.reason

    async def _attempt(self, action: PlannedAction, state: ScreenState) -> ScreenState | None:
        """Guard, pre-check, act and post-check one action. Returns the latest perceived
        state to plan the next step on (``None`` to perceive afresh)."""
        self._last_step_acted = False
        verdict = self._guard.check(action, state)
        decision: Decision | Literal["denied_before"] | None = None
        if verdict is not None:
            decision = await self._decide(verdict)
            if decision not in ("once", "task"):
                note = self._refusal_note(verdict, decision)
                self._history.append(HistoryItem(action, False, note))
                self._ui.emit("step", index=self._step, text=action.intent, status="skipped")
                return None

        fresh, targeted = await self._precheck(action, state, verdict)
        if targeted is None:
            self._history.append(HistoryItem(action, False, self._stale_note(action, state)))
            self._ui.emit("step", index=self._step, text=action.intent, status="failed")
            return fresh
        return await self._execute(
            targeted, fresh, guarded=verdict is not None, decision=decision,
            category=verdict.category.value if verdict is not None else None,
        )

    async def _decide(self, verdict: GuardVerdict) -> Decision | Literal["denied_before"]:
        if self._guard.is_denied(verdict):
            return "denied_before"
        if self._guard.is_preallowed(verdict):
            self._audit_guard(verdict, "task", preallowed=True)
            return "task"
        if verdict.frame is not None:
            self._ui.emit("outline", frame=list(verdict.frame), color="red")
        self._set_activity("awaiting_guard")
        waited_from = time.monotonic()
        try:
            # A stop / take-over / pause / undo abandons the card: nothing is recorded.
            with self.controls.cancel_scope(WAIT_INTERRUPTING) as scope:
                answer = await scope.run(self._prompt.ask(verdict, verdict.frame))
        finally:
            self._owner_wait += time.monotonic() - waited_from
            self._set_activity("running")
        decision: Decision = answer if answer in _DECISIONS else "deny"
        try:
            self._guard.record(verdict, decision)
        except ValueError:  # e.g. "task" where it is not offered: fail closed
            decision = "deny"
            self._guard.record(verdict, decision)
        self._audit_guard(verdict, decision, preallowed=False)
        return decision

    def _audit_guard(self, verdict: GuardVerdict, decision: str, *, preallowed: bool) -> None:
        self._audit(
            {
                "type": "computer_guard",
                "step": self._step,
                "category": verdict.category.value,
                "decision": decision,
                "preallowed": preallowed,
                "text": {"what": verdict.full_what, "target_key": verdict.target_key},
            }
        )

    @staticmethod
    def _refusal_note(verdict: GuardVerdict, decision: str) -> str:
        what = _one_line(verdict.what, 200)
        if decision == "denied_before":
            return (
                f"Not done: {what} is still denied by the user (it was not asked again). "
                "Find another way or use ask_user."
            )
        if decision == "timeout":
            return (
                f"Not done: {what} was denied (the user did not answer within the time "
                "limit). Do not try it again; find another way."
            )
        return f"Not done: {what} was denied by the user. Do not try it again; find another way."

    async def _precheck(
        self, action: PlannedAction, state: ScreenState, verdict: GuardVerdict | None
    ) -> tuple[ScreenState, PlannedAction | None]:
        """Just before acting, the screen must still be the one the decision was made on.

        Element targets (and every guarded action) are checked on a fresh perceive: the
        same app and web host, the target found again by role/label within the tolerance
        and enabled (re-targeted to its fresh id, since ids renumber), and the guard's
        verdict on the fresh screen identical to the one decided on. Otherwise nothing is
        done and the model re-plans on the fresh screen. One confirming re-perceive is
        allowed for a screen that is still settling.
        """
        needs_element = "element_id" in action.args or "to_element_id" in action.args
        if not needs_element and verdict is None:
            return state, action
        fresh = state
        for _ in range(2):
            fresh = await self._perceive()
            if fresh.bundle_id != state.bundle_id or _host(fresh.url) != _host(state.url):
                continue
            targeted = self._retarget(action, state, fresh) if needs_element else action
            if targeted is None:
                continue
            if _verdict_key(self._guard.check(targeted, fresh)) != _verdict_key(verdict):
                continue
            return fresh, targeted
        return fresh, None

    def _match(self, old: Element, fresh: ScreenState) -> Element | None:
        tolerance = self._policy.precheck_tolerance_pt
        ox, oy = _centre(old.frame)
        best: tuple[float, Element] | None = None
        for el in fresh.elements:
            if el.role != old.role or el.label != old.label or not el.enabled:
                continue
            cx, cy = _centre(el.frame)
            distance = math.hypot(cx - ox, cy - oy)
            if distance <= tolerance and (best is None or distance < best[0]):
                best = (distance, el)
        return best[1] if best else None

    def _retarget(
        self, action: PlannedAction, planned: ScreenState, fresh: ScreenState
    ) -> PlannedAction | None:
        args = dict(action.args)
        changes: dict[str, str] = {}
        for key, role_field, label_field in (
            ("element_id", "expect_role", "expect_label"),
            ("to_element_id", "expect_to_role", "expect_to_label"),
        ):
            if key not in args:
                continue
            old = planned.element(args[key])
            match = self._match(old, fresh) if old is not None else None
            if match is None:
                return None
            args[key] = match.id
            changes[role_field] = match.role
            changes[label_field] = match.label
        return replace(action, args=args, **changes)

    @staticmethod
    def _stale_note(action: PlannedAction, state: ScreenState) -> str:
        target = state.element(action.args.get("element_id", -1))
        what = _describe(target) if target is not None else "the target"
        return (
            f"The screen changed before acting ({what} moved, disappeared, was disabled, "
            "or the app, page or focus changed), so nothing was done. Re-plan on the new "
            "screen."
        )

    # -- acting ------------------------------------------------------------------------

    def _point_at(self, action: PlannedAction, state: ScreenState) -> Element | None:
        target = state.element(action.args["element_id"]) if "element_id" in action.args else None
        if target is not None:
            x, y = _centre(target.frame)
            self._ui.emit("arrow_to", x=x, y=y, label=target.label)
            self._ui.emit("outline", frame=list(target.frame), color="purple")
        elif "x" in action.args:
            self._ui.emit(
                "arrow_to", x=float(action.args["x"]), y=float(action.args["y"]), label=""
            )
        return target

    def _show_target(self, action: PlannedAction, state: ScreenState) -> Element | None:
        target = self._point_at(action, state)
        self._ui.emit("step", index=self._step, text=action.intent, status="acting")
        return target

    def _audit_action(
        self, action: PlannedAction, payload: dict[str, Any], state: ScreenState,
        decision: str | None,
    ) -> None:
        text = {key: payload[key] for key in _FREE_TEXT_FIELDS if key in payload}
        text["intent"] = action.intent
        if "why_coordinates" in action.args:
            text["why_coordinates"] = action.args["why_coordinates"]
        self._audit(
            {
                "type": "computer_action",
                "step": self._step,
                "action": action.name,
                "payload": {k: v for k, v in payload.items() if k not in _FREE_TEXT_FIELDS},
                "guard": decision,
                "screen": state.fingerprint(),
                "text": text,
            }
        )

    async def _send(
        self, action: PlannedAction, state: ScreenState, decision: str | None
    ) -> Any:
        self._ensure_current()  # never act on a plan an owner control has overtaken
        payload = to_payload(action)
        self._audit_action(action, payload, state, decision)  # audit BEFORE execute
        result = await self._actuator.act(payload)  # never cancelled by a control
        self._executed += 1
        self._last_step_acted = True
        return result

    async def _execute(
        self,
        action: PlannedAction,
        state: ScreenState,
        *,
        guarded: bool,
        decision: str | None,
        category: str | None = None,
    ) -> ScreenState | None:
        self._ensure_current()
        target = self._show_target(action, state)
        result = await self._send(action, state, decision)
        if result.ok and action.name in _UNDO_TRACKED:
            self._undo_stack.append(self._undo_entry(action, target, category))
        if self.controls.stopped:  # the act returned; halt before anything else
            note = "Done just before the owner stopped the session." if result.ok else (
                f"The action failed: {_one_line(result.error, 200)}"
            )
            self._history.append(HistoryItem(action, result.ok, note))
            raise _Stopped
        if not result.ok:
            if result.precheck.get("found") is False:
                note = (
                    "The app found the target had changed when it tried to act, so nothing "
                    "was done. Re-plan on the new screen."
                )
            else:
                note = f"The action failed: {_one_line(result.error, 200)}"
            self._history.append(HistoryItem(action, False, note))
            self._ui.emit("step", index=self._step, text=action.intent, status="failed")
            return None

        post = await self._perceive()
        ok, note = self._post_check(action, state, post, target, result.after)
        if (
            not ok and action.name == "click" and not guarded and post.tier == "ax"
            and self._is_current()
        ):
            retry = self._retarget(action, state, post) if target is not None else action
            if retry is not None:
                result = await self._send(retry, post, decision)
                again = await self._perceive()
                if result.ok:
                    ok, note = self._post_check(retry, post, again, target, result.after)
                    if not ok:
                        note = "The click had no visible effect (tried twice)."
                else:
                    note = f"The retried click failed: {_one_line(result.error, 200)}"
                post, action = again, retry
        self._history.append(HistoryItem(action, ok, note))
        self._ui.emit(
            "step", index=self._step, text=action.intent, status="done" if ok else "failed"
        )
        return post

    def _post_check(
        self,
        action: PlannedAction,
        before: ScreenState,
        after_state: ScreenState,
        target: Element | None,
        after: Element | None,
    ) -> tuple[bool, str]:
        if before.tier == "canvas" or after_state.tier == "canvas":
            return True, "Done; this app is checked from the screenshot only."
        if action.name == "type_text":
            return self._typed_check(action, after_state, target, after)
        if action.name in _EFFECT_CHECKED:
            changed = after_state.fingerprint() != before.fingerprint() or (
                target is not None
                and after is not None
                and (after.value, after.focused, after.selected, after.enabled)
                != (target.value, target.focused, target.selected, target.enabled)
            )
            if not changed:
                if action.name == "key":
                    # Many keys (copy, escape, modifiers) change nothing visible by nature.
                    return True, "No visible change on screen after the key press."
                return False, "The action had no visible effect."
        return True, ""

    def _typed_check(
        self,
        action: PlannedAction,
        after_state: ScreenState,
        target: Element | None,
        after: Element | None,
    ) -> tuple[bool, str]:
        text = str(action.args.get("text", ""))
        secure = (target is not None and target.secure) or (after is not None and after.secure)
        if secure:
            return True, "Typed into a secure field (its value can't be read back)."
        if "\n" in text or "\r" in text:
            return True, "Typed text that includes Return; check the screen for the result."
        receiver = after
        if receiver is None and target is not None:
            # Ids renumber on every perceive: find the field again by role/label/position.
            receiver = self._match(target, after_state)
        if receiver is None:
            return True, "Typed; the field could not be read back."
        if text in receiver.value:
            return True, ""
        if len(receiver.value) >= 200:
            return True, "Typed; the field is too long to confirm the text."
        return False, "The typed text did not appear in the field."

    # -- ask_user and done -------------------------------------------------------------

    async def _ask_owner(self, action: PlannedAction) -> None:
        """Show the question (``ui.ask``, Ruling 44) and wait for the answer, which
        arrives as steering (``add_steering``, optionally carrying the ``ask_id``)."""
        question = str(action.args["question"])
        ask_id = uuid.uuid4().hex
        self._audit(
            {"type": "computer_ask", "step": self._step, "ask_id": ask_id,
             "text": {"question": question}}
        )
        before = self._answers
        self._pending_ask_id = ask_id
        self._ui.emit("ask", ask_id=ask_id, question=question)
        waited_from = time.monotonic()
        try:
            with self.controls.cancel_scope(WAIT_INTERRUPTING) as scope:
                await scope.run(self._wait_for_answer(before))
        except Interrupted:
            self._history.append(HistoryItem(
                action, False, "The question was interrupted before the owner answered."))
            raise
        finally:
            self._pending_ask_id = None
            self._owner_wait += time.monotonic() - waited_from
        # The answer itself is a steering entry (a "User said:" line), never a note.
        self._history.append(
            HistoryItem(action, True, "Asked the owner; the answer is in the owner's messages.")
        )
        self._ui.emit("step", index=self._step, text=question, status="done")

    async def _wait_for_answer(self, before: int) -> None:
        deadline = time.monotonic() + self._policy.ask_timeout_s
        while self._answers <= before:
            remaining = deadline - time.monotonic()
            if remaining <= 0:
                raise _SessionFailed("No answer from the owner to the agent's question")
            self._steering_arrived.clear()
            try:
                await asyncio.wait_for(self._steering_arrived.wait(), timeout=remaining)
            except TimeoutError:
                continue

    # -- undo --------------------------------------------------------------------------

    @staticmethod
    def _undo_entry(
        action: PlannedAction, target: Element | None, category: str | None
    ) -> _UndoEntry:
        previous: str | None = None
        if (
            action.name in ("type_text", "select_text")
            and target is not None
            and not target.secure
            and len(target.value) <= _MAX_RESTORABLE_CHARS
        ):
            previous = target.value
        return _UndoEntry(action=action, target=target, previous_value=previous,
                          category=category)

    def _undo_failed(self, entry: _UndoEntry | None, message: str) -> None:
        self._ui.emit("error", text=message)
        if entry is not None:
            self._history.append(HistoryItem(
                PlannedAction(name="owner_undo", args={}, intent=f"undo {entry.action.name}"),
                False, f"The owner asked to undo the last step; it was not undone: {message}",
            ))

    async def _undo(self) -> None:
        """Undo the last content-changing step, or say plainly that it can't be undone.

        Text typed or selected into a readable field is restored exactly (``set_value``
        with the recorded previous value). Other steps get a best-effort cmd+z, reported
        as such. Shell commands, navigation, submissions, purchases and the like are
        refused. Nothing is ever reported as undone unless the app confirmed the act.
        """
        if not self._undo_stack:
            self._undo_failed(None, "Nothing to undo")
            return
        entry = self._undo_stack[-1]
        name = entry.action.name
        if name in _NOT_UNDOABLE_ACTIONS or entry.category in _NOT_UNDOABLE_CATEGORIES:
            self._undo_failed(entry, f"Can't undo that one ({name.replace('_', ' ')})")
            return

        if entry.previous_value is not None and entry.target is not None:
            fresh = await self._perceive()
            field = self._match(entry.target, fresh)
            if field is None:
                self._undo_failed(entry, "Can't undo that one: the field is no longer on screen")
                return
            payload: dict[str, Any] = {
                "type": "set_value",
                "element_id": field.id,
                "text": entry.previous_value,
                "expect_role": field.role,
                "expect_label": field.label,
            }
            done_note = f"Undid the last step: restored the previous text of {_describe(field)}."
        else:
            payload = {"type": "key", "combo": "cmd+z"}
            done_note = "Tried to undo the last step with cmd+z (best effort; check the screen)."

        self._audit(
            {
                "type": "computer_undo",
                "step": self._step,
                "of": name,
                "payload": {k: v for k, v in payload.items() if k not in _FREE_TEXT_FIELDS},
                "text": {k: payload[k] for k in _FREE_TEXT_FIELDS if k in payload},
            }
        )
        result = await self._actuator.act(payload)
        self._executed += 1
        if not result.ok:
            self._undo_failed(entry, f"Undo failed: {_one_line(result.error, 200)}")
            return
        self._undo_stack.pop()
        self._history.append(HistoryItem(
            PlannedAction(name="owner_undo", args={}, intent=f"undo {name}"), True, done_note))
        self._ui.emit("step", index=self._step, text=done_note, status="done")

    async def _finish(self, action: PlannedAction) -> SessionOutcome:
        """Accept ``done`` only with evidence and a final successful perceive."""
        summary = str(action.args["summary"])
        evidence = str(action.args["evidence"])
        final = await self._perceive()
        verified: Literal["exact", "visual"] = "exact" if final.tier == "ax" else "visual"
        self._audit(
            {
                "type": "computer_done",
                "step": self._step,
                "verified": verified,
                "screen": final.fingerprint(),
                "text": {"summary": summary, "evidence": evidence},
            }
        )
        self._ui.emit("step", index=self._step, text=action.intent, status="done")
        self._ui.emit("done", summary=summary)
        return SessionOutcome(
            ok=True, summary=summary, evidence=evidence, steps=self._executed, error="",
            verified=verified,
        )
