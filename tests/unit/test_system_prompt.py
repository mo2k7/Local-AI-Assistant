"""Tests for system prompt loading and runtime tool-belt injection."""

from pathlib import Path

import pytest

from agent_host.system_prompt import (
    PERMISSION_ATTESTATION_PROTOCOL,
    SystemPromptLoadError,
    build_system_prompt,
    format_tool_belt,
    inject_model_identity,
    load_system_prompt,
)


def test_the_tool_belt_names_tools_without_restating_their_declarations() -> None:
    """Session 7 (owner: tool calls take ages; every call carried ~19K fixed tokens): each tool's
    description and arguments already reach the model in its function declaration, so the
    system prompt names the tools and keeps only the routing guidance (about 5K tokens fewer
    on every model call)."""
    tools = [
        {
            "name": "files",
            "description": "Find files based on metadata or content",
            "parameters": {
                "type": "object",
                "properties": {
                    "query": {"type": "string"},
                    "path": {"type": "string"},
                },
                "required": ["query"],
            },
        }
    ]

    text = format_tool_belt(tools)

    assert "ACTIVE TOOL BELT" in text
    assert "`files`" in text
    assert "Find files based on metadata or content" not in text      # in the declaration
    assert "Required args" not in text and "Optional args" not in text


def test_format_tool_belt_includes_tool_routing_playbook_for_loaded_tools() -> None:
    tools = [
        {
            "name": "files",
            "description": "Find files based on metadata or content",
            "parameters": {
                "type": "object",
                "properties": {"query": {"type": "string"}},
                "required": ["query"],
            },
        },
        {
            "name": "files",
            "description": "Extract text from documents",
            "parameters": {
                "type": "object",
                "properties": {"path": {"type": "string"}, "mode": {"type": "string"}},
            },
        },
        {
            "name": "browse_web",
            "description": "Browse and extract content from web pages",
            "parameters": {"type": "object", "properties": {"url": {"type": "string"}}},
        },
        {
            "name": "files",
            "description": "Execute a previously planned operation",
            "parameters": {
                "type": "object",
                "properties": {"plan_id": {"type": "string"}},
                "required": ["plan_id"],
            },
        },
    ]

    text = format_tool_belt(tools)

    assert "TOOL ROUTING PLAYBOOK" in text
    assert "CONVERSATION-FIRST RULES" in text
    assert "If the conversation context already answers the request, do not call a tool." in text
    assert "Use `files` action=find" in text
    assert "Use action=read" in text
    assert "Use `browse_web` only for web content" in text
    assert (
        "If the user explicitly asks you to look up, verify, browse, search online, or get the latest/current web information"
        in text
    )
    assert (
        "Do not use `browse_web` just to restate, reformat, or continue an existing conversation."
        in text
    )
    assert "Do not answer time-sensitive web questions from memory first" in text
    assert "apply asks the owner to approve the exact plan" in text
    assert "TOOL CHOICE ANTI-PATTERNS" in text
    assert "Do not treat every follow-up as a new research task." in text
    assert "Do not answer latest/current web questions from stale memory" in text


def test_format_tool_belt_routes_computer_control_to_computer_use() -> None:
    """When computer_use is available, the playbook must steer GUI/app-control
    requests to it instead of open_item (regression: model picked the disabled
    open_item tool for 'open Safari')."""
    tools = [
        {
            "name": "files",
            "description": "Open an item (file or app) by path",
            "parameters": {"type": "object", "properties": {"path": {"type": "string"}}},
        },
        {
            "name": "computer_use",
            "description": "Drive the Mac (mouse, keyboard, apps) to accomplish a task",
            "parameters": {
                "type": "object",
                "properties": {"task": {"type": "string"}},
                "required": ["task"],
            },
        },
    ]

    text = format_tool_belt(tools)

    # Positive routing: interactive control must name computer_use.
    assert "`computer_use`" in text
    assert "open" in text.lower() and "app" in text.lower()
    # Anti-pattern: open_item must be explicitly disclaimed for interactive control.
    assert "`open_item`" not in text


def test_format_tool_belt_omits_computer_use_routing_when_unavailable() -> None:
    """No computer_use guidance leaks in when the tool is not loaded."""
    tools = [
        {
            "name": "files",
            "description": "Find files",
            "parameters": {"type": "object", "properties": {"query": {"type": "string"}}},
        },
    ]

    text = format_tool_belt(tools)

    assert "`computer_use`" not in text


def test_live_schema_catalog_exposes_computer_use_to_the_model() -> None:
    """Regression: the live prompt is built from schemas/*.json. If computer_use
    has no schema it never reaches the model's catalog/routing, so the model
    falls back to open_item. Guards that schemas/computer_use.json exists and
    is surfaced through the real build_system_prompt path."""
    from agent_host.schema_validator import SchemaValidator

    schemas_dir = Path(__file__).resolve().parents[2] / "schemas"
    validator = SchemaValidator(schemas_dir=schemas_dir)
    tools = validator.get_all_tools_for_gemini()
    names = {t.get("name") for t in tools}

    assert "computer_use" in names, "computer_use missing from schema-derived tool catalog"

    prompt = build_system_prompt(tools)
    assert "`computer_use`" in prompt
    # The routing guidance (not just the bare catalog entry) must render.
    assert "operate the Mac like a human" in prompt


def test_build_system_prompt_preserves_base_tool_routing_contract(tmp_path: Path) -> None:
    prompt_path = tmp_path / "prompt.md"
    prompt_path.write_text(
        "## SYSTEM IDENTITY\n\nBase body\n\n## TOOL ROUTING CONTRACT\n\nUse tools by execution stage.\n",
        encoding="utf-8",
    )

    built = build_system_prompt(tools=[], prompt_path=prompt_path)

    assert "## TOOL ROUTING CONTRACT" in built
    assert "Use tools by execution stage." in built


