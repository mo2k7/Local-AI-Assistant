"""Runtime-loaded prompts, schemas and config must not name retired tools (Lane B I5).

Lane B replaced search_files/read_document/plan_ops/apply_ops/create_directory/open_item
with one `files` tool and removed the planner and image generation. The base system
prompt still told the model to call them, so it issued unsupported calls. Every text
the backend loads at runtime (or hands the model) is checked here, so a future rename
cannot leave stale routing behind.
"""

import json
import re
from pathlib import Path

import pytest

from agent_host.adapters.modes.direct.handler import DirectModeHandler
from agent_host.system_prompt import (
    build_device_context_block,
    build_system_prompt,
    load_system_prompt,
)

REPO = Path(__file__).resolve().parents[2]

RETIRED_TOOLS = (
    "search_files", "read_document", "plan_ops", "apply_ops", "create_directory", "open_item",
    "generate_image", "planner", "get_metadata", "read_text", "extract_content",
    "take_note", "update_note", "format_note", "merge_notes", "reorder_notes",
    "summarize_note", "generate_quiz",
)
_RETIRED = re.compile(r"\b(" + "|".join(RETIRED_TOOLS) + r")\b")
# `planner` is also an ordinary English word; only its tool forms are retired.
_PLANNER_TOOL = re.compile(r"`planner`|\bplanner\b(?= (?:tool|to analy))")


def _retired_names(text: str) -> list[str]:
    found = [m.group(1) for m in _RETIRED.finditer(text) if m.group(1) != "planner"]
    found += [m.group(0) for m in _PLANNER_TOOL.finditer(text)]
    return sorted(set(found))


def _catalog_tools() -> list[dict]:
    from agent_host.schema_validator import SchemaValidator

    return SchemaValidator(REPO / "schemas").get_all_tools_for_gemini()


def test_loaded_base_prompt_names_no_retired_tool() -> None:
    assert _retired_names(load_system_prompt()) == []


def test_full_runtime_system_prompt_names_no_retired_tool() -> None:
    prompt = build_system_prompt(tools=_catalog_tools())
    assert _retired_names(prompt) == []
    for addition in (DirectModeHandler().get_system_prompt_addition(),):
        assert _retired_names(addition) == []
    ios = build_device_context_block({"platform": "iOS", "device_name": "Phone"})
    assert _retired_names(ios) == []


def _schema_vocabulary() -> set[str]:
    """Argument names and enum values the schemas define (legitimately backticked)."""
    words: set[str] = set()

    def walk(node: object) -> None:
        if isinstance(node, dict):
            for key, value in node.items():
                if key == "properties" and isinstance(value, dict):
                    words.update(value)
                if key == "enum" and isinstance(value, list):
                    words.update(str(item) for item in value)
                walk(value)
        elif isinstance(node, list):
            for item in node:
                walk(item)

    for schema in (REPO / "schemas").glob("*.json"):
        walk(json.loads(schema.read_text()))
    return words


def test_loaded_base_prompt_mentions_only_catalog_tools() -> None:
    """Every `name` the base prompt tells the model to use or call is a catalog tool."""
    catalog = {tool["name"] for tool in _catalog_tools()}
    prompt = load_system_prompt()
    used = set(re.findall(r"\b(?:[Uu]se|[Cc]all) (?:the )?`([a-z_]+)`", prompt))
    used |= set(re.findall(r"`([a-z_]+)` tool\b", prompt))
    markdown_words = {"code"}  # "Use `code` for identifiers" is formatting advice
    unknown = used - catalog - _schema_vocabulary() - markdown_words
    assert unknown == set(), sorted(unknown)
    assert {"files", "browse_web", "manage_notes", "read_screen"} <= used


@pytest.mark.parametrize("schema", sorted((REPO / "schemas").glob("*.json")), ids=lambda p: p.name)
def test_schemas_name_no_retired_tool(schema: Path) -> None:
    assert _retired_names(json.dumps(json.loads(schema.read_text()))) == []


@pytest.mark.parametrize(
    "relative",
    [
        ".env.example",
        "agent_host/config.py",
        "agent_host/memory/guardrails.py",
        "agent_host/tools/executor.py",
        "agent_host/adapters/modes/direct/handler.py",
        "agent_host/adapters/tools/files/operation_engine.py",
        "agent_host/response_formatter.py",
    ],
)
def test_runtime_config_and_model_facing_sources_name_no_retired_tool(relative: str) -> None:
    assert _retired_names((REPO / relative).read_text()) == []
