"""Tests for the live computer-use action vocabulary (Task 2).

``agent_host/computer_use/actions.py`` is where the model's function calls stop being
untrusted text: every call is validated against the most recent ``ScreenState`` before
anything is sent to the app, and ``to_payload`` builds the ``act`` ActionPayload from the
validated fields only.
"""

from __future__ import annotations

import ast
import json
import math
import re
import sys
from pathlib import Path
from typing import Any

import pytest

from agent_host.computer_use import actions
from agent_host.computer_use.actions import (
    ACTION_NAMES,
    InvalidAction,
    PlannedAction,
    function_declarations,
    normalize_navigate_url,
    to_payload,
    validate_action,
)
from agent_host.computer_use.screen_state import ScreenState, parse_screen_state

REPO_ROOT = Path(__file__).resolve().parents[2]
FIXTURES = REPO_ROOT / "tests" / "fixtures" / "computer_use"
PROTOCOL_DOC = REPO_ROOT / "docs" / "computer-use-live-protocol.md"
_EXAMPLE_RE = re.compile(r"<!-- example: ([\w.]+) -->\n```json\n(.*?)\n```", re.DOTALL)

ELEMENT_TARGETING = ("click", "double_click", "right_click", "type_text", "scroll", "drag")
#: ActionPayload fields from the protocol table, plus the pre-check fields (Rulings 6, 10).
PAYLOAD_FIELDS = {
    "type",
    "element_id",
    "x",
    "y",
    "text",
    "mode",
    "match",
    "range",
    "combo",
    "direction",
    "amount",
    "to_element_id",
    "to_x",
    "to_y",
    "name",
    "title",
    "url",
    "command",
    "ms",
    "expect_role",
    "expect_label",
    "expect_to_role",
    "expect_to_label",
}


@pytest.fixture(scope="module")
def state() -> ScreenState:
    payload = json.loads((FIXTURES / "screen_state_textedit.json").read_text(encoding="utf-8"))
    return parse_screen_state(payload)


def doc_examples() -> dict[str, Any]:
    found = _EXAMPLE_RE.findall(PROTOCOL_DOC.read_text(encoding="utf-8"))
    return {name: json.loads(body) for name, body in found}


def declarations_by_name() -> dict[str, dict[str, Any]]:
    return {decl["name"]: decl for decl in function_declarations()}


def without_expect(payload: dict[str, Any]) -> dict[str, Any]:
    return {k: v for k, v in payload.items() if not k.startswith("expect_")}


def assert_doc_expect_fields_match(payload: dict[str, Any], doc_entry: dict[str, Any]) -> None:
    """Pre-check fields shown in a doc example must equal what ``to_payload`` sends."""
    for key, value in doc_entry.items():
        if key.startswith("expect_"):
            assert payload.get(key) == value, (key, doc_entry)


def rejected(name: str, args: dict[str, Any], state: ScreenState) -> str:
    with pytest.raises(InvalidAction) as info:
        validate_action(name, args, state)
    assert info.value.reason
    assert str(info.value) == info.value.reason
    return info.value.reason


# --- declarations ---------------------------------------------------------------------


def test_every_declaration_requires_intent() -> None:
    decls = function_declarations()
    assert [d["name"] for d in decls] == list(ACTION_NAMES)
    assert ACTION_NAMES == (
        "click",
        "double_click",
        "right_click",
        "type_text",
        "select_text",
        "key",
        "scroll",
        "drag",
        "open_app",
        "focus_window",
        "navigate",
        "run_shell",
        "wait",
        "ask_user",
        "done",
        "set_plan",
        "remember",
        "recall",
        "complete_step",
        "read_text",
        "edit_text",
        "observe",
        "sequence",
    )
    for decl in decls:
        assert isinstance(decl["description"], str) and decl["description"], decl["name"]
        params = decl["parameters"]
        assert params["type"] == "object"
        assert "intent" in params["required"], decl["name"]
        assert params["properties"]["intent"]["type"] == "string"
        assert set(params["required"]) <= set(params["properties"]), decl["name"]
        # Flat JSON Schema only: gemini_client passes it through as parameters_json_schema.
        flat = json.dumps(params)
        assert "oneOf" not in flat and "anyOf" not in flat and "allOf" not in flat


