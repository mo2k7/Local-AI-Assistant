"""Gemini receives only JSON Schema keywords it supports (Lane B files M13).

schemas/files.json is the first schema with allOf/if/then. Gemini's function
declarations support a subset of JSON Schema; an unsupported keyword risks a
rejected request (every chat turn would fail). The conditional rules stay enforced
by the executor's full-schema validation.
"""

from pathlib import Path

import pytest

from agent_host.adapters.storage.in_memory_plan_store import InMemoryPlanStore
from agent_host.adapters.tools.files import FilesPlugin
from agent_host.schema_validator import SchemaValidator
from agent_host.tools.executor import ToolExecutionError, ToolExecutor

REPO = Path(__file__).resolve().parents[2]
CONDITIONAL = {"allOf", "if", "then", "else", "not", "dependentRequired", "dependentSchemas"}


def _keys(node: object) -> set[str]:
    found: set[str] = set()
    if isinstance(node, dict):
        for key, value in node.items():
            if key != "properties":
                found.add(key)
            found |= _keys(value) if key != "properties" else set().union(
                *(_keys(child) for child in value.values())
            )
    elif isinstance(node, list):
        for item in node:
            found |= _keys(item)
    return found


def test_gemini_declarations_have_no_conditional_keywords() -> None:
    tools = SchemaValidator(REPO / "schemas").get_all_tools_for_gemini()
    files = next(tool for tool in tools if tool["name"] == "files")
    assert files["parameters"]["properties"]["action"]["enum"]
    for tool in tools:
        assert not (_keys(tool["parameters"]) & CONDITIONAL), tool["name"]


def test_conditional_rules_are_still_enforced(tmp_path: Path) -> None:
    executor = ToolExecutor(plugins=[
        FilesPlugin(plan_store=InMemoryPlanStore(), allowed_roots=[tmp_path])
    ])
    for arguments in ({"action": "find"}, {"action": "read"}, {"action": "rename",
                                                              "path": str(tmp_path)}):
        with pytest.raises(ToolExecutionError):
            executor.execute("files", arguments)
