# agent_host/computer_use/governor.py
from agent_host.computer_use.types import SessionPolicy
from collections import deque


class SafetyGovernor:
    def __init__(self, policy: SessionPolicy):
        self._p = policy
        self.stopped = False
        self._last_hash: str | None = None
        self._repeat = 0
        self._states: deque[str] = deque(maxlen=24)
        self.cycle_period = 0
        self._cycle_recovered = False

    def mark_progress(self) -> None:
        self._states.clear()
        self._last_hash = None
        self._repeat = 0
        self.cycle_period = 0

    def recover_cycle(self) -> bool:
        """One re-observation/replan window, without resetting time, steps or Stop."""
        if self.stopped or self._cycle_recovered or not self.cycle_period:
            return False
        self._cycle_recovered = True
        self.mark_progress()  # observation reset, not a claim of verified task progress
        return True

    def stop(self) -> None:
        self.stopped = True

    def should_continue(self, step: int, elapsed: float, screenshot_hash: str) -> tuple[bool, str]:
        self.cycle_period = 0
        if self.stopped:
            return (False, "killed")
        if self._p.max_steps is not None and step >= self._p.max_steps:
            return (False, "max_steps")
        if elapsed >= self._p.max_agent_seconds:  # agent time only (Ruling 112)
            return (False, "max_agent_seconds")
        if not screenshot_hash.startswith("idle-"):
            self._states.append(screenshot_hash)
            states = list(self._states)
            for period in range(2, 9):
                if len(states) >= period * 3 and states[-period:] == states[-period*2:-period] == states[-period*3:-period*2]:
                    self.cycle_period = period
                    return (False, "cycle")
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