def test_declarations_describe_targets_modes_and_limits() -> None:
    decls = declarations_by_name()
    for name in ELEMENT_TARGETING:
        props = decls[name]["parameters"]["properties"]
        assert props["element_id"]["type"] == "integer", name
        assert props["x"]["type"] == "number", name
        assert props["y"]["type"] == "number", name
        assert props["why_coordinates"]["type"] == "string", name
        assert "why_coordinates" in props["x"]["description"], name

    type_text = decls["type_text"]["parameters"]
    assert type_text["properties"]["mode"]["enum"] == ["insert", "replace_selection", "replace_all"]
    assert "text" in type_text["required"]

    assert set(decls["done"]["parameters"]["required"]) == {"intent", "summary", "evidence"}
    assert decls["wait"]["parameters"]["properties"]["ms"]["maximum"] == 10000
    assert decls["scroll"]["parameters"]["properties"]["direction"]["enum"] == [
        "up",
        "down",
        "left",
        "right",
    ]
    assert decls["navigate"]["parameters"]["required"] == ["intent", "url"]
    assert decls["run_shell"]["parameters"]["required"] == ["intent", "command"]


def test_declarations_are_fresh_copies() -> None:
    first = function_declarations()
    first[0]["parameters"]["required"].clear()
    assert "intent" in function_declarations()[0]["parameters"]["required"]


# --- validation -----------------------------------------------------------------------


def test_element_target_must_exist(state: ScreenState) -> None:
    ok = validate_action("click", {"intent": "Open the Font menu", "element_id": 5}, state)
    assert ok == PlannedAction(
        name="click",
        args={"element_id": 5},
        intent="Open the Font menu",
        expect_role="AXPopUpButton",
        expect_label="Font",
    )

    reason = rejected("click", {"intent": "x", "element_id": 999}, state)
    assert "999" in reason
    rejected("double_click", {"intent": "x", "element_id": 0}, state)
    rejected("select_text", {"intent": "x", "element_id": 42, "match": "milk"}, state)
    rejected("drag", {"intent": "x", "element_id": 6, "to_element_id": 404}, state)
    rejected("type_text", {"intent": "x", "element_id": 999, "text": "hi"}, state)

    # A click needs a target; element and point together are ambiguous.
    rejected("click", {"intent": "x"}, state)
    rejected(
        "click",
        {"intent": "x", "element_id": 5, "x": 10, "y": 10, "why_coordinates": "w"},
        state,
    )
    # Gemini sends integers as JSON floats: integral floats are ids, others are not.
    assert validate_action("click", {"intent": "x", "element_id": 5.0}, state).args == {
        "element_id": 5
    }
    rejected("click", {"intent": "x", "element_id": 5.5}, state)
    rejected("click", {"intent": "x", "element_id": True}, state)
    rejected("click", {"intent": "x", "element_id": "5"}, state)


