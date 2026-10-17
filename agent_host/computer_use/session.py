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
"""

import hashlib
import time
from typing import Any, AsyncIterator

from agent_host.computer_use.governor import SafetyGovernor
from agent_host.computer_use.ports import NullVoiceControl
from agent_host.computer_use.translate import translate_call
from agent_host.computer_use.types import (
    Exchange,
    Screenshot,
    SessionPolicy,
    StepEvent,
    Transcript,
)

_HIGH_STAKES = {"run_shell"}
_HIGH_STAKES_HINTS = ("submit", "send", "buy", "purchase", "delete", "password")


def _is_high_stakes(action: dict) -> bool:
    if action.get("type") in _HIGH_STAKES:
        return True
    text = (action.get("text") or "").lower()
    return any(h in text for h in _HIGH_STAKES_HINTS)


class ComputerUseSession:
    def __init__(self, gemini: Any, os_client: Any, policy: SessionPolicy,
                 audit: Any = None, voice: Any = None):
        self._gem = gemini
        self._os = os_client
        self._gov = SafetyGovernor(policy)
        self._audit = audit
        self._voice = voice if voice is not None else NullVoiceControl()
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

            acknowledge_safety = bool(turn.safety)
            if acknowledge_safety and self._audit is not None:
                self._audit({"type": "safety_decision", "detail": turn.safety})

            for name, args in turn.calls:
                if name == "navigate" and (args or {}).get("url"):
                    self._current_url = str(args["url"])
                action = translate_call(name, args, current.width_pt, current.height_pt)
                if action is None:
                    yield StepEvent(kind="step", text=f"skipped unknown action {name}")
                    continue
                hs = _is_high_stakes(action) or acknowledge_safety
                # Audit-before-execute is a hard invariant: the action is on the
                # append-only log before a single pixel moves.
                if self._audit is not None:
                    self._audit(action)
                result = await self._os.execute(action)
                yield StepEvent(
                    kind="step", text=turn.text, action=action, high_stakes=hs,
                    error="" if result.ok else result.error,
                )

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
                acknowledge_safety=acknowledge_safety,
            ))
            step += 1

    @staticmethod
    def _merge_interjection(existing: str | None, new: str) -> str:
        """Append-only: a second remark before the first is consumed is added,
        not overwritten."""
        return new if not existing else f"{existing} {new}"