def test_build_system_prompt_appends_runtime_tool_catalog(tmp_path: Path) -> None:
    prompt_path = tmp_path / "prompt.md"
    prompt_path.write_text("## SYSTEM IDENTITY\nBase prompt body", encoding="utf-8")

    tools = [
        {
            "name": "files",
            "description": "Read text content from a file",
            "parameters": {
                "type": "object",
                "properties": {"path": {"type": "string"}},
                "required": ["path"],
            },
        }
    ]

    built = build_system_prompt(tools=tools, prompt_path=prompt_path)

    assert "Base prompt body" in built
    assert "ACTIVE TOOL BELT" in built
    assert "`files`" in built


def test_build_system_prompt_without_tools_uses_base_prompt(tmp_path: Path) -> None:
    prompt_path = tmp_path / "prompt.md"
    prompt_path.write_text("## SYSTEM IDENTITY\nOnly base", encoding="utf-8")

    base = load_system_prompt(prompt_path=prompt_path)
    built = build_system_prompt(tools=None, prompt_path=prompt_path)

    # No tool belt without tools, but the Permission Attestation Protocol
    # (spec section 5.5) is always appended, per build_system_prompt's contract.
    assert built == base.strip() + "\n\n---\n\n" + PERMISSION_ATTESTATION_PROTOCOL
    assert "ACTIVE TOOL BELT" not in built


def test_load_system_prompt_raises_when_file_missing(tmp_path: Path) -> None:
    missing_path = tmp_path / "missing-system-prompt.md"
    with pytest.raises(SystemPromptLoadError):
        load_system_prompt(prompt_path=missing_path)


def test_load_system_prompt_raises_when_file_empty(tmp_path: Path) -> None:
    empty_prompt = tmp_path / "empty-prompt.md"
    empty_prompt.write_text("   \n\n", encoding="utf-8")
    with pytest.raises(SystemPromptLoadError):
        load_system_prompt(prompt_path=empty_prompt)


def test_default_system_prompt_routes_notes_to_session_pad() -> None:
    prompt = load_system_prompt()
    assert "`Session Notes` pad" in prompt
    assert "Do NOT create a separate tab unless the user explicitly asks for one." in prompt
    assert "Do not turn ordinary follow-up questions into fresh searches." in prompt


def test_inject_model_identity_includes_requested_verbosity_level() -> None:
    base = "## SYSTEM IDENTITY\nBase body"

    rendered = inject_model_identity(
        base,
        "gemini-3-flash-preview",
        verbosity=2,
    )

    assert "MODEL IDENTITY" in rendered
    assert "gemini-3-flash-preview" in rendered
    assert "ACTIVE VERBOSITY LEVEL" in rendered
    assert "Current verbosity: **V2**" in rendered
    assert "Runtime checklist (mandatory for V2)" in rendered
    assert (
        "Do NOT include dedicated sections titled Alternatives, Pitfalls, Verification, or Recommendation."
        in rendered
    )


def test_inject_model_identity_ignores_invalid_verbosity() -> None:
    base = "Base body"
    rendered = inject_model_identity(base, "gemini-3-flash-preview", verbosity=99)
    assert "ACTIVE VERBOSITY LEVEL" not in rendered


def test_inject_model_identity_includes_v3_runtime_checklist() -> None:
    base = "## SYSTEM IDENTITY\nBase body"
    rendered = inject_model_identity(base, "gemini-3-flash-preview", verbosity=3)

    assert "Runtime checklist (mandatory for V3)" in rendered
    assert "compare at least two viable options with tradeoffs" in rendered
    assert "explicit test/check steps" in rendered
    assert "Summary, Alternatives, Pitfalls, Verification, Recommendation" in rendered


def test_inject_model_identity_includes_active_presentation_style_guidance() -> None:
    base = "## SYSTEM IDENTITY\nBase body"
    rendered = inject_model_identity(
        base,
        "gemini-3-flash-preview",
        verbosity=1,
        presentation_style="glass_editorial",
    )

    assert "ACTIVE PRESENTATION STYLE" in rendered
    assert "Current style: **glass_editorial**" in rendered
    assert "visually distinct callouts" in rendered


def test_ios_device_block_says_files_runs_on_the_mac() -> None:
    """Final review D4: `files` has no iOS executor (the app never lists it in
    supported_tools), so it runs on the Mac backend; the block must not tell the model it
    searched the iPhone."""
    from agent_host.system_prompt import build_device_context_block

    block = build_device_context_block(
        {"platform": "iOS", "device_name": "Phone", "capabilities": []})
    assert "`files` runs on the **Mac**" in block
    assert "files` finds and reads files on the **iPhone**" not in block
    assert "never 'on your Mac'" not in block


def _tool(name: str) -> dict:
    return {"name": name, "description": name, "parameters": {"type": "object"}}


def test_sections_for_a_tool_ride_only_with_that_tool() -> None:
    """Session 7: the notes guidance (~1.8K tokens) reaches the model only when `manage_notes`
    is offered; the search practices appear once (the tool belt's), not twice."""
    with_notes = build_system_prompt([_tool("files"), _tool("manage_notes")])
    without = build_system_prompt([_tool("files"), _tool("shell")])
    assert "## NOTES TOOL USAGE" in with_notes and "## STUDY MODE" in with_notes
    assert "## NOTES TOOL USAGE" not in without and "## STUDY MODE" not in without
    assert without.count("## SEARCH TOOL BEST PRACTICES") == 1
    assert "## OUTPUT FORMAT" in without and "## TOOL ROUTING CONTRACT" in without
    legacy = build_system_prompt(None)                       # no tool list: everything, as before
    assert "## NOTES TOOL USAGE" in legacy