def test_coordinates_need_justification_and_bounds(state: ScreenState) -> None:
    reason = rejected("click", {"intent": "x", "x": 640, "y": 380}, state)
    assert "why_coordinates" in reason
    rejected("click", {"intent": "x", "x": 640, "y": 380, "why_coordinates": "  "}, state)

    ok = validate_action(
        "click",
        {"intent": "x", "x": 640, "y": 380, "why_coordinates": "canvas has no elements"},
        state,
    )
    assert ok.args == {"x": 640.0, "y": 380.0, "why_coordinates": "canvas has no elements"}
    assert (ok.expect_role, ok.expect_label) == ("", "")

    why = {"intent": "x", "why_coordinates": "no element there"}
    for x, y in ((-1, 10), (10, -0.5), (1440, 10), (10, 900), (5000, 5000)):
        assert "screen" in rejected("click", {**why, "x": x, "y": y}, state)
    validate_action("click", {**why, "x": 0, "y": 0}, state)
    validate_action("click", {**why, "x": 1439.5, "y": 899.5}, state)
    rejected("click", {**why, "x": math.nan, "y": 10}, state)
    rejected("click", {**why, "x": math.inf, "y": 10}, state)
    rejected("click", {**why, "x": True, "y": 10}, state)
    rejected("click", {**why, "x": 10}, state)  # x without y
    rejected("click", {**why, "y": 10}, state)

    # drag destinations obey the same rules.
    rejected("drag", {"intent": "x", "element_id": 6, "to_x": 10, "to_y": 10}, state)
    rejected("drag", {**why, "element_id": 6, "to_x": 2000, "to_y": 10}, state)
    rejected("drag", {**why, "element_id": 6}, state)  # no destination
    rejected("drag", {**why, "element_id": 6, "to_element_id": 9, "to_x": 1, "to_y": 1}, state)
    ok_drag = validate_action("drag", {**why, "element_id": 6, "to_x": 10, "to_y": 20}, state)
    assert to_payload(ok_drag) == {
        "type": "drag",
        "element_id": 6,
        "to_x": 10.0,
        "to_y": 20.0,
        "expect_role": "AXRadioButton",
        "expect_label": "Align Left",
    }


def test_navigate_rejects_non_http(state: ScreenState) -> None:
    for url in (
        "file:///etc/passwd",
        "javascript:alert(1)",
        "x-apple.systempreferences:com.apple.preference.security",
        "smb://server/share",
        "localhost:8080",
        "https://",
        "",
        "   ",
        "http://exa mple.com",
        "https://example.com/\nfile:///x",
        42,
    ):
        rejected("navigate", {"intent": "x", "url": url}, state)
    rejected("navigate", {"intent": "x"}, state)

    planned = validate_action("navigate", {"intent": "x", "url": "example.com/path"}, state)
    assert to_payload(planned) == {"type": "navigate", "url": "https://example.com/path"}
    assert normalize_navigate_url("HTTP://Example.com") == "HTTP://Example.com"


def test_done_requires_evidence(state: ScreenState) -> None:
    rejected("done", {"intent": "Finish", "summary": "Added the reminder"}, state)
    rejected("done", {"intent": "Finish", "summary": "Added", "evidence": "   "}, state)
    rejected("done", {"intent": "Finish", "summary": "", "evidence": "Text shows it"}, state)
    rejected("done", {"intent": "Finish", "evidence": "Text shows it"}, state)

    planned = validate_action(
        "done",
        {
            "intent": "Finish",
            "summary": "Added the reminder",
            "evidence": "Element #7 now ends with 'Dentist 3pm'",
        },
        state,
    )
    assert planned.args == {
        "summary": "Added the reminder",
        "evidence": "Element #7 now ends with 'Dentist 3pm'",
    }
    # done and ask_user are handled by the backend and never sent to the app (C3).
    with pytest.raises(ValueError):
        to_payload(planned)
    asked = validate_action("ask_user", {"intent": "Check", "question": "Which file?"}, state)
    with pytest.raises(ValueError):
        to_payload(asked)
    rejected("ask_user", {"intent": "Check", "question": ""}, state)


def test_intent_is_required_everywhere(state: ScreenState) -> None:
    for name in ACTION_NAMES:
        rejected(name, {}, state)
    rejected("key", {"combo": "cmd+s"}, state)
    rejected("key", {"intent": "", "combo": "cmd+s"}, state)
    rejected("key", {"intent": 7, "combo": "cmd+s"}, state)
    planned = validate_action("key", {"intent": "  Save the file ", "combo": "cmd+s"}, state)
    assert planned.intent == "Save the file"


