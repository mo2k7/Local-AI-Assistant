"""Sensitive-file filter for git output (Ruling 59, defence in depth).

Hardened git reads already exclude sensitive files with pathspecs (Ruling 53),
but git's case folding is ASCII-only and an option could still slip past.
This filter runs on the output (S4a applies it before redaction and capping
when ``CommandAssessment.output_filter == "git_sensitive"``): it removes every
per-file section whose path names a sensitive file, using the classifier's
name table with Python's Unicode case folding (``.ſsh`` is caught).

A section starts at a ``diff --git``, ``diff --cc`` or ``diff --combined``
line and ends at the next one or at a ``commit <hash>`` line (lines end at
"\\n" only). Its paths are read from the header and from the ``---``/``+++``,
rename/copy and ``Binary files`` lines of its extended header (before the
first hunk), with git's C-style quoting undone. In patch output every
content line starts with ``+``, ``-``, space or ``\\``, so file content
can't fake a header; ``--line-prefix``, ``--graph`` and
``--output-indicator-*``, which would change that, are never auto-approved.
Word-diff output has no such prefix, so there the filter is best effort (the
pathspec exclusions still apply).

The filter is linear in the output size: plain output is cut at headers by
one regex scan and only extended headers are read; coloured output is read
line by line.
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
# A quoted path never holds a raw newline (git writes \n), so quotes pair
# within one line even when lines are checked joined together.
_QUOTED_RE = re.compile(r'"((?:[^"\\\n]|\\[^\n])*)"')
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


_RARE_SPACE_RE = re.compile(r"[^\S \t\n]")  # whitespace other than space, tab, newline


def _may_name_sensitive(text: str) -> bool:
    """A cheaper superset of _names_sensitive(text), for the no-hit fast path.

    Spaces, tabs and newlines become "/" by str.replace and runs of "/" are
    collapsed: every name pattern needs just one "/" where the exact check
    (whitespace runs to one "/") has one or more, so whatever matches there
    matches here. Quoted paths and other whitespace take the exact check.
    """
    if '"' in text or _RARE_SPACE_RE.search(text):
        return _names_sensitive(text)
    flat = text.replace(" ", "/").replace("\t", "/").replace("\n", "/")
    while "//" in flat:
        flat = flat.replace("//", "/")
    return bool(_OUTPUT_AT_START_RE.match(flat) or _OUTPUT_ANYWHERE_RE.search(flat))


def _names_sensitive(line: str) -> bool:
    if _mentions_sensitive_name(line):
        return True
    if '"' in line:
        return _mentions_sensitive_name(
            _QUOTED_RE.sub(lambda m: f" {_unquote(m.group(1))} ", line))
    return False


# Every line a section's paths can come from (and some content lines too).
_HEADERISH_RE = re.compile(
    r"^(?:diff --(?:git|cc|combined) |--- |\+\+\+ |rename (?:from|to) |copy (?:from|to) "
    r"|Binary files ).*",
    re.MULTILINE,
)
_BOUNDARY_RE = re.compile(
    r"^(?:diff --(?:git|cc|combined) |commit [0-9a-f]{7,64}(?:\s|$))", re.MULTILINE
)
_HUNK_START_RE = re.compile(r"^(?:@@|GIT binary patch)", re.MULTILINE)


def _lines(text: str) -> list[str]:
    """Lines split on "\n" only (str.splitlines would also split on \r, \x1c-\x1e,
    \x85 and U+2028/9, letting file content end a section early)."""
    parts = text.split("\n")
    lines = [part + "\n" for part in parts[:-1]]
    if parts[-1]:
        lines.append(parts[-1])
    return lines


def _omitted(lines: int) -> str:
    return f"[sensitive file omitted: {lines} lines]\n"


def _section_names_sensitive(section: str) -> bool:
    """Header line, plus path lines of the extended header (before the first hunk)."""
    hunk = _HUNK_START_RE.search(section)
    header = section[: hunk.start()] if hunk else section
    first, *rest = header.split("\n")
    return _names_sensitive("\n".join([first, *(line for line in rest if _PATH_LINE_RE.match(line))]))


def filter_git_output(text: str) -> tuple[str, int]:
    """Replace each sensitive file's section with one line; return (text, sections removed).

    Plain output takes a fast path: one check over all header-like lines
    returns the text untouched when none names a sensitive file; otherwise one
    scan finds every section and commit header, and only each section's
    extended header is read. Coloured output
    (ANSI codes around the headers) goes line by line.
    """
    if "\x1b" in text:
        return _filter_lines(text)
    # One check over every header-like line at once: when none names a
    # sensitive file (the usual case after the git exclusions), nothing is cut.
    if not _may_name_sensitive("\n".join(_HEADERISH_RE.findall(text))):
        return text, 0
    bounds = [m.start() for m in _BOUNDARY_RE.finditer(text)]
    if not bounds:
        return text, 0
    out = [text[: bounds[0]]]
    omitted = 0
    for start, end in zip(bounds, [*bounds[1:], len(text)], strict=True):
        chunk = text[start:end]
        if chunk.startswith("diff --") and _section_names_sensitive(chunk):
            out.append(_omitted(chunk.count("\n") + (not chunk.endswith("\n"))))
            omitted += 1
        else:
            out.append(chunk)
    return "".join(out), omitted


def _filter_lines(text: str) -> tuple[str, int]:
    """filter_git_output, line by line, matching headers with ANSI codes removed."""
    out: list[str] = []
    section: list[str] | None = None
    sensitive = in_header = False
    omitted = 0

    def close() -> None:
        nonlocal section, omitted
        if section is None:
            return
        if sensitive:
            out.append(_omitted(len(section)))
            omitted += 1
        else:
            out.extend(section)
        section = None

    for line in _lines(text):
        plain = _ANSI_RE.sub("", line) if "\x1b" in line else line
        if _SECTION_START_RE.match(plain):
            close()
            section = [line]
            in_header = True
            sensitive = _names_sensitive(plain.removesuffix("\n"))
            continue
        if section is None:
            out.append(line)
            continue
        if _COMMIT_RE.match(plain):
            close()
            out.append(line)
            continue
        section.append(line)
        if plain.startswith(("@@", "GIT binary patch")):
            in_header = False
        elif in_header and not sensitive and _PATH_LINE_RE.match(plain):
            sensitive = _names_sensitive(plain.removesuffix("\n"))
    close()
    return "".join(out), omitted
