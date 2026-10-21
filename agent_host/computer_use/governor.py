# agent_host/computer_use/governor.py
from agent_host.computer_use.types import SessionPolicy


class SafetyGovernor:
    def __init__(self, policy: SessionPolicy):
        self._p = policy
        self.stopped = False
        self._last_hash: str | None = None
        self._repeat = 0

    def stop(self) -> None:
        self.stopped = True

    def should_continue(self, step: int, elapsed: float, screenshot_hash: str) -> tuple[bool, str]:
        if self.stopped:
            return (False, "killed")
        if step >= self._p.max_steps:
            return (False, "max_steps")
        if elapsed >= self._p.max_agent_seconds:  # agent time only (Ruling 112)
            return (False, "max_agent_seconds")
        if screenshot_hash == self._last_hash:
            self._repeat += 1
            # _repeat counts identical screenshots after the first; the first
            # occurrence is the baseline. Trip once we have seen the same hash
            # loop_repeat_limit times in total (i.e. _repeat == limit - 1).
            if self._repeat >= self._p.loop_repeat_limit - 1:
                return (False, "no_progress")
        else:
            self._repeat = 0
            self._last_hash = screenshot_hash
        return (True, "")