def test_unknown_names_and_arguments_are_rejected(state: ScreenState) -> None:
    assert "unknown action" in rejected("click_at", {"intent": "x"}, state)
    rejected("", {"intent": "x"}, state)
    rejected("key", {"intent": "x", "combo": "cmd+s", "keys": ["cmd", "s"]}, state)
    rejected("select_text", {"intent": "x", "element_id": 7, "match": "a", "x": 1, "y": 1}, state)
    with pytest.raises(InvalidAction):
        validate_action("key", "cmd+s", state)  # type: ignore[arg-type]
    # A None value means "not given" (Gemini sometimes sends nulls for optional fields).
    planned = validate_action(
        "focus_window", {"intent": "x", "name": "Notes", "title": None}, state
    )
    assert to_payload(planned) == {"type": "focus_window", "name": "Notes"}


def test_argument_rules_per_action(state: ScreenState) -> None:
    # type_text: mode enum, defaults to insert; insert needs text.
    planned = validate_action("type_text", {"intent": "x", "element_id": 7, "text": "hi"}, state)
    assert planned.args["mode"] == "insert"
    rejected("type_text", {"intent": "x", "element_id": 7, "text": "hi", "mode": "append"}, state)
    rejected("type_text", {"intent": "x", "element_id": 7, "text": ""}, state)
    rejected("type_text", {"intent": "x", "element_id": 7}, state)
    cleared = validate_action(
        "type_text", {"intent": "x", "element_id": 7, "text": "", "mode": "replace_all"}, state
    )
    assert cleared.args["text"] == ""
    # type_text without a target types into the focused element.
    assert to_payload(validate_action("type_text", {"intent": "x", "text": "hi"}, state)) == {
        "type": "type_text",
        "text": "hi",
        "mode": "insert",
    }

    # select_text: element only, exactly one of match / range.
    rejected("select_text", {"intent": "x", "element_id": 7}, state)
    rejected("select_text", {"intent": "x", "element_id": 7, "match": "a", "range": [0, 1]}, state)
    rejected("select_text", {"intent": "x", "element_id": 7, "match": ""}, state)
    rejected("select_text", {"intent": "x", "element_id": 7, "range": [0]}, state)
    rejected("select_text", {"intent": "x", "element_id": 7, "range": [-1, 2]}, state)
    rejected("select_text", {"intent": "x", "element_id": 7, "range": [0.5, 2]}, state)
    rejected("select_text", {"intent": "x", "match": "a"}, state)
    picked = validate_action("select_text", {"intent": "x", "element_id": 7, "range": [14.0, 8]}, state)
    assert picked.args["range"] == [14, 8]

    # key: lowercase, '+'-joined, no empty parts.
    assert validate_action("key", {"intent": "x", "combo": "Cmd + Shift+4"}, state).args == {
        "combo": "cmd+shift+4"
    }
    for combo in ("", "cmd+", "+s", "cmd++", "cmd+sh ift", ["cmd", "s"]):
        rejected("key", {"intent": "x", "combo": combo}, state)

    # scroll: direction enum, amount a positive integer (default 3), target required.
    scrolled = validate_action("scroll", {"intent": "x", "element_id": 7, "direction": "down"}, state)
    assert scrolled.args["amount"] == 3
    rejected("scroll", {"intent": "x", "element_id": 7, "direction": "sideways"}, state)
    rejected("scroll", {"intent": "x", "element_id": 7, "direction": "up", "amount": 0}, state)
    rejected("scroll", {"intent": "x", "element_id": 7, "direction": "up", "amount": 2.5}, state)
    rejected("scroll", {"intent": "x", "element_id": 7, "direction": "up", "amount": 500}, state)
    rejected("scroll", {"intent": "x", "direction": "up"}, state)

    # wait: 0..10000 ms.
    assert validate_action("wait", {"intent": "x", "ms": 10000}, state).args == {"ms": 10000}
    assert validate_action("wait", {"intent": "x", "ms": 1500.0}, state).args == {"ms": 1500}
    rejected("wait", {"intent": "x", "ms": 10001}, state)
    rejected("wait", {"intent": "x", "ms": -1}, state)
    rejected("wait", {"intent": "x"}, state)

    # Strings that must not be blank.
    rejected("open_app", {"intent": "x", "name": " "}, state)
    rejected("focus_window", {"intent": "x", "title": "Inbox"}, state)
    rejected("run_shell", {"intent": "x", "command": "   "}, state)
    rejected("run_shell", {"intent": "x", "command": ["ls"]}, state)


