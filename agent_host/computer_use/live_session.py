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

    # -- owner input -------------------------------------------------------------------

    def add_steering(self, text: str) -> None:
        """An owner message (said, typed, or the answer to ``ask_user``) for the model."""
        message = str(text).strip()
        if message:
            self._steering.append(message)
            self._steering_arrived.set()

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
        self._ui.emit("state", state="running", mode="auto")
        try:
            outcome = await self._loop(task)
        except _SessionFailed as failure:
            outcome = self._failed(failure.message)
        except Exception as exc:  # model/API/IPC errors end the session, cleanly
            logger.warning("computer-use session failed: %s", exc, exc_info=True)
            outcome = self._failed(f"The session stopped: {_one_line(exc)}")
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
        self._ui.emit("state", state="stopped", mode="auto")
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

            reply = await self._reasoner.next_action(
                task, state, list(self._history), list(self._steering)
            )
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
                return await self._finish(action)
            if action.name == "ask_user":
                await self._ask_owner(action)
                state = None
                continue

            next_state = await self._attempt(action, state)
            acted_last = next_state is not None and self._last_step_acted
            state = next_state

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
                return await asyncio.wait_for(self._screen.perceive(), timeout=timeout)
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
        return await self._execute(targeted, fresh, guarded=verdict is not None, decision=decision)

    async def _decide(self, verdict: GuardVerdict) -> Decision | Literal["denied_before"]:
        if self._guard.is_denied(verdict):
            return "denied_before"
        if self._guard.is_preallowed(verdict):
            self._audit_guard(verdict, "task", preallowed=True)
            return "task"
        if verdict.frame is not None:
            self._ui.emit("outline", frame=list(verdict.frame), color="red")
        self._ui.emit("state", state="awaiting_guard", mode="auto")
        waited_from = time.monotonic()
        try:
            answer = await self._prompt.ask(verdict, verdict.frame)
        finally:
            self._owner_wait += time.monotonic() - waited_from
        decision: Decision = answer if answer in _DECISIONS else "deny"
        try:
            self._guard.record(verdict, decision)
        except ValueError:  # e.g. "task" where it is not offered: fail closed
            decision = "deny"
            self._guard.record(verdict, decision)
        self._audit_guard(verdict, decision, preallowed=False)
        self._ui.emit("state", state="running", mode="auto")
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

    def _show_target(self, action: PlannedAction, state: ScreenState) -> Element | None:
        target = state.element(action.args["element_id"]) if "element_id" in action.args else None
        if target is not None:
            x, y = _centre(target.frame)
            self._ui.emit("arrow_to", x=x, y=y, label=target.label)
            self._ui.emit("outline", frame=list(target.frame), color="purple")
        elif "x" in action.args:
            self._ui.emit(
                "arrow_to", x=float(action.args["x"]), y=float(action.args["y"]), label=""
            )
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
        payload = to_payload(action)
        self._audit_action(action, payload, state, decision)  # audit BEFORE execute
        result = await self._actuator.act(payload)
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
    ) -> ScreenState | None:
        target = self._show_target(action, state)
        result = await self._send(action, state, decision)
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
        if not ok and action.name == "click" and not guarded and post.tier == "ax":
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
        """Show the question and wait for the answer, which arrives as steering."""
        question = str(action.args["question"])
        self._ui.emit("step", index=self._step, text=question, status="proposed")
        self._audit(
            {"type": "computer_ask", "step": self._step, "text": {"question": question}}
        )
        before = len(self._steering)
        waited_from = time.monotonic()
        deadline = waited_from + self._policy.ask_timeout_s
        try:
            while len(self._steering) <= before:
                remaining = deadline - time.monotonic()
                if remaining <= 0:
                    raise _SessionFailed("No answer from the owner to the agent's question")
                self._steering_arrived.clear()
                try:
                    await asyncio.wait_for(self._steering_arrived.wait(), timeout=remaining)
                except TimeoutError:
                    continue
        finally:
            self._owner_wait += time.monotonic() - waited_from
        # The answer itself is a steering entry (a "User said:" line), never a note.
        self._history.append(
            HistoryItem(action, True, "Asked the owner; the answer is in the owner's messages.")
        )
        self._ui.emit("step", index=self._step, text=question, status="done")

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
