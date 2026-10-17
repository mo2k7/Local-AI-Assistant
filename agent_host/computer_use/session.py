# agent_host/computer_use/session.py
"""The perceive→reason→act→observe loop, in computer-use (CU) protocol shape,
with voice as a concurrent out-of-band channel.

Multi-turn, matching how ``gemini-2.5-computer-use-preview`` actually works: the
model reasons over the current frame, emits ONE next action, and the frame
captured *after* that action rides back to it as a function_response image (the
reasoner assembles that; the session only records neutral ``Exchange``s). The
session imports no ``google.genai`` types, so the whole loop stays verifiable
against mock eyes/brain/voice.

Voice (§9) is not a mode — it's a signal the loop polls, same shape as the
⌘⌥Esc kill switch. We poll TWICE per iteration (before dispatch AND after the
reasoning call, which takes real time) so a hard_stop can preempt a plan already
in flight, and interjections that arrive mid-reasoning are queued, never
dropped.

Human approval (the model is an untrusted principal): the session as a whole
is approved by the user once before it starts, then runs autonomously EXCEPT
for actions that need a human in the loop — every ``run_shell`` (the exact
command is shown), every action from a turn carrying a Gemini
``safety_decision``, and typed text matching high-stakes hints. Those await the
injected ``ActionApprovalClient`` BEFORE they are audited or executed. Only an
explicit approval runs the action (and only then is ``safety_acknowledgement``
sent to Gemini); denial, timeout, an approver error, or no approver at all
means the action is NOT executed and the model is told so.
"""

import hashlib
import json
import time
from typing import Any, AsyncIterator

from agent_host.computer_use.governor import SafetyGovernor
from agent_host.computer_use.ports import (
    APPROVAL_APPROVED,
    APPROVAL_DECISIONS,
    APPROVAL_DENIED,
    APPROVAL_TIMEOUT,
    ApprovalRequest,
    DenyAllApprover,
    NullVoiceControl,
)
from agent_host.computer_use.translate import refusal_reason, translate_call
from agent_host.computer_use.types import (
    CallOutcome,
    Exchange,
    Screenshot,
    SessionPolicy,
    StepEvent,
    Transcript,
)

_HIGH_STAKES = {"run_shell"}
_HIGH_STAKES_HINTS = ("submit", "send", "buy", "purchase", "delete", "password")

# Why an action needs the user's approval (ApprovalRequest.reasons).
REASON_RUN_SHELL = "run_shell"
REASON_SAFETY_DECISION = "safety_decision"
REASON_HIGH_STAKES_TEXT = "high_stakes_text"

# Model-facing function-response errors for calls that did NOT run.
DECLINED_ERROR = (
    "The user DENIED this action in the approval prompt, so it was NOT executed. "
    "Do not repeat it; choose a different approach, or stop and explain."
)
TIMEOUT_ERROR = (
    "No approval was received from the user in time, so this action was NOT "
    "executed (treated as denied). Do not repeat it; choose a different "
    "approach, or stop and explain."
)
SKIPPED_ERROR = "Not executed: an earlier action in this turn was not approved."
STOPPED_ERROR = "Not executed: the user stopped the session."


def _hits_high_stakes_hint(text: object) -> bool:
    if not isinstance(text, str):
        return False
    lowered = text.lower()
    return any(h in lowered for h in _HIGH_STAKES_HINTS)


def _is_high_stakes(action: dict) -> bool:
    if action.get("type") in _HIGH_STAKES:
        return True
    return _hits_high_stakes_hint(action.get("text"))


def approval_reasons(action: dict, *, turn_has_safety: bool) -> list[str]:
    """Why ``action`` must be approved by the user before it runs ([] = no
    approval needed)."""
    reasons: list[str] = []
    if action.get("type") == "run_shell":
        reasons.append(REASON_RUN_SHELL)
    if turn_has_safety:
        reasons.append(REASON_SAFETY_DECISION)
    if _hits_high_stakes_hint(action.get("text")):
        reasons.append(REASON_HIGH_STAKES_TEXT)
    return reasons


def describe_action(action: dict) -> str:
    """What the approval prompt shows. For shell / URL / typed text this is the
    EXACT string that will run, open, or be typed — never a paraphrase."""
    kind = action.get("type")
    if kind == "run_shell":
        return str(action.get("command", ""))
    if kind == "navigate":
        return str(action.get("url", ""))
    if kind == "type_text":
        return str(action.get("text", ""))
    if kind == "open_app":
        return f"open app {action.get('name', '')}"
    if kind == "key":
        return "+".join(str(k) for k in action.get("keys") or [])
    if kind == "click":
        return (f"{action.get('button', 'left')} click x{action.get('count', 1)} "
                f"at ({action.get('x')}, {action.get('y')})")
    return json.dumps(action, sort_keys=True, default=str)