# --- payload --------------------------------------------------------------------------


def test_payload_shape_matches_protocol(state: ScreenState) -> None:
    examples = doc_examples()
    act = examples["act"]
    wire = act["action"]

    # The doc's examples may show the pre-check fields; the model never sends them.
    args = {k: v for k, v in without_expect(wire).items() if k != "type"}
    planned = validate_action(wire["type"], {"intent": "Add the reminder", **args}, state)
    payload = to_payload(planned)
    assert without_expect(payload) == without_expect(wire)
    assert_doc_expect_fields_match(payload, wire)
    # Ruling 6: element-targeted actions carry the element's role and label for the
    # app's pre-check (ids are only meaningful within one perceive).
    assert payload["expect_role"] == "AXTextArea"
    assert payload["expect_label"] == "Text"
    json.dumps(payload)  # wire-serialisable

    for entry in examples["act.actions"]:
        args = {k: v for k, v in without_expect(entry).items() if k != "type"}
        args["intent"] = f"do {entry['type']}"
        if "x" in args or "to_x" in args:
            args["why_coordinates"] = "no element covers that spot"
        payload = to_payload(validate_action(entry["type"], args, state))
        assert set(payload) <= PAYLOAD_FIELDS, entry
        assert "intent" not in payload and "why_coordinates" not in payload
        assert without_expect(payload) == without_expect(entry), entry
        assert_doc_expect_fields_match(payload, entry)
        if "element_id" in entry:
            target = state.element(entry["element_id"])
            assert target is not None
            assert (payload["expect_role"], payload["expect_label"]) == (
                target.role,
                target.label,
            )
        else:
            assert "expect_role" not in payload and "expect_label" not in payload
        if "to_element_id" in entry:
            destination = state.element(entry["to_element_id"])
            assert destination is not None
            assert (payload["expect_to_role"], payload["expect_to_label"]) == (
                destination.role,
                destination.label,
            )
        else:
            assert "expect_to_role" not in payload and "expect_to_label" not in payload


def test_drag_to_element_carries_destination_precheck(state: ScreenState) -> None:
    # Ruling 10: the destination is verified by the app's pre-check like the source.
    planned = validate_action(
        "drag", {"intent": "Move it to File", "element_id": 6, "to_element_id": 9.0}, state
    )
    assert (planned.expect_to_role, planned.expect_to_label) == ("AXMenuBarItem", "File")
    assert to_payload(planned) == {
        "type": "drag",
        "element_id": 6,
        "to_element_id": 9,
        "expect_role": "AXRadioButton",
        "expect_label": "Align Left",
        "expect_to_role": "AXMenuBarItem",
        "expect_to_label": "File",
    }


def test_payload_never_carries_unvalidated_fields(state: ScreenState) -> None:
    # Even a hand-built PlannedAction cannot smuggle extra keys onto the wire.
    planned = PlannedAction(
        name="run_shell",
        args={"command": "ls", "intent": "x", "sudo": True, "why_coordinates": "w"},
        intent="x",
    )
    assert to_payload(planned) == {"type": "run_shell", "command": "ls"}
    with pytest.raises(ValueError):
        to_payload(PlannedAction(name="click_at", args={}, intent="x"))


# --- ring rule ------------------------------------------------------------------------


