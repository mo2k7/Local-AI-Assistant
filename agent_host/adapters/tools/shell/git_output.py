"""Sensitive-file filter for git output (Ruling 59, defence in depth).

Hardened git reads already exclude sensitive files with pathspecs (Ruling 53),
but git's case folding is ASCII-only and an option could still slip past.
This filter runs on the output (S4a applies it before redaction and capping
when ``CommandAssessment.output_filter == "git_sensitive"``): it removes every
per-file section whose path names a sensitive file, using the classifier's
name table with Python's Unicode case folding (``.ſsh`` is caught).

A section starts at a ``diff --git``, ``diff --cc`` or ``diff --combined``
line and ends at the next one or at a ``commit <hash>`` line. Its paths are
read from the header and from ``---``/``+++``, rename/copy and ``Binary
files`` lines, with git's C-style quoting undone. In patch output every
content line starts with ``+``, ``-``, space or ``\\``, so file content
can't fake a header; ``--line-prefix``, ``--graph`` and
``--output-indicator-*``, which would change that, are never auto-approved.
Word-diff output has no such prefix, so there the filter is best effort (the
pathspec exclusions still apply).

The scan is a single pass over the lines; each path line costs one regex
search, so the whole filter is linear in the output size.
"""

from __future__ import annotations

import re

from agent_host.adapters.tools.shell.classifier import (
    _OUTPUT_ANYWHERE_RE,
    _OUTPUT_AT_START_RE,
)
from agent_host.adapters.tools.shell.redact import _ANSI_RE

_SECTION_START_RE = re.compile(r"diff --(?:git|cc|combined) ")
_COMMIT_RE = re.compile(r"commit [0-9a-f]{7,64}(?:\s|$)")
_PATH_LINE_RE = re.compile(
    r"(?:--- |\+\+\+ |rename from |rename to |copy from |copy to |Binary files )"
)
_QUOTED_RE = re.compile(r'"((?:[^"\\]|\\.)*)"')
_ESCAPES = {"n": "\n", "t": "\t", "r": "\r", "a": "\a", "b": "\b", "f": "\f", "v": "\v",
            "\\": "\\", '"': '"'}


def _unquote(body: str) -> str:
    """Undo git's C-style path quoting (octal bytes are UTF-8)."""
    out = bytearray()
    i = 0
    while i < len(body):
        ch = body[i]
        if ch == "\\" and i + 1 < len(body):
            nxt = body[i + 1]
            octal = re.match(r"[0-7]{1,3}", body[i + 1:i + 4])
            if octal:
                out.append(int(octal.group(0), 8) & 0xFF)
                i += 1 + len(octal.group(0))
                continue
            out += _ESCAPES.get(nxt, nxt).encode("utf-8")
            i += 2
            continue
        out += ch.encode("utf-8", "surrogatepass")
        i += 1
    return out.decode("utf-8", "replace")


_SPACE_RE = re.compile(r"\s+")


def _mentions_sensitive_name(text: str) -> bool:
    """classifier._OUTPUT_NAME_RE over text with whitespace read as a path separator."""
    text = _SPACE_RE.sub("/", text)
    return bool(_OUTPUT_AT_START_RE.match(text) or _OUTPUT_ANYWHERE_RE.search(text))


def _names_sensitive(line: str) -> bool:
    if _mentions_sensitive_name(line):
        return True
    if '"' in line:
        return _mentions_sensitive_name(
            _QUOTED_RE.sub(lambda m: f" {_unquote(m.group(1))} ", line))
    return False


def filter_git_output(text: str) -> tuple[str, int]:
    """Replace each sensitive file's section with one line; return (text, sections removed)."""
    out: list[str] = []
    section: list[str] | None = None
    sensitive = False
    omitted = 0

    def close() -> None:
        nonlocal section, omitted
        if section is None:
            return
        if sensitive:
            out.append(f"[sensitive file omitted: {len(section)} lines]\n")
            omitted += 1
        else:
            out.extend(section)
        section = None

    for line in text.splitlines(keepends=True):
        plain = _ANSI_RE.sub("", line) if "\x1b" in line else line
        if _SECTION_START_RE.match(plain):
            close()
            section = [line]
            sensitive = _names_sensitive(plain[:-1] if plain.endswith("\n") else plain)
            continue
        if section is None:
            out.append(line)
            continue
        if _COMMIT_RE.match(plain):
            close()
            out.append(line)
            continue
        section.append(line)
        if not sensitive and _PATH_LINE_RE.match(plain):
            sensitive = _names_sensitive(plain.rstrip("\n"))
    close()
    return "".join(out), omitted