def _safety_for_call(safety: list[dict], index: int, name: str) -> list[dict]:
    """The safety_decision entries that belong to call ``index``. Entries the
    reasoner tagged with an index match exactly; untagged ones match by
    function name (or apply to every call when they carry neither)."""
    out: list[dict] = []
    for entry in safety:
        if not isinstance(entry, dict):
            continue
        tagged = entry.get("index")
        if isinstance(tagged, int):
            if tagged == index:
                out.append(entry)
        elif entry.get("function") in (None, name):
            out.append(entry)
    return out


class ComputerUseSession:
    def __init__(self, gemini: Any, os_client: Any, policy: SessionPolicy,
                 audit: Any = None, voice: Any = None, approver: Any = None):
        self._gem = gemini
        self._os = os_client
        self._gov = SafetyGovernor(policy)
        self._audit = audit
        self._voice = voice if voice is not None else NullVoiceControl()
        # Fail closed: with no human channel wired, nothing that needs
        # approval ever runs.
        self._approver = approver if approver is not None else DenyAllApprover()
        # How long to wait for a spoken reply after an ask_user question.
        self._reply_timeout = max(15.0, min(policy.max_seconds, 120.0))
        # §10: a confident `done` with zero grounding actions is the §7 tell
        # wearing a disguise. We nudge the model to verify on the live screen
        # exactly once before honoring such an answer.
        self._grounding_nudged = False
        # The browser-environment model requires a URL on every function
        # response. We learn it from navigate() calls (and, when the frontend
        # reports one, from the capture) — see build_contents.
        self._current_url = ""

    def stop(self) -> None:
        self._gov.stop()

    @property
    def stopped(self) -> bool:
        return self._gov.stopped

    async def _ask_approval(self, request: ApprovalRequest) -> str:
        """Await the human. Anything but an explicit approval is a denial —
        including approver bugs and unexpected return values."""
        try:
            decision = await self._approver.request_approval(request)
        except Exception:  # CancelledError (task cancel) still propagates
            return APPROVAL_DENIED
        return decision if decision in APPROVAL_DECISIONS else APPROVAL_DENIED

    async def _capture(self) -> Screenshot:
        return await self._os.capture()

    async def run(self, task: str) -> AsyncIterator[StepEvent]:
        start = time.monotonic()
        step = 0
        transcript = Transcript()

        try:
            transcript.initial = await self._capture()
        except Exception as exc:  # can't see the screen → can't safely act
            yield StepEvent(kind="error", error=f"capture_failed: {exc}")
            return

        # A pending interjection is threaded into the NEXT reasoning call rather
        # than dropped; this is the append-only-task behaviour (§9.3) — a voice
        # remark amends the goal, it does not replace it.
        pending_interjection: str | None = None

        while True:
            # ── voice poll #1 (before we spend time reasoning) ──
            sig = await self._voice.poll_signal()
            if sig is not None:
                if sig.kind == "hard_stop":
                    self.stop()
                    yield StepEvent(kind="error", error="voice_stop")
                    return
                if sig.kind == "interject" and sig.transcript:
                    pending_interjection = self._merge_interjection(
                        pending_interjection, sig.transcript)

            current = transcript.latest()
            assert current is not None  # initial is always set before the loop
            shot_hash = hashlib.sha256((current.image_b64 or "").encode()).hexdigest()
            ok, reason = self._gov.should_continue(step, time.monotonic() - start, shot_hash)
            if not ok:
                yield StepEvent(kind="error", error=reason)
                return

            interjection = pending_interjection
            pending_interjection = None
            try:
                turn = await self._gem.next_actions(task, transcript, interjection)
            except Exception as exc:
                yield StepEvent(kind="error", error=f"reason_failed: {exc}")
                return

            # ── voice poll #2 (reasoning took time; a stop must still preempt) ──
            sig = await self._voice.poll_signal()
            if sig is not None:
                if sig.kind == "hard_stop":
                    self.stop()
                    yield StepEvent(kind="error", error="voice_stop")
                    return
                if sig.kind == "interject" and sig.transcript:
                    # Don't drop it — queue for the next turn (the sketch bug the
                    # design doc flagged).
                    pending_interjection = self._merge_interjection(
                        pending_interjection, sig.transcript)

            # ── ternary outcome: ask_user (speak + pause, session stays alive) ──
            if turn.ask_user is not None:
                # §11: the grounding rule binds ask_user too — a spoken *answer*
                # that skipped grounding is the same fabrication with a voice on
                # it. A spoken *question* is fine.
                yield StepEvent(kind="ask", text=turn.ask_user)
                await self._voice.speak(turn.ask_user)
                yield StepEvent(kind="listening")
                reply = await self._voice.wait_for_reply(self._reply_timeout)
                reply_text = reply.transcript if reply and reply.transcript else ""
                if reply is not None and reply.kind == "hard_stop":
                    self.stop()
                    yield StepEvent(kind="error", error="voice_stop")
                    return
                transcript.exchanges.append(Exchange(
                    calls=[("ask_user", {"question": turn.ask_user})],
                    result_screenshot=current,
                    result_url=self._current_url,
                    reply_text=reply_text,
                ))
                step += 1
                continue

            if turn.done and not turn.calls:
                if (
                    not self._grounding_nudged
                    and transcript.substantive_action_count() == 0
                ):
                    # No navigate/click/type behind this answer — verify first.
                    self._grounding_nudged = True
                    pending_interjection = self._merge_interjection(
                        pending_interjection,
                        "Before answering: you have not opened anything or "
                        "interacted with the screen yet. If this needs current, "
                        "external, or on-device information, open the relevant "
                        "app or site and read the real value first, then answer.",
                    )
                    yield StepEvent(kind="step", text="grounding check: verifying on the live screen")
                    continue
                yield StepEvent(kind="done", text=turn.text)
                await self._voice.speak(turn.text)
                return

            safety = [s for s in (turn.safety or []) if isinstance(s, dict)]
            if safety and self._audit is not None:
                self._audit({"type": "safety_decision", "detail": safety})

            outcomes: list[CallOutcome] = []
            halted = False  # a non-approved action ends the rest of this turn
            for index, (name, args) in enumerate(turn.calls):
                if self._gov.stopped:  # kill switch / computer.stop mid-turn
                    yield StepEvent(kind="error", error="killed")
                    return
                if halted:
                    outcomes.append(CallOutcome(executed=False, error=SKIPPED_ERROR))
                    continue
                action = translate_call(name, args, current.width_pt, current.height_pt)
                if action is None:
                    outcomes.append(CallOutcome(
                        executed=False, error=refusal_reason(name, args)))
                    yield StepEvent(
                        kind="step", text=f"skipped unsupported or refused action {name}")
                    continue
                reasons = approval_reasons(action, turn_has_safety=bool(safety))
                hs = _is_high_stakes(action) or bool(reasons)
                acknowledge = False
                if reasons:
                    call_safety = _safety_for_call(safety, index, name)
                    summary = describe_action(action)
                    request = ApprovalRequest(
                        kind=reasons[0],
                        action_type=str(action.get("type", "")),
                        summary=summary,
                        action=dict(action),
                        reasons=tuple(reasons),
                        safety=tuple(call_safety or safety),
                    )
                    decision = await self._ask_approval(request)
                    if self._audit is not None:
                        # The infra audit callback replaces `detail` with a
                        # hash + length unless audit_include_prompt is on.
                        self._audit({
                            "type": "approval",
                            "kind": request.kind,
                            "reasons": list(request.reasons),
                            "action_type": request.action_type,
                            "decision": decision,
                            "detail": summary,
                        })
                    if self._gov.stopped:
                        yield StepEvent(kind="error", error="killed")
                        return
                    if decision != APPROVAL_APPROVED:
                        outcomes.append(CallOutcome(
                            executed=False,
                            error=TIMEOUT_ERROR if decision == APPROVAL_TIMEOUT
                            else DECLINED_ERROR,
                        ))
                        yield StepEvent(
                            kind="step", high_stakes=True,
                            text=f"not approved ({decision}): {request.action_type}",
                        )
                        halted = True
                        continue
                    # Only an explicit user approval acknowledges a Gemini
                    # safety_decision.
                    acknowledge = bool(call_safety)
                if action.get("type") == "navigate":
                    self._current_url = str(action.get("url", ""))
                # Audit-before-execute is a hard invariant: the action is on the
                # append-only log before a single pixel moves.
                if self._audit is not None:
                    self._audit(action)
                result = await self._os.execute(action)
                outcomes.append(CallOutcome(executed=True, safety_acknowledged=acknowledge))
                yield StepEvent(
                    kind="step", text=turn.text, action=action, high_stakes=hs,
                    error="" if result.ok else result.error,
                )

            if self._gov.stopped:
                yield StepEvent(kind="error", error="killed")
                return

            try:
                after = await self._capture()
            except Exception as exc:
                yield StepEvent(kind="error", error=f"capture_failed: {exc}")
                return
            # Prefer a frontend-reported URL when present (authoritative), else
            # keep the last URL we navigated to.
            if after.url:
                self._current_url = after.url
            transcript.exchanges.append(Exchange(
                calls=turn.calls,
                result_screenshot=after,
                result_url=self._current_url,
                outcomes=outcomes,
            ))
            step += 1

    @staticmethod
    def _merge_interjection(existing: str | None, new: str) -> str:
        """Append-only: a second remark before the first is consumed is added,
        not overwritten."""
        return new if not existing else f"{existing} {new}"
