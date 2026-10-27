"""Unit tests for IPC sliding-window rate limiter (Upgrade B)."""

from __future__ import annotations

from unittest.mock import patch

from agent_host.ipc.protocol import ErrorMessage
from agent_host.ipc.server import _SlidingWindowRateLimiter

import pytest


# ---------------------------------------------------------------------------
# 1. Requests under the limit are allowed
# ---------------------------------------------------------------------------


def test_allows_requests_under_limit() -> None:
    limiter = _SlidingWindowRateLimiter(max_requests=5, window_seconds=10)
    results = [limiter.check("c1", "prompt") for _ in range(5)]
    assert results == [True, True, True, True, True]


# ---------------------------------------------------------------------------
# 2. Requests over the limit are blocked
# ---------------------------------------------------------------------------


def test_blocks_request_over_limit() -> None:
    limiter = _SlidingWindowRateLimiter(max_requests=3, window_seconds=10)
    for _ in range(3):
        assert limiter.check("c1", "prompt") is True
    assert limiter.check("c1", "prompt") is False


# ---------------------------------------------------------------------------
# 3. Rate limiter recovers after the window elapses
# ---------------------------------------------------------------------------


def test_recovers_after_window_elapses() -> None:
    limiter = _SlidingWindowRateLimiter(max_requests=2, window_seconds=1)

    # Exhaust the limit at a known point in time.
    with patch("time.monotonic", return_value=100.0):
        assert limiter.check("c1", "prompt") is True
        assert limiter.check("c1", "prompt") is True
        assert limiter.check("c1", "prompt") is False

    # Advance time past the window — requests should be allowed again.
    with patch("time.monotonic", return_value=102.0):
        assert limiter.check("c1", "prompt") is True


# ---------------------------------------------------------------------------
# 4. Exempt methods bypass rate limiting
# ---------------------------------------------------------------------------


def test_exempt_methods_bypass() -> None:
    limiter = _SlidingWindowRateLimiter(max_requests=1, window_seconds=10)

    # Exhaust the single allowed request.
    assert limiter.check("c1", "prompt") is True
    assert limiter.check("c1", "prompt") is False

    # Exempt methods still pass.
    assert limiter.check("c1", "auth.hello") is True
    assert limiter.check("c1", "ping") is True


# ---------------------------------------------------------------------------
# 5. remove_client resets tracking state
# ---------------------------------------------------------------------------


def test_remove_client_cleans_state() -> None:
    limiter = _SlidingWindowRateLimiter(max_requests=2, window_seconds=10)

    assert limiter.check("c1", "prompt") is True
    assert limiter.check("c1", "prompt") is True
    assert limiter.check("c1", "prompt") is False

    limiter.remove_client("c1")

    # After removal the client starts with a fresh window.
    assert limiter.check("c1", "prompt") is True


# ---------------------------------------------------------------------------
# 6. ErrorMessage.RATE_LIMITED code value
# ---------------------------------------------------------------------------


def test_rate_limited_error_code() -> None:
    assert ErrorMessage.RATE_LIMITED == -32013


# ---------------------------------------------------------------------------
# 7. ErrorMessage.rate_limited() produces correct payload
# ---------------------------------------------------------------------------


def test_rate_limited_error_message() -> None:
    err = ErrorMessage.rate_limited("req-1", "too fast")
    assert err.error["code"] == -32013
    assert "Rate limited" in err.error["message"]
    assert "too fast" in err.error["message"]


# ---------------------------------------------------------------------------
# 8. Invalid constructor parameters raise ValueError
# ---------------------------------------------------------------------------


def test_invalid_params_raises_value_error() -> None:
    with pytest.raises(ValueError):
        _SlidingWindowRateLimiter(0, 10)
    with pytest.raises(ValueError):
        _SlidingWindowRateLimiter(5, 0)


# ---------------------------------------------------------------------------
# 9. Rulings 76h/76i: run replies get their own high-capacity bucket
# ---------------------------------------------------------------------------

RUN_REPLIES = ["shell.output", "shell.done", "shell.stop", "shell.jobs",
               "computer.screen_state", "computer.act_result",
               "run.subscribe"]  # agent runs: a board subscribes to every live run at once
OWNER_CONTROLS = ["tool.confirm", "computer.control", "computer.stop",
                  "run.stop", "run.steer", "run.answer",  # agent runs: the owner's own controls
                  "prompt.steer",  # a correction to the owner's running chat prompt
                  "inbox.act", "run.background",  # Session 2: Inbox answers, background moves
                  "run.pause", "run.continue", "prompt.pause", "prompt.continue"]  # pause after a step


class _Clock:
    def __init__(self) -> None:
        self.now = 1000.0

    def __call__(self) -> float:
        return self.now


@pytest.fixture
def clock(monkeypatch: pytest.MonkeyPatch) -> _Clock:
    fake = _Clock()
    monkeypatch.setattr("agent_host.ipc.server.time.monotonic", fake)
    return fake