def test_actions_module_imports_only_stdlib_and_screen_state() -> None:
    tree = ast.parse(Path(actions.__file__).read_text(encoding="utf-8"))
    imported: set[str] = set()
    for node in ast.walk(tree):
        if isinstance(node, ast.Import):
            imported.update(alias.name for alias in node.names)
        elif isinstance(node, ast.ImportFrom) and node.module:
            imported.add(node.module)
    local = {name for name in imported if name.startswith("agent_host")}
    assert local == {"agent_host.computer_use.screen_state", "agent_host.computer_use.targets",
                     "agent_host.computer_use.action_plan", "agent_host.computer_use.privacy"}
    roots = {name.split(".")[0] for name in imported - local}
    assert roots <= set(sys.stdlib_module_names), roots - set(sys.stdlib_module_names)


# --- Rulings 66 and 68 ------------------------------------------------------------------


def test_type_text_over_cap_rejected(state: ScreenState) -> None:
    # 10_000 UTF-16 code units: an emoji outside the BMP counts as two.
    validate_action("type_text", {"intent": "x", "element_id": 7, "text": "a" * 10_000}, state)
    validate_action("type_text", {"intent": "x", "element_id": 7, "text": "😀" * 5_000}, state)
    for text in ("a" * 10_001, "😀" * 5_001, "a" + "😀" * 5_000):
        reason = rejected("type_text", {"intent": "x", "element_id": 7, "text": text}, state)
        assert "10000" in reason.replace("_", "").replace(",", "")


@pytest.mark.parametrize(
    "combo, canonical",
    [
        ("Command+Shift+Enter", "cmd+shift+return"),
        ("shift+cmd+4", "cmd+shift+4"),
        ("kp_enter", "keypad_enter"),
        ("control+option+backspace", "ctrl+option+delete"),
        ("alt+esc", "option+escape"),
        ("page_down", "pagedown"),
    ],
)
def test_act_payload_key_is_canonical(state: ScreenState, combo: str, canonical: str) -> None:
    planned = validate_action("key", {"intent": "x", "combo": combo}, state)
    assert to_payload(planned) == {"type": "key", "combo": canonical}


@pytest.mark.parametrize("control", ["\x00", "\r", "\x1b", "\x7f", "\x08", "\x0b", "\x1f"])
def test_run_shell_rejects_nul_and_controls(state: ScreenState, control: str) -> None:
    reason = rejected("run_shell", {"intent": "x", "command": f"ls{control} -la"}, state)
    assert "control" in reason


def test_run_shell_allows_tab_and_newline(state: ScreenState) -> None:
    for command in ("printf 'a\tb'", "echo one\necho two"):
        planned = validate_action("run_shell", {"intent": "x", "command": command}, state)
        assert to_payload(planned) == {"type": "run_shell", "command": command}


@pytest.mark.parametrize(
    "char",
    [
        "\x80", "\x85", "\x9f",            # C1 controls
        " ", " ",                # line / paragraph separators
        "‮", "⁦", "​", "‍", "﻿", "­",  # Cf: bidi, zero-width
        "\U000e0041",                      # Cf: tag character
        "͏",                          # combining grapheme joiner
        "️", "\U000e0100",            # variation selectors
    ],
)
def test_run_shell_rejects_format_and_bidi_characters(state: ScreenState, char: str) -> None:
    reason = rejected("run_shell", {"intent": "x", "command": f"ls{char} -la"}, state)
    assert "character" in reason


@pytest.mark.parametrize(
    "char",
    [
        "؜", "ᅟ", "឴", "᠋", "᠎", "᠏", "⁠", "⁥",
        "ㅤ", "ﾠ", "￰", "\U0001bca0", "\U0001d173", "\U000e0001",
        "\U000e01f0",                      # Default_Ignorable_Code_Point
        "͸", "\U000f0000", "", "\ud800",  # unassigned, private use, surrogate
    ],
)
def test_run_shell_rejects_default_ignorable_unassigned_private_use(
    state: ScreenState, char: str
) -> None:
    reason = rejected("run_shell", {"intent": "x", "command": f"ls{char} -la"}, state)
    assert "character" in reason


