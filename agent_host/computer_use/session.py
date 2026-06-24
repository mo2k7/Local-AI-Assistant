# agent_host/computer_use/session.py
import hashlib
import time
from typing import AsyncIterator

from agent_host.computer_use.types import Screenshot, SessionPolicy, StepEvent
from agent_host.computer_use.governor import SafetyGovernor
from agent_host.computer_use.translate import translate_call

_HIGH_STAKES = {"run_shell"}
_HIGH_STAKES_HINTS = ("submit", "send", "buy", "purchase", "delete", "password")


def _is_high_stakes(action: dict) -> bool:
    if action.get("type") in _HIGH_STAKES:
        return True
    text = (action.get("text") or "").lower()
    return any(h in text for h in _HIGH_STAKES_HINTS)


class ComputerUseSession:
    def __init__(self, gemini, os_client, policy: SessionPolicy, audit=None):
        self._gem = gemini
        self._os = os_client
        self._gov = SafetyGovernor(policy)
        self._audit = audit

    def stop(self) -> None:
        self._gov.stop()

    async def run(self, task: str) -> AsyncIterator[StepEvent]:
        start = time.monotonic()
        step = 0
        history: list = []
        while True:
            try:
                shot: Screenshot = await self._os.capture()
            except Exception as exc:  # capture failure (incl. timeout/disconnect)
                # A failed capture means we can no longer see the screen; the model
                # cannot safely re-plan, so emit an error and stop cleanly.
                yield StepEvent(kind="error", error=f"capture_failed: {exc}")
                return
            shot_hash = hashlib.sha256(shot.image_b64.encode()).hexdigest()
            ok, reason = self._gov.should_continue(step, time.monotonic() - start, shot_hash)
            if not ok:
                yield StepEvent(kind="error", error=reason)
                return
            turn = await self._gem.next_actions(task, shot, history)
            if turn.text:
                history.append(("model", turn.text))
            if turn.done and not turn.calls:
                yield StepEvent(kind="done", text=turn.text)
                return
            for name, args in turn.calls:
                action = translate_call(name, args, shot.width_pt, shot.height_pt)
                if action is None:
                    yield StepEvent(kind="step", text=f"skipped unknown action {name}")
                    continue
                hs = _is_high_stakes(action)
                if self._audit is not None:
                    self._audit(action)
                result = await self._os.execute(action)
                yield StepEvent(kind="step", text=turn.text, action=action, high_stakes=hs,
                                error="" if result.ok else result.error)
                history.append(("action", action))
            step += 1