def test_production_buckets() -> None:
    limiter = _SlidingWindowRateLimiter(max_requests=30, window_seconds=10)
    assert limiter.RUN_REPLY_MAX == 2000 and limiter.RUN_REPLY_WINDOW_S == 10
    assert set(RUN_REPLIES) == limiter.RUN_REPLY_METHODS
    assert set(OWNER_CONTROLS) == limiter.OWNER_CONTROL_METHODS


@pytest.mark.parametrize("method", RUN_REPLIES)
def test_run_replies_do_not_consume_the_general_window(clock: _Clock, method: str) -> None:
    """W1 / 76h: a model running quick commands, or a computer-use observe, sends far more
    than 30 replies in 10 s. They are answers to runs the BACKEND started (it checks run,
    connection and seq itself), so they never use the 30-per-10 s budget of other RPCs."""
    limiter = _SlidingWindowRateLimiter(max_requests=2, window_seconds=10)
    for _ in range(50):
        assert limiter.check("c1", method) is True
    assert limiter.check("c1", "prompt") is True
    assert limiter.check("c1", "prompt") is True
    assert limiter.check("c1", "prompt") is False
    assert limiter.check("c1", method) is True


def test_a_long_observe_then_a_routine_burst_is_never_refused(clock: _Clock) -> None:
    """Final review A I1: a 10 s observe with ~80 ms perceives sends ~33 screen_states,
    then a 5-step routine sends act_result + screen_state per step, all inside 10 s."""
    limiter = _SlidingWindowRateLimiter(max_requests=30, window_seconds=10)
    for _ in range(34):  # observe polls, one every ~0.3 s
        assert limiter.check("c1", "computer.screen_state")
        clock.now += 0.3
    for _ in range(5):   # the routine burst right after it
        assert limiter.check("c1", "computer.act_result")
        assert limiter.check("c1", "computer.screen_state")
        clock.now += 0.05
    # The owner's answer during that burst still lands, and so does a settings RPC.
    assert limiter.check("c1", "tool.confirm")
    assert limiter.check("c1", "settings.get")


def test_sixty_quick_shell_commands_in_one_window_all_land(clock: _Clock) -> None:
    limiter = _SlidingWindowRateLimiter(max_requests=30, window_seconds=10)
    for _ in range(60):
        for method in ("shell.output", "shell.done"):
            assert limiter.check("c1", method)
        clock.now += 0.1


def test_a_flood_beyond_the_bucket_is_dropped_without_stalling_valid_runs(
    clock: _Clock,
) -> None:
    """76i: no longer unlimited. A buggy or compromised app process flooding run replies
    is cut at 2,000 per 10 s; the owner's controls and other RPCs keep their own budgets,
    and valid replies flow again as the window moves on."""
    limiter = _SlidingWindowRateLimiter(max_requests=30, window_seconds=10)
    accepted = sum(limiter.check("c1", "shell.output") for _ in range(2500))
    assert accepted == 2000
    assert limiter.check("c1", "computer.act_result") is False  # same bucket, full
    assert limiter.check("c1", "computer.control") is True      # never starved
    assert limiter.check("c1", "computer.stop") is True
    assert limiter.check("c1", "tool.confirm") is True
    assert limiter.check("c1", "prompt") is True                # its own 30
    assert limiter.check("c2", "shell.done") is True            # per connection
    clock.now += 10.5
    assert limiter.check("c1", "shell.done") is True             # the run carries on


def test_owner_controls_have_their_own_bounded_bucket(clock: _Clock) -> None:
    limiter = _SlidingWindowRateLimiter(max_requests=1, window_seconds=10)
    assert limiter.check("c1", "prompt") is True
    assert limiter.check("c1", "prompt") is False  # general bucket full
    for method in OWNER_CONTROLS:
        assert limiter.check("c1", method) is True
    allowed = sum(limiter.check("c1", "computer.control") for _ in range(1000))
    assert allowed == limiter.OWNER_CONTROL_MAX - len(OWNER_CONTROLS)
    assert limiter.check("c1", "shell.done") is True  # a flood of controls stalls no run


def test_remove_client_clears_every_bucket(clock: _Clock) -> None:
    limiter = _SlidingWindowRateLimiter(max_requests=1, window_seconds=10)
    for _ in range(2000):
        limiter.check("c1", "shell.output")
    assert limiter.check("c1", "shell.output") is False
    limiter.remove_client("c1")
    assert limiter.check("c1", "shell.output") is True


def test_shell_settings_rpcs_stay_rate_limited() -> None:
    limiter = _SlidingWindowRateLimiter(max_requests=1, window_seconds=10)
    assert limiter.check("c1", "shell.allow_list") is True
    assert limiter.check("c1", "shell.allow_remove") is False
