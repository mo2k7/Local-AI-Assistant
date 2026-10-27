"""Strict ``SKILL.md`` frontmatter parser.

Skill files come from the owner, from project folders the agent can write and from the
internet, so this reads only the small subset of YAML the open SKILL.md format uses and refuses
everything else: ``key: value`` scalars (plain, ``'single'``, ``"double"``), ``>``/``|`` block
scalars, ``[a, b]`` flow lists and ``- a`` block lists. Anchors, aliases, tags and flow maps are
never interpreted. Keys other than ``name``, ``description`` and ``modes`` (``license``,
``allowed-tools``, ``metadata``, …) are skipped with their indented lines and grant nothing.
"""

from __future__ import annotations

import json
import re
import unicodedata
from functools import lru_cache
from pathlib import Path
from typing import Any

import jsonschema

from agent_host.contracts.types.skills import MAX_SKILL_MD_BYTES, SkillFrontmatter, SkillMode

_KEY_LINE = re.compile(r"^([A-Za-z][A-Za-z0-9_-]*):(?:[ ]+(.*?))?[ ]*$")
_KNOWN_KEYS = frozenset({"name", "description", "modes"})
_BLOCK_INDICATORS = frozenset({">", "|", ">-", "|-", ">+", "|+"})
_UNSUPPORTED_PLAIN_START = tuple("{&*!%@`")
_SCHEMA_PATH = Path(__file__).resolve().parents[3] / "schemas" / "skills" / "frontmatter.json"


class SkillFormatError(ValueError):
    """The SKILL.md isn't valid. The message is safe to show the owner."""


@lru_cache(maxsize=1)
def _validator() -> jsonschema.Draft7Validator:
    schema = json.loads(_SCHEMA_PATH.read_text(encoding="utf-8"))
    return jsonschema.Draft7Validator(schema)


def parse_skill_md(text: str) -> tuple[SkillFrontmatter, str]:
    """Return the validated frontmatter and the instructions after the closing ``---``."""
    if len(text.encode("utf-8", errors="surrogatepass")) > MAX_SKILL_MD_BYTES:
        raise SkillFormatError("SKILL.md is larger than 64 KB.")
    text = text.removeprefix("﻿").replace("\r\n", "\n").replace("\r", "\n")
    lines = text.split("\n")
    if not lines or lines[0].rstrip() != "---":
        raise SkillFormatError("SKILL.md must start with a '---' frontmatter block.")
    try:
        close = next(i for i in range(1, len(lines)) if lines[i].rstrip() == "---")
    except StopIteration:
        raise SkillFormatError("SKILL.md's frontmatter has no closing '---'.") from None
    values = _parse_mapping(lines[1:close])
    if isinstance(values.get("description"), str):
        values["description"] = _one_line(values["description"])
    _validate(values)
    modes = tuple(SkillMode(mode) for mode in values.get("modes", []))
    front = SkillFrontmatter(name=values["name"], description=values["description"], modes=modes)
    return front, "\n".join(lines[close + 1:])


def _parse_mapping(lines: list[str]) -> dict[str, Any]:
    values: dict[str, Any] = {}
    seen: set[str] = set()
    index = 0
    while index < len(lines):
        line = lines[index]
        number = index + 2  # 1-based, after the opening fence
        index += 1
        if not line.strip() or line.lstrip().startswith("#"):
            continue
        if line[0] in " \t":
            raise SkillFormatError(f"Unexpected indentation on line {number} of SKILL.md.")
        match = _KEY_LINE.match(line)
        if match is None:
            raise SkillFormatError(f"Line {number} of SKILL.md isn't 'key: value'.")
        key, rest = match.group(1), match.group(2) or ""
        if key in seen:
            raise SkillFormatError(f"'{key}' appears twice in SKILL.md.")
        seen.add(key)
        continuation: list[str] = []
        while index < len(lines) and (not lines[index].strip() or lines[index][0] in " \t"):
            continuation.append(lines[index])
            index += 1
        if key in _KNOWN_KEYS:
            values[key] = _parse_value(key, rest, continuation)
    return values


