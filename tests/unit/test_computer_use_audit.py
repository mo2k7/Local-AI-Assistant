# tests/unit/test_computer_use_audit.py
from agent_host.audit_logger import EventType


def test_computer_action_event_exists():
    assert hasattr(EventType, "COMPUTER_ACTION")
    assert str(EventType.COMPUTER_ACTION)
