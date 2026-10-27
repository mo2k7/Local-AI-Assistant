"""Session 3 (lead + workers): RunSpec.lead_session, the chat session that delegated a run."""

import pytest

from agent_host.contracts.types.runs import RunId, RunSpec

PARENT = RunId("run-" + "a" * 32)


def test_lead_session_validated_and_on_the_wire():
    spec = RunSpec("Compare hugo", lead_session="session-1234")
    assert spec.to_wire()["lead_session"] == "session-1234"
    assert "lead_session" not in RunSpec("Compare hugo").to_wire()   # fixtures unchanged


@pytest.mark.parametrize("bad", ["", "a b", "x" * 200, 5, "../etc"])
def test_lead_session_rejects_non_ids(bad):
    with pytest.raises(ValueError):
        RunSpec("t", lead_session=bad)


def test_a_child_has_one_lead():
    with pytest.raises(ValueError):
        RunSpec("t", parent=PARENT, lead_session="session-1")


def test_run_start_cannot_set_lead_session():
    with pytest.raises(ValueError):
        RunSpec.from_wire({"task": "t", "lead_session": "session-1"})
