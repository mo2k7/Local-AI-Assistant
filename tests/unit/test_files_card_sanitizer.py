"""Ruling 81b (fifth addendum): one sanitizer for every piece of untrusted text on a
`files` card. Controls, format (bidi) and separator characters are shown escaped, never
hidden; long values are cut in the middle so the basename stays visible."""

from __future__ import annotations

import ast
from pathlib import Path

import pytest

from agent_host.adapters.tools.files.changes import CardValueTooLong, _card_value, _display

FILES_PACKAGE = Path(__file__).parents[2] / "agent_host" / "adapters" / "tools" / "files"


@pytest.mark.parametrize("raw,expected", [
    ("invoice‮fdp.exe", '"invoice\\u202efdp.exe"'),        # RLO
    ("a b", '"a\\u2028b"'),                                  # line separator
    ("a b", '"a\\u2029b"'),
    ("nul\x00here", '"nul\\u0000here"'),                         # NUL
    ("line\nbreak", '"line\\u000abreak"'),
    ('quote" and \\', '"quote\\" and \\\\"'),
    ("Résumé 日本 ✅", '"Résumé 日本 ✅"'),                        # ordinary text stays
])
def test_untrusted_text_is_escaped_not_hidden(raw: str, expected: str) -> None:
    assert _display(raw) == expected


def test_a_500_character_name_ending_in_id_rsa_is_shown_in_full() -> None:
    name = "/Users/me/" + "a" * 483 + "/id_rsa"
    assert len(name) == 500
    shown = _card_value(name)
    assert shown == f'"{name}"' and "…" not in shown


def test_a_1100_character_name_is_refused_before_the_card() -> None:
    with pytest.raises(CardValueTooLong, match="too long to show for approval"):
        _card_value("x" * 1094 + "id_rsa")
    # Escaping counts: 200 controls become 1,200 characters.
    with pytest.raises(CardValueTooLong):
        _card_value("\u202e" * 200)


def _card_functions() -> list[tuple[str, ast.FunctionDef | ast.AsyncFunctionDef]]:
    found = []
    for source in sorted(FILES_PACKAGE.glob("*.py")):
        tree = ast.parse(source.read_text())
        for node in ast.walk(tree):
            if isinstance(node, (ast.FunctionDef, ast.AsyncFunctionDef)) and any(
                isinstance(call, ast.Call) and getattr(call.func, "id", "") == "ApprovalRequest"
                for call in ast.walk(node)
            ):
                found.append((f"{source.name}:{node.name}", node))
    return found


def _is_display_call(node: ast.AST) -> bool:
    return isinstance(node, ast.Call) and getattr(node.func, "id", "") == "_card_value"


def test_every_card_string_goes_through_the_sanitizer() -> None:
    """A grep over the files package: in every function that builds an ApprovalRequest,
    each value interpolated into an f-string is either `_card_value(...)` (the one
    sanitizer, with the card length limit) or a count (`len(...)` arithmetic), and
    `detail` is `_card_value(...)` or the plan's diff lines (built with `_card_value`)."""
    functions = _card_functions()
    assert len(functions) >= 3
    for where, function in functions:
        for node in ast.walk(function):
            if isinstance(node, ast.FormattedValue):
                value = node.value
                counts = any(isinstance(n, ast.Call) and getattr(n.func, "id", "") == "len"
                             for n in ast.walk(value))
                assert _is_display_call(value) or counts, (where, ast.unparse(value))
            if isinstance(node, ast.Call) and getattr(node.func, "id", "") == "ApprovalRequest":
                for keyword in node.keywords:
                    if keyword.arg == "detail":
                        text = ast.unparse(keyword.value)
                        assert _is_display_call(keyword.value) or "self.diff_lines(" in text, (
                            where, text)
