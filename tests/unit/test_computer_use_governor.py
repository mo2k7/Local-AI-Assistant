# tests/unit/test_computer_use_governor.py
from agent_host.computer_use.governor import SafetyGovernor
from agent_host.computer_use.types import SessionPolicy


def test_step_cap():
    g = SafetyGovernor(SessionPolicy(max_steps=2))
    assert g.should_continue(0, 0.0, "a")[0]
    assert g.should_continue(2, 0.0, "b") == (False, "max_steps")


def test_default_step_count_is_unlimited():
    g = SafetyGovernor(SessionPolicy())
    for step in (0, 39, 40, 41, 10_000, 10**12):
        assert g.should_continue(step, 0.0, str(step)) == (True, "")


def test_wallclock_cap():
    g = SafetyGovernor(SessionPolicy(max_agent_seconds=1.0))
    assert g.should_continue(0, 2.0, "a") == (False, "max_agent_seconds")


def test_loop_detection():
    g = SafetyGovernor(SessionPolicy(loop_repeat_limit=3))
    for _ in range(2):
        assert g.should_continue(0, 0.0, "same")[0]
    assert g.should_continue(0, 0.0, "same") == (False, "no_progress")


def test_kill_switch():
    g = SafetyGovernor(SessionPolicy())
    g.stop()
    assert g.should_continue(0, 0.0, "a") == (False, "killed")
