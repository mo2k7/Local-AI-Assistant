"""Ruling 82a: the one rule for which characters a shell command may contain.

The backend applies it before classifying or showing a card, so the owner never approves
a command the app then refuses (the app's ``ShellCommandText`` is identical; both are
pinned by ``tests/fixtures/shell/grant_rules.json`` "command_text").

- CRLF is normalised to LF first (text pasted from Windows files, heredocs).
- Refused: every C0 control except tab and LF (so a carriage return that isn't part of a
  CRLF), DEL, every C1 control, the bidi controls (U+200E, U+200F, U+202A-202E,
  U+2066-2069) and the line/paragraph separators U+2028/2029.
- Everything else is allowed, including the emoji joiner U+200D and the variation
  selectors U+FE00-FE0F (``✔️``, ``❤️``, ``👨‍💻``).

A sudo argv element takes the same rule, plus no tab, LF or shell syntax (``sudo_argv``).
"""

from __future__ import annotations

import unicodedata

_BIDI = frozenset({0x200E, 0x200F, *range(0x202A, 0x202F), *range(0x2066, 0x206A)})
_SEPARATORS = frozenset({0x2028, 0x2029})
#: What a sudo argv element may never contain on top of the command rule: the shell
#: syntax ``sudo_argv`` refuses (the app's ``ShellRunPayload.privilegedProblem``).
SUDO_SYNTAX = frozenset("|;&<>()$`*?[]{}~!#\\")


def normalise_newlines(text: str) -> str:
    """CRLF → LF (the card and the app see the normalised text)."""
    return text.replace("\r\n", "\n")


def refused_code_point(value: int) -> bool:
    """A code point the rule refuses (tab and LF aside, which the callers decide)."""
    return (value < 0x20 and value not in (0x09, 0x0A)) or 0x7F <= value <= 0x9F \
        or value in _BIDI or value in _SEPARATORS


def _name(char: str) -> str:
    value = ord(char)
    label = unicodedata.name(char, "")
    return f"U+{value:04X}" + (f" {label}" if label else "")


def command_text_problem(text: str) -> str | None:
    """Why ``text`` (already CRLF-normalised) can't run, for the model; None when fine."""
    if "\r" in text:
        return ("The command contains a carriage return (\\r) that isn't part of a line "
                "break; remove it (use \\n line breaks). Nothing was run.")
    bad = [c for c in text if refused_code_point(ord(c))]
    if not bad:
        return None
    shown = ", ".join(dict.fromkeys(_name(c) for c in bad[:8]))
    return (f"The command contains invisible control or text-direction characters ({shown}) "
            "that could hide what runs; remove them. Emoji (including U+FE0F and U+200D) "
            "are fine. Nothing was run.")


def sudo_element_problem(element: str) -> str | None:
    """Why one sudo argv element can't run; None when fine (the app's rule too)."""
    if any(c in ("\t", "\n", "\r") or c in SUDO_SYNTAX for c in element):
        return "a sudo argument contains shell syntax or a line break"
    return command_text_problem(element)
