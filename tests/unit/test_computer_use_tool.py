# tests/unit/test_computer_use_tool.py
from agent_host.adapters.tools.computer_use.plugin import ComputerUsePlugin


def test_schema_requires_task():
    p = ComputerUsePlugin()
    assert p.name == "computer_use"
    assert "task" in p.input_schema["required"]
