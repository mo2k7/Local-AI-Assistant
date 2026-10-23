# agent_host/computer_use/types.py
"""Shared value types for live computer use."""

import math
import os
from dataclasses import dataclass

#: No act is waited on (or given an expiry) shorter than this (Ruling 84 floor). The
#: session's wait and the IPC expiry both use it, so the expiry never outlives the wait.
MIN_ACT_TIMEOUT_S = 3.0
#: What a non-finite (NaN, infinite) act timeout means: the SessionPolicy default.
DEFAULT_ACT_TIMEOUT_S = 15.0
#: Ruling 111: a run_shell act runs a command, which may take a while.
DEFAULT_SHELL_ACT_TIMEOUT_S = 60.0


def floored_act_timeout(seconds: float, default: float = DEFAULT_ACT_TIMEOUT_S) -> float:
    """The act timeout actually used: non-finite becomes the default, then the floor."""
    value = float(seconds)
    if not math.isfinite(value):
        value = default
    return max(value, MIN_ACT_TIMEOUT_S)


#: Key presses (canonical combo spelling, see ``actions.canonical_combo``) that never get the
#: ``SessionPolicy.settle_ms`` re-read: their effect is invisible to the AX fingerprint by
#: nature (copy, select all, a bare modifier), so waiting would only slow the loop. Escape is
#: deliberately not here: it often closes a menu or sheet a beat later.
NO_SETTLE_KEYS = frozenset({"cmd+c", "cmd+a", "cmd", "shift", "option", "ctrl", "fn"})


@dataclass
class SessionPolicy:
    # No default step cap; trusted callers can still request a finite budget.
    max_steps: int | None = None
    # Ruling 112: active agent time only; owner waits (cards, questions, step-mode Go,
    # pause, take-over) are not counted.
    max_agent_seconds: float = 600.0
    max_model_calls: int | None = None
    loop_repeat_limit: int = 4
    # Live session (live_session.py) only:
    perceive_timeout_s: float = 5.0      # per perceive; one retry (Ruling 15)
    max_invalid_turns: int = 3           # consecutive model replies without a valid action
    ask_timeout_s: float = 300.0         # how long ask_user waits for the owner's answer
    precheck_tolerance_pt: float = 8.0   # how far a target's centre may move before acting
    reasoner_timeout_s: float = 90.0     # one model call (Ruling 47)
    # One act round trip; a timeout = unknown outcome.
    act_timeout_s: float = DEFAULT_ACT_TIMEOUT_S
    # One run_shell act (Ruling 111); the app kills the command at the act's expiry.
    shell_act_timeout_s: float = DEFAULT_SHELL_ACT_TIMEOUT_S
    max_refused_in_row: int = 3          # stale / previously-denied proposals in a row
    # After a click, double_click, key or navigate that left the screen unchanged: wait this
    # long, look once more (text only), and only then call it "no visible effect". Agent
    # time, not owner wait. 0 turns the settle re-read off. Keys in NO_SETTLE_KEYS skip it.
    settle_ms: int = 300

    @classmethod
    def from_environment(cls) -> "SessionPolicy":
        """Only the host sets budgets; function-call arguments cannot raise them."""
        seconds = float(os.environ.get("AI_AGENT_COMPUTER_ACTIVE_SECONDS", "3600"))
        calls = int(os.environ.get("AI_AGENT_COMPUTER_MODEL_CALLS", "2000"))
        if not math.isfinite(seconds) or not 60 <= seconds <= 86400 or not 1 <= calls <= 10000:
            raise ValueError("Computer budgets require 60–86400 seconds and 1–10000 model calls")
        return cls(max_agent_seconds=seconds, max_model_calls=calls)

    @property
    def act_wait_s(self) -> float:
        """How long one act is waited on: ``act_timeout_s`` floored at the minimum."""
        return floored_act_timeout(self.act_timeout_s)

    def act_wait_for(self, action_name: str) -> float:
        """How long an act of ``action_name`` is waited on (and its expiry, minus 1 s):
        run_shell gets ``shell_act_timeout_s`` (Ruling 111), every other act ``act_wait_s``."""
        if action_name == "run_shell":
            return floored_act_timeout(self.shell_act_timeout_s, DEFAULT_SHELL_ACT_TIMEOUT_S)
        return self.act_wait_s