@pytest.mark.parametrize(
    "command",
    [
        "ls ~/Documents/تقرير.pdf",
        "open ~/Desktop/café_résumé.txt",
        "cat ~/Notes/東京メモ.txt",
        "ls 'naïve façade'",          # a combining cedilla in a normal name
        "mkdir ~/Документы/отчёт",
        "touch ~/נתונים.csv",
        "ls ~/फ़ाइल",
    ],
)
def test_run_shell_allows_arabic_and_accented_filenames(state: ScreenState, command: str) -> None:
    planned = validate_action("run_shell", {"intent": "x", "command": command}, state)
    assert to_payload(planned) == {"type": "run_shell", "command": command}


# --- R39: the key-name vocabulary (shared with the Swift executor) ------------------------


@pytest.mark.parametrize(
    "combo, canonical",
    [
        ("return", "return"),
        ("Enter", "return"),
        ("kp_enter", "keypad_enter"),
        ("keypad_enter", "keypad_enter"),
        ("esc", "escape"),
        ("backspace", "delete"),
        ("cmd+backspace", "cmd+delete"),
        ("forwarddelete", "forward_delete"),
        ("page_up", "pageup"),
        ("pgdn", "pagedown"),
        # Ruling 66: modifiers sorted (overrides R39's "order given").
        ("command+control+option+shift+fn+a", "cmd+ctrl+fn+option+shift+a"),
        ("alt+opt", None),  # duplicate modifier once aliases are folded
        ("Cmd + Shift+4", "cmd+shift+4"),
        ("#", "#"),
        ("shift+3", "shift+3"),
        ("cmd+plus", "cmd+plus"),
        ("f12", "f12"),
        ("ctrl+m", "ctrl+m"),
        ("cmd+[", "cmd+["),
        ("space", "space"),
    ],
)
def test_key_names_are_canonicalised(combo: str, canonical: str | None, state: ScreenState) -> None:
    if canonical is None:
        rejected("key", {"intent": "x", "combo": combo}, state)
        return
    planned = validate_action("key", {"intent": "x", "combo": combo}, state)
    assert planned.args == {"combo": canonical}
    assert to_payload(planned)["combo"] == canonical


@pytest.mark.parametrize(
    "combo",
    [
        "numpad_enter", "keypadenter", "ret", "linefeed", "cmd+ret", "enterr", "f21",
        "shift", "cmd+shift", "cmd+cmd+s", "a+b", "cmd+s+shift", "ctrl+é", "cmd+ß",
    ],
)
def test_unknown_key_names_are_rejected(combo: str, state: ScreenState) -> None:
    reason = rejected("key", {"intent": "x", "combo": combo}, state)
    assert "key" in reason


def test_key_vocabulary_is_published_for_the_executor() -> None:
    from agent_host.computer_use import actions

    assert set(actions.KEY_MODIFIERS) == {"cmd", "ctrl", "option", "shift", "fn"}
    assert {"return", "keypad_enter", "tab", "space", "delete", "forward_delete", "escape",
            "plus", "f1", "f20", "a", "z", "0", "9", "#"} <= set(actions.KEY_NAMES)
    assert actions.KEY_ALIASES["enter"] == "return"
    # Every alias points into the vocabulary; no alias is itself a canonical name.
    assert set(actions.KEY_ALIASES.values()) <= set(actions.KEY_NAMES) | set(actions.KEY_MODIFIERS)
    assert not set(actions.KEY_ALIASES) & (set(actions.KEY_NAMES) | set(actions.KEY_MODIFIERS))
    decl = next(d for d in actions.function_declarations() if d["name"] == "key")
    assert "keypad_enter" in decl["parameters"]["properties"]["combo"]["description"]


# --- Ruling 48: app names are names, not paths ---------------------------------------------


