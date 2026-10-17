# tests/unit/test_computer_use_tool.py
from agent_host.adapters.tools.computer_use.plugin import ComputerUsePlugin
from agent_host.contracts.types.result import Failure


def test_schema_requires_task():
    p = ComputerUsePlugin()
    assert p.name == "computer_use"
    assert "task" in p.input_schema["required"]


def test_empty_task_is_validation_failure():
    result = ComputerUsePlugin().execute({"task": "   "})
    assert isinstance(result, Failure)
    assert "non-empty" in result.error.message


def test_direct_execution_fails_closed_never_returns_marker():
    """Anti-fabrication regression (ambition doc §7): a path that executes the
    plugin directly (bypassing the orchestrator interception) must get a loud
    failure, never a delegation marker the model could narrate as success."""
    result = ComputerUsePlugin().execute({"task": "open Safari"})
    assert isinstance(result, Failure)
    assert "NOT operated" in result.error.message
    assert "delegate" not in str(result)