def _parse_value(key: str, rest: str, continuation: list[str]) -> Any:
    if rest in _BLOCK_INDICATORS:
        return _block_scalar(rest, continuation)
    filled = [line for line in continuation if line.strip()]
    if rest.startswith("["):
        if filled:
            raise SkillFormatError(f"'{key}' must be a list on one line, like [code, research].")
        return _flow_list(key, rest)
    if not rest:
        if not filled:
            return ""
        items = [line.strip() for line in filled]
        if all(item == "-" or item.startswith("- ") for item in items):
            return [_scalar(key, item[1:].strip()) for item in items]
        raise SkillFormatError(f"'{key}' must be text or a list.")
    value = _scalar(key, rest)
    if filled:  # a plain scalar folded over several lines
        if rest[0] in "'\"":
            raise SkillFormatError(f"'{key}' has text after its closing quote.")
        value = " ".join([value, *(_strip_comment(line.strip()) for line in filled)])
    return value


def _block_scalar(indicator: str, continuation: list[str]) -> str:
    filled = [line for line in continuation if line.strip()]
    if not filled:
        return ""
    if any("\t" in line[: len(line) - len(line.lstrip())] for line in filled):
        raise SkillFormatError("SKILL.md block text must be indented with spaces.")
    indent = min(len(line) - len(line.lstrip(" ")) for line in filled)
    body = [line[indent:] if line.strip() else "" for line in continuation]
    while body and not body[-1]:
        body.pop()
    if indicator.startswith("|"):
        return "\n".join(body)
    folded: list[str] = []
    for line in body:
        if not line:
            folded.append("\n")
        elif folded and not folded[-1].endswith("\n"):
            folded.append(" " + line)
        else:
            folded.append(line)
    return "".join(folded).strip()


def _flow_list(key: str, rest: str) -> list[str]:
    rest = _strip_comment(rest)
    if not rest.endswith("]"):
        raise SkillFormatError(f"'{key}' list has no closing ']'.")
    inner = rest[1:-1].strip()
    if not inner:
        return []
    return [_scalar(key, item.strip()) for item in inner.split(",")]


def _scalar(key: str, raw: str) -> str:
    if not raw:
        return ""
    if raw[0] == "'":
        if len(raw) < 2 or not raw.endswith("'") or raw == "'":
            raise SkillFormatError(f"'{key}' has an unclosed quote.")
        inner = raw[1:-1]
        if re.search(r"(?<!')'(?!')", inner.replace("''", "")):
            raise SkillFormatError(f"'{key}' has an unclosed quote.")
        return inner.replace("''", "'")
    if raw[0] == '"':
        return _double_quoted(key, raw)
    if raw.startswith(_UNSUPPORTED_PLAIN_START) or raw[0] in "[]":
        raise SkillFormatError(f"'{key}' uses YAML that skills don't support.")
    return _strip_comment(raw)


_ESCAPES = {'"': '"', "\\": "\\", "n": "\n", "t": "\t", "/": "/"}


def _double_quoted(key: str, raw: str) -> str:
    out: list[str] = []
    index = 1
    while index < len(raw):
        char = raw[index]
        if char == "\\":
            if index + 1 >= len(raw) or raw[index + 1] not in _ESCAPES:
                raise SkillFormatError(f"'{key}' has an unsupported escape.")
            out.append(_ESCAPES[raw[index + 1]])
            index += 2
            continue
        if char == '"':
            if raw[index + 1:].strip():
                raise SkillFormatError(f"'{key}' has text after its closing quote.")
            return "".join(out)
        out.append(char)
        index += 1
    raise SkillFormatError(f"'{key}' has an unclosed quote.")


def _one_line(text: str) -> str:
    """The description goes into the system prompt: one line, NFKC-normalized (so look-alike
    angle brackets become ``<``/``>`` and are refused), with every line break, separator,
    control and format character turned into a space and runs of spaces collapsed."""
    normalized = unicodedata.normalize("NFKC", text)
    spaced = "".join(
        " " if char.isspace() or unicodedata.category(char) in {"Cc", "Cf", "Zl", "Zp"}
        else char
        for char in normalized
    )
    return " ".join(spaced.split())


def _strip_comment(text: str) -> str:
    position = text.find(" #")
    return (text[:position] if position >= 0 else text).strip()


_MESSAGES = {
    "name": "The name must be 1–64 lowercase letters, digits or hyphens.",
    "description": "The description must be 1–1024 characters with no < or >.",
    "modes": "modes may list only code, research and assistant, each once.",
}


def _validate(values: dict[str, Any]) -> None:
    errors = sorted(_validator().iter_errors(values), key=lambda error: list(error.path))
    if not errors:
        return
    error = errors[0]
    if error.validator == "required":
        raise SkillFormatError("SKILL.md needs a name and a description.")
    field = str(error.path[0]) if error.path else ""
    raise SkillFormatError(_MESSAGES.get(field, "SKILL.md's frontmatter isn't valid."))