@pytest.mark.parametrize(
    "app",
    [
        "/Applications/Terminal.app", "../Terminal", "Ter..minal", "Foo/Bar", "Foo\\Bar",
        ".hidden", "Safari\x00", "Safari\nTerminal", "Tab\there", "Esc\x1bape", "x" * 101,
        "Mail\x85", "Mail\u2028",
    ],
)
@pytest.mark.parametrize("action", ["open_app", "focus_window"])
def test_open_app_rejects_path_like_names(app: str, action: str, state: ScreenState) -> None:
    reason = rejected(action, {"intent": "x", "name": app}, state)
    assert len(reason.splitlines()) == 1  # escaped: control characters can't break lines
    assert "\x00" not in reason and "\x1b" not in reason


@pytest.mark.parametrize("app", ["Safari", "System Settings", "System Settings.app",
                                 "com.apple.Safari", "Microsoft Word", "x" * 100])
def test_open_app_accepts_plain_names(app: str, state: ScreenState) -> None:
    assert validate_action("open_app", {"intent": "x", "name": app}, state).args == {"name": app}
    focused = validate_action("focus_window", {"intent": "x", "name": app}, state)
    assert focused.args == {"name": app}


@pytest.mark.parametrize(
    "app",
    ["setup.command", "run.sh", "x.tool", "Install.pkg", "Install.mpkg", "a.terminal",
     "Flow.workflow", "s.scpt", "s.applescript", "Setup.COMMAND", "rm -rf ~.app", "$(id).app"],
)
def test_open_app_rejects_executable_names(app: str, state: ScreenState) -> None:
    rejected("open_app", {"intent": "x", "name": app}, state)


@pytest.mark.parametrize("app", ["Safari.app", "System Settings.app", "Microsoft Word.app"])
def test_open_app_allows_plain_dot_app_names(app: str, state: ScreenState) -> None:
    assert validate_action("open_app", {"intent": "x", "name": app}, state).args == {"name": app}


@pytest.mark.parametrize(
    "url",
    ["https://example.com:99999/", "https://example.com:0/", "https://example.com:abc/",
     "https://example.com:-1/", "https://example.com:65536/x"],
)
def test_navigate_rejects_invalid_port(url: str, state: ScreenState) -> None:
    reason = rejected("navigate", {"intent": "x", "url": url}, state)
    assert "port" in reason


@pytest.mark.parametrize("url", ["https://example.com:1/", "https://example.com:65535/x",
                                 "https://example.com:8443/"])
def test_navigate_accepts_valid_ports(url: str, state: ScreenState) -> None:
    assert validate_action("navigate", {"intent": "x", "url": url}, state).args["url"] == url


@pytest.mark.parametrize(
    "combo, canonical",
    [
        ("Command + Shift + Enter", "cmd+shift+return"),
        ("shift+cmd+return", "cmd+shift+return"),
        ("alt+ctrl+backspace", "ctrl+option+delete"),
        ("esc", "escape"),
        ("", ""),
    ],
)
def test_canonical_combo_matches_the_r39_table(combo: str, canonical: str) -> None:
    from agent_host.computer_use.actions import canonical_combo

    assert canonical_combo(combo) == canonical


# --- Ruling 92 --------------------------------------------------------------------------


def test_type_text_rejects_control_and_separator_characters(state: ScreenState) -> None:
    # Tab, newline and carriage return are typed (Swift stops at Return/Tab and reports).
    for text in ("a\tb", "line one\nline two", "a\r\nb", "café ☕"):
        validate_action("type_text", {"intent": "x", "element_id": 7, "text": text}, state)
    banned = [cp for cp in range(0x20) if cp not in (0x09, 0x0A, 0x0D)]
    banned += list(range(0x7F, 0xA0))  # DEL and C1, including U+0085 (NEL)
    banned += [0x0B, 0x0C, 0x85, 0x2028, 0x2029]
    for cp in banned:
        text = "ok" + chr(cp) + "ok"
        reason = rejected("type_text", {"intent": "x", "element_id": 7, "text": text}, state)
        assert f"U+{cp:04X}" in reason, (hex(cp), reason)
        assert "ok" + chr(cp) not in reason  # the text itself is never echoed
