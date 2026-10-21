# agent_host/computer_use/types.py
"""Shared value types for live computer use."""

from dataclasses import dataclass

#: No act is waited on (or given an expiry) shorter than this (Ruling 84 floor). The
#: session's wait and the IPC expiry both use it, so the expiry never outlives the wait.
MIN_ACT_TIMEOUT_S = 3.0


@dataclass
class SessionPolicy:
    max_steps: int = 40
    max_seconds: float = 300.0
    loop_repeat_limit: int = 4
    # Live session (live_session.py) only:
    perceive_timeout_s: float = 5.0      # per perceive; one retry (Ruling 15)
    max_invalid_turns: int = 3           # consecutive model replies without a valid action
    ask_timeout_s: float = 300.0         # how long ask_user waits for the owner's answer
    precheck_tolerance_pt: float = 8.0   # how far a target's centre may move before acting
    reasoner_timeout_s: float = 90.0     # one model call (Ruling 47)
    act_timeout_s: float = 15.0          # one act round trip; a timeout = unknown outcome
    max_refused_in_row: int = 3          # stale / previously-denied proposals in a row

    @property
    def act_wait_s(self) -> float:
        """How long one act is waited on: ``act_timeout_s`` floored at the minimum."""
        return max(float(self.act_timeout_s), MIN_ACT_TIMEOUT_S)
