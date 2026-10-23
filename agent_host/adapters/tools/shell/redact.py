"""Secret masking for shell output.

Patterns live in ``tests/fixtures/shell/secrets.json`` so the Swift side can
bundle the same list. Each entry is ``{"name", "regex", "examples", ["group"]}``;
the match (or only capture ``group`` when given) is replaced with
``[REDACTED:<name>]``. Patterns are applied in file order, so more specific
ones come first. The regexes avoid Python-only syntax (named groups,
lookbehind) to stay portable to NSRegularExpression.

Terminal control sequences are stripped before matching (``strip_controls``,
Rulings 62h/62i): CSI, OSC and the other string sequences, charset
designations (``ESC ( B``), every other two-character escape (``ESC 7``,
``ESC =``), and C0/C1 controls except ``\\n``, ``\\t`` and ``\\r``. A colour code
or charset switch inside or right before a value would otherwise split it, or
glue a letter to it, so no pattern matches. SGR/EL colour goes without a
trace; a string sequence that is unterminated or over-long, and any other
sequence inside a word (Ruling 62j), replaces its line with a marker; a line
whose secret a removed sequence touched is masked whole;
patterns also match across a lone ``\\r``, and ``\\r`` overwrites collapse only
after masking (``redact``). The returned text is the stripped, redacted text.
The app follows the same order (docs/shell-protocol.md §3.2.1).

Known gaps (best effort only): a secret wrapped across lines is masked only
when its first line was masked (``redacted_continuation``) or it is a key body
(``openssh_key_body``/``pem_body_line``); a value split by a backslash-newline,
or split by spaces (``AKIA… …``), is not recognised.

The file is loaded at import. If it is missing or malformed the import fails:
silently skipping redaction would leak secrets to the model and the UI.

Speed (Python side only, output unchanged): most patterns start with ``\\b``
or a case-insensitive word, so ``re`` tries them at every character. For
those, ``_ACCELERATORS`` holds a *finder*: a regex that matches at every
position where the pattern can start a match and that ``re`` can scan for in
C. The pattern is then tried only at finder hits, which gives exactly the
matches ``sub`` would find (``_matches``). ``url_credentials`` gets a *required* regex
instead: every match contains a match of it, so when it is absent the
pattern is skipped. Each entry is pinned to the SHA-256 of the regex text it
was derived for; if ``secrets.json`` changes that pattern, the entry is
ignored and the pattern runs as a plain ``sub`` (slower, never weaker).
"""

from __future__ import annotations

import bisect
import hashlib
import json
import re
from collections.abc import Callable, Mapping, Sequence
from dataclasses import dataclass
from pathlib import Path

SECRETS_PATH = (
    Path(__file__).resolve().parents[4] / "tests" / "fixtures" / "shell" / "secrets.json"
)


@dataclass(frozen=True)
class SecretPattern:
    name: str
    regex: re.Pattern[str]
    group: int
    # Speed-ups from _ACCELERATORS (None when absent or when the pin is stale).
    finder: re.Pattern[str] | None = None
    required: re.Pattern[str] | None = None


# name -> (first 16 hex digits of SHA-256 of the pattern's regex text, kind, regex).
# Finder correctness: Python's case-insensitive matching treats only i, k and s
# as equal to anything beyond their own two cases (İ ı, K, ſ), checked
# exhaustively in test_shell_perf.py; the explicit first-character sets below
# include those, and the rest of each finder repeats the pattern's own text
# under the same (?i) flag.
_ACCELERATORS: dict[str, tuple[str, str, str]] = {
    # \bMII... starts at "MII"; \bsk-ant-... at "sk-ant-"; and so on.
    "pem_body_line": ("3b343e3271a207f9", "finder", r"MII"),
    "anthropic_api_key": ("c5c405d6b92089bb", "finder", r"sk-ant-"),
    "openai_api_key": ("5df7c05217c7624c", "finder", r"sk-"),
    "stripe_key": ("e353a148275ca1f6", "finder", r"[sr]k_(?:live|test)_"),
    "aws_access_key_id": (
        "e44e7e5ec4f7406c", "finder",
        r"(?:AKIA|ASIA|ABIA|ACCA|AGPA|AIDA|AIPA|ANPA|ANVA|AROA|APKA|ASCA)",
    ),
    "aws_secret_access_key": ("a358cc48d9610d38", "finder", r"[aA](?i:ws_?secret_?access_?key)"),
    "github_token": ("c812e200a59b5e6e", "finder", r"gh[pousr]_|github_pat_"),
    "google_api_key": ("46224ece11375623", "finder", r"AIza"),
    "google_oauth_token": ("25a927a904275303", "finder", r"ya29\."),
    "slack_token": ("5e998a68e54d8d03", "finder", r"xox"),
    "jwt": ("24d76f36558b7bdb", "finder", r"eyJ"),
    "bearer_token": ("873abf9ee4bc8180", "finder", r"[bB](?i:earer)"),
    "basic_auth_header": ("df729395fe400642", "finder", r"[aA](?i:uthorization:)"),
    "authorization_token": ("664ec57b5db7b425", "finder", r"[aA](?i:uthorization:)"),
    # A match starts at the first letter of a key word (api, apikey, access,
    # private, client, secret, token, passwd, password, credential(s), pass,
    # auth) or at the [_\-.] before pass, auth or pwd.
    "generic_secret_assignment": (
        "a0c7ef3157a30468", "finder",
        r"[aApPcCsS\u017ftT_.\-]"
        r"(?i:pi|ccess|rivate|lient|ecret|oken|ass|uth|redential|pass|auth|pwd)",
    ),
    # The scheme before :// can start anywhere, but every match contains this.
    "url_credentials": ("03da60cb7cd55d54", "required", r"://[^\s:/@]+:[^\s:/@]+@"),
}


def _accelerator(name: str, source: str) -> dict[str, re.Pattern[str]]:
    entry = _ACCELERATORS.get(name)
    if entry is None:
        return {}
    pin, kind, regex = entry
    if hashlib.sha256(source.encode("utf-8")).hexdigest()[:16] != pin:
        return {}  # the pattern changed after the accelerator was derived
    return {kind: re.compile(regex)}


def _load_patterns(path: Path) -> tuple[SecretPattern, ...]:
    try:
        raw = json.loads(path.read_text(encoding="utf-8"))
    except (OSError, ValueError) as exc:  # pragma: no cover - deployment error
        raise RuntimeError(f"cannot load shell secret patterns from {path}: {exc}") from exc
    if not isinstance(raw, list) or not raw:
        raise RuntimeError(f"shell secret patterns in {path} must be a non-empty list")
    patterns = []
    for entry in raw:
        try:
            patterns.append(
                SecretPattern(
                    name=str(entry["name"]),
                    regex=re.compile(entry["regex"]),
                    group=int(entry.get("group", 0)),
                    **_accelerator(str(entry["name"]), str(entry["regex"])),
                )
            )
        except (KeyError, TypeError, ValueError, re.error) as exc:
            raise RuntimeError(f"bad shell secret pattern {entry!r}: {exc}") from exc
    return tuple(patterns)


PATTERNS: tuple[SecretPattern, ...] = _load_patterns(SECRETS_PATH)


# ---------------------------------------------------------------------------
# Terminal control sequences (Rulings 62h, 62i)
# ---------------------------------------------------------------------------

#: Replaces a line where a removed sequence may hide part of a token (fail closed,
#: Rulings 62i/62j): an OSC/DCS/SOS/PM/APC that is unterminated or longer than
#: STRING_SEQUENCE_MAX characters, or any sequence but SGR/EL inside a word.
CONTROL_REMOVED_MARKER = "[control sequence removed]"
STRING_SEQUENCE_MAX = 2_048
# Left where a sequence other than SGR/EL was removed, until _mask_inside_word looks at
# its neighbours (C0 controls, so _CONTROL_RE removes them afterwards): one for a CSI,
# one for any other sequence.
_CSI_SENTINEL = "\x1e"
_SENTINEL = "\x1f"
_SENTINELS = _CSI_SENTINEL + _SENTINEL
# Token characters, with the separators of a secret's structure (``://``, ``user:pass@``,
# ``KEY=``) counted in (Ruling 62l).
_TOKEN_CLASS = r"[A-Za-z0-9_\-+/=.~:@]"
# Inside a word: a CSI right after a token character (its parameters may have taken the
# token's digits and its final byte the next letter, ``AKIA ESC[1; 234…``), or any other
# removed sequence with a token character on both sides.
_INSIDE_WORD_RE = re.compile(
    rf"(?<={_TOKEN_CLASS})(?:[\x1e\x1f]*\x1e|[\x1e\x1f]+(?={_TOKEN_CLASS}))")
# A CSI whose parameters are malformed: a private-marker byte (``< = > ?``) after the
# first parameter byte (``ESC [?25`` took a token's ``=``). Its line goes (Ruling 62l).
_MALFORMED_CSI_RE = re.compile(r"(?:\x1b\[|\x9b)(?:[<=>?][0-9:;]*|[0-9:;]+)[<=>?]")
# Every CSI (also partial) other than SGR/EL, once those are gone.
_CSI_RE = re.compile(r"(?:\x1b\[|\x9b)[0-?]*[ -/]*[@-~]?")
# C0/C1 controls but the sentinels (removed before the inside-word check).
_OTHER_CONTROL_RE = re.compile(r"[\x00-\x08\x0b\x0c\x0e-\x1d\x7f-\x9f]")
# SGR (``ESC [ … m``, colour) and EL (``ESC [ … K``, erase in line): ordinary colour.
# Removed without a trace, so a word coloured in the middle (grep --color) rejoins.
_SILENT_RE = re.compile(r"(?:\x1b\[|\x9b)[0-?]*[ -/]*[mK]")
# A string sequence ends at BEL or ST. Without one it is cut at CAN, SUB, a line end or
# the start of another sequence (ESC, an 8-bit introducer): every scan stops there, so
# stripping is linear.
_STRING_STOP = "\\x07\\x1b\\x18\\x1a\\n\\r\\x90\\x98\\x9b-\\x9f"

# Terminal control sequences (ECMA-48), tried at each ESC or 8-bit introducer:
# * ``string``: OSC ``ESC ]``, DCS ``ESC P``, SOS ``ESC X``, PM ``ESC ^``, APC ``ESC _``
#   (or 8-bit ``\x90 \x98 \x9d \x9e \x9f``) up to BEL or ST, any length. Without a
#   terminator (``term`` is None) its whole line is replaced by CONTROL_REMOVED_MARKER;
# * CSI ``ESC [`` / ``\x9b``: parameters, intermediates, final byte; also partial;
# * nF escapes ``ESC <0x20-0x2f>+ <0x30-0x7e>`` (charset designations ``ESC ( B``,
#   ``ESC ) 0``, ``ESC * X``, ``ESC + X``, ``ESC # 8``…); also partial;
# * every other two-character escape ``ESC <0x30-0x7e>`` (``ESC 7``/``ESC 8``,
#   ``ESC =``/``ESC >``, ``ESC c``, ``ESC M``…).
# A lone ESC and every other C0/C1 control are removed afterwards (``_CONTROL_RE``).
_ANSI_RE = re.compile(
    rf"(?P<string>\x1b[\]PX^_]|[\x90\x98\x9d\x9e\x9f])[^{_STRING_STOP}]*"
    r"(?P<term>\x07|\x1b\\|\x9c)?"
    r"|\x1b\[[0-?]*[ -/]*[@-~]?"
    r"|\x9b[0-?]*[ -/]*[@-~]?"
    r"|\x1b[ -/]+[0-~]?"
    r"|\x1b[0-~]"
)
_SEQUENCE_START_RE = re.compile(r"[\x1b\x90\x98\x9b\x9d-\x9f]")
_STRING_RE = re.compile(
    rf"(?:\x1b[\]PX^_]|[\x90\x98\x9d\x9e\x9f])[^{_STRING_STOP}]*(?P<term>\x07|\x1b\\|\x9c)?")
# C0 controls except \n, \t and \r (handled on its own), DEL and C1 controls.
_CONTROL_RE = re.compile(r"[\x00-\x08\x0b\x0c\x0e-\x1f\x7f-\x9f]")
# A line holding a lone \r (a progress overwrite), once \r\n became \n.
_CR_LINE_RE = re.compile(r"[^\n\r]*\r[^\n]*")
_STRIP_PASSES = 8


def _strip_escapes_once(text: str) -> str:
    """One pass: SGR/EL go without a trace; every other sequence leaves ``_SENTINEL``,
    except an unterminated or over-long string sequence, which replaces its whole line
    (line start to line end; the newline stays) with ``CONTROL_REMOVED_MARKER``."""
    if not _MALFORMED_CSI_RE.search(text) and not any(
            _overlong_or_open(m) for m in _STRING_RE.finditer(text)):
        # The usual case, in C: no string sequence has to drop its line.
        return _ANSI_RE.sub(_SENTINEL, _CSI_RE.sub(_CSI_SENTINEL, _SILENT_RE.sub("", text)))
    pieces: list[str] = []
    pos = 0
    match = _ANSI_RE.search(text)
    while match is not None:
        pieces.append(text[pos:match.start()])
        pos = match.end()
        if (match.group("string") is not None and _overlong_or_open(match)) or (
                _MALFORMED_CSI_RE.match(match.group(0))):
            while pieces and "\n" not in pieces[-1]:  # back to the start of the line
                pieces.pop()
            if pieces:
                pieces[-1] = pieces[-1][: pieces[-1].rfind("\n") + 1]
            pieces.append(CONTROL_REMOVED_MARKER)
            line_end = text.find("\n", pos)
            pos = len(text) if line_end < 0 else line_end
        elif _SILENT_RE.fullmatch(match.group(0)):
            pass
        elif _CSI_RE.fullmatch(match.group(0)):
            pieces.append(_CSI_SENTINEL)
        else:
            pieces.append(_SENTINEL)
        match = _ANSI_RE.search(text, pos)
    pieces.append(text[pos:])
    return "".join(pieces)


def _overlong_or_open(match: re.Match[str]) -> bool:
    """A string sequence without BEL/ST, or longer than ``STRING_SEQUENCE_MAX``."""
    return match.group("term") is None or match.end() - match.start() > STRING_SEQUENCE_MAX


def strip_controls(text: str) -> str:
    """Shell text without terminal control sequences (Rulings 62h, 62i, 62j).

    1. Remove escape sequences. Removing one can join an ESC left in front of it with
       the text after it into a new sequence (``ESC ESC[m (B``), so this repeats while
       one is left and something changed (at most ``_STRIP_PASSES`` passes; what is left
       goes as plain controls in step 4). An OSC/DCS/SOS/PM/APC that is unterminated or
       longer than ``STRING_SEQUENCE_MAX`` replaces its whole line with
       ``CONTROL_REMOVED_MARKER``.
    2. A line where a sequence other than SGR/EL sat inside a word becomes
       ``CONTROL_REMOVED_MARKER``: a CSI right after a token character, or any other
       sequence with a token character right before and right after it (controls
       between them don't count).
    3. ``\r\n`` → ``\n``.
    4. Remove every C0 control but ``\n``, ``\t`` and ``\r``, DEL and C1 controls.

    A lone ``\r`` stays: ``redact`` matches secrets across it and collapses the
    overwrite only after masking (Ruling 62i). The number of lines never changes.
    """
    if _SEQUENCE_START_RE.search(text):
        for _ in range(_STRIP_PASSES):
            stripped = _strip_escapes_once(text)
            if stripped == text:
                break
            text = stripped
            if not _SEQUENCE_START_RE.search(text):
                break
    if _CSI_SENTINEL in text or _SENTINEL in text:
        # Other controls go first, so they don't separate a sequence from its word.
        text = _mask_inside_word(_OTHER_CONTROL_RE.sub("", text))
    if "\r\n" in text:
        text = text.replace("\r\n", "\n")
    return _CONTROL_RE.sub("", text)


def _mask_inside_word(text: str) -> str:
    """A line where a removed sequence (other than SGR/EL) sat inside a word becomes the
    marker: it may have taken part of a token (``AKIA ESC]0;tIO BEL SFOD…``,
    ``AKIA ESC[1; 234…``)."""
    found = [m.start() for m in _INSIDE_WORD_RE.finditer(text)]
    if not found:
        return text
    newlines = [m.start() for m in re.finditer("\n", text)]
    rows = text.split("\n")
    for position in found:
        rows[bisect.bisect_left(newlines, position)] = CONTROL_REMOVED_MARKER
    return "\n".join(rows)


def _final_segment(match: re.Match[str]) -> str:
    """A terminal shows the last write of a ``\\r``-overwritten line: keep the last
    non-empty segment (a trailing ``\\r`` with nothing after it overwrites nothing)."""
    for segment in reversed(match.group(0).split("\r")):
        if segment:
            return segment
    return ""


def collapse_overwrites(text: str) -> str:
    """``\\r\\n`` → ``\\n``; a line with a lone ``\\r`` keeps its final segment."""
    if "\r" not in text:
        return text
    return _CR_LINE_RE.sub(_final_segment, text.replace("\r\n", "\n"))


# ---------------------------------------------------------------------------
# Masking
# ---------------------------------------------------------------------------


def _matches(pattern: SecretPattern, view: str) -> list[re.Match[str]]:
    """Every match ``pattern.regex.sub`` would replace in ``view``, in order.

    With a finder the pattern is tried only where the finder matches: a match can only
    start at a finder hit, so trying hits in order finds the same leftmost,
    non-overlapping matches. ``match(view, pos)`` sees the text before ``pos``, so
    ``\\b`` behaves as in ``sub``.
    """
    regex = pattern.regex
    if pattern.finder is not None:
        found: list[re.Match[str]] = []
        hit = pattern.finder.search(view)
        while hit is not None:
            start = hit.start()
            match = regex.match(view, start)
            if match is None:
                hit = pattern.finder.search(view, start + 1)
                continue
            if match.end() == start:  # pragma: no cover - no accelerated pattern is empty
                return list(regex.finditer(view))  # sub's empty-match rules
            found.append(match)
            hit = pattern.finder.search(view, match.end())
        return found
    if pattern.required is not None and not pattern.required.search(view):
        return []  # no match is possible
    return list(regex.finditer(view))


def _apply(
    pattern: SecretPattern, source: str, view: str,
    to_source: Callable[[int], int] | None = None,
) -> str:
    """Mask in ``source`` what ``pattern`` matches in ``view``. ``to_source`` maps a view
    index to its source index (None: the same index)."""
    found = _matches(pattern, view)
    if not found:
        return source

    def span(start: int, end: int) -> tuple[int, int]:
        if to_source is None:
            return start, end
        if end <= start:
            return to_source(start), to_source(start)
        return to_source(start), to_source(end - 1) + 1

    tag = f"[REDACTED:{pattern.name}]"
    pieces: list[str] = []
    last = 0
    for match in found:
        start, end = span(*match.span())
        pieces.append(source[last:start])
        if pattern.group == 0:
            pieces.append(tag)
        else:
            g_start, g_end = match.span(pattern.group)
            if g_start < 0:
                pieces.append(source[start:end])
            else:
                g_start, g_end = span(g_start, g_end)
                pieces.append(source[start:g_start] + tag + source[g_end:end])
        last = end
    pieces.append(source[last:])
    return "".join(pieces)


def _without_cr(text: str) -> tuple[str, Callable[[int], int]]:
    """``text`` without its ``\\r``, and the view → source index map."""
    # The view index in front of which each removed \r sat.
    shifts = [m.start() - n for n, m in enumerate(re.finditer("\r", text))]
    return text.replace("\r", ""), lambda index: index + bisect.bisect_right(shifts, index)


def _mask_patterns(text: str, patterns: Sequence[SecretPattern]) -> str:
    """Apply every pattern in file order. Across a lone ``\\r`` (Ruling 62i) each one
    runs on two views of the text, and what matches is masked in the text itself:
    first ``\\r`` removed (a token cut by ``\\r`` is whole again; were its prefix masked
    first, the rest would stay visible), then ``\\r`` as a line break (an overwritten
    header or key prefix still anchors the value after it)."""
    for pattern in patterns:
        if "\r" not in text:
            text = _apply(pattern, text, text)
            continue
        view, to_source = _without_cr(text)
        text = _apply(pattern, text, view, to_source)
        if "\r" in text:
            text = _apply(pattern, text, text.replace("\r", "\n"))
    return text


# Every sequence or control ``strip_controls`` removes, in one pass (lenient view).
_REMOVED_RE = re.compile(_ANSI_RE.pattern + r"|[\x00-\x08\x0b\x0c\x0e-\x1f\x7f-\x9f]")


# The lenient views (``_lenient_view``), one regex and ``expand`` template per ``drop``.
# Every alternative removes what _ANSI_RE or a control removes; the named groups are
# what the view keeps. String sequences and controls always go whole.
_STRING_ALT = (rf"(?:\x1b[\]PX^_]|[\x90\x98\x9d\x9e\x9f])[^{_STRING_STOP}]*"
               r"(?:\x07|\x1b\\|\x9c)?")
_FULL_ALTS = (r"\x1b\[[0-?]*[ -/]*[@-~]?|\x9b[0-?]*[ -/]*[@-~]?|\x1b[ -/]+[0-~]?|\x1b[0-~]"
              r"|[\x00-\x08\x0b\x0c\x0e-\x1f\x7f-\x9f]")
_LENIENT: dict[int, tuple[re.Pattern[str], str]] = {
    # The final byte when it is a letter (CSI) or a letter or digit (other escapes).
    0: (re.compile(
        _STRING_ALT
        + r"|\x1b\[[0-?]*[ -/]*(?:(?P<a>[A-Za-z])|[@-~])?"
        + r"|\x9b[0-?]*[ -/]*(?:(?P<b>[A-Za-z])|[@-~])?"
        + r"|\x1b[ -/]+(?:(?P<c>[0-9A-Za-z])|[0-~])?"
        + r"|\x1b(?:(?P<d>[0-9A-Za-z])|[0-~])"
        + r"|[\x00-\x08\x0b\x0c\x0e-\x1f\x7f-\x9f]"), r"\g<a>\g<b>\g<c>\g<d>"),
    # Like 0, but SGR/EL go whole (their final byte was their own: a colour code, not a
    # token's letter, next to an escape that did take one).
    4: (re.compile(
        _STRING_ALT
        + r"|(?:\x1b\[|\x9b)[0-?]*[ -/]*[mK]"
        + r"|\x1b\[[0-?]*[ -/]*(?:(?P<a>[A-Za-z])|[@-~])?"
        + r"|\x9b[0-?]*[ -/]*(?:(?P<b>[A-Za-z])|[@-~])?"
        + r"|\x1b[ -/]+(?:(?P<c>[0-9A-Za-z])|[0-~])?"
        + r"|\x1b(?:(?P<d>[0-9A-Za-z])|[0-~])"
        + r"|[\x00-\x08\x0b\x0c\x0e-\x1f\x7f-\x9f]"), r"\g<a>\g<b>\g<c>\g<d>"),
    # An escape other than CSI: all but the ESC (``sk ESC -ant``: it took ``-a``). A CSI
    # goes whole here (what follows its ``[`` is in view 2).
    1: (re.compile(
        _STRING_ALT
        + r"|\x1b\[[0-?]*[ -/]*[@-~]?"
        + r"|\x1b(?P<a>[ -/]+[0-~]?|[0-~])"
        + "|" + _FULL_ALTS), r"\g<a>"),
    # What an escape may have taken from a token: a CSI's parameters (after the last
    # ``;``: a token holds none, so what precedes it was the escape's own) with its
    # intermediates and final byte (``ESC [`` took ``0123m``, ``ESC [1;`` took ``0123m``:
    # an SGR made of the token's tail), or an nF escape's all but ``ESC`` and its first
    # intermediate (``ESC (`` took ``-a``).
    2: (re.compile(
        _STRING_ALT
        + r"|\x1b\[(?:[0-?]*;)?(?P<a>[0-?]*[ -/]*[@-~]?)"
        + r"|\x9b(?:[0-?]*;)?(?P<b>[0-?]*[ -/]*[@-~]?)"
        + r"|\x1b[ -/](?P<d>[ -/]*[0-~]?)"
        + "|" + _FULL_ALTS), r"\g<a>\g<b>\g<d>"),
}


def _lenient_view(text: str, drop: int) -> tuple[str, list[int], list[int]]:
    """A view of ``text`` without what stripping removes, but keeping what a malformed
    escape may have taken from a token, and the view indices where a sequence sat.

    ``drop == 0``: a sequence goes, but its final byte stays when it is a letter (or,
    after a non-CSI escape, a digit): ``ESC [`` took the token's first letter. For a
    sequence right after a visible character, ``drop == 1`` keeps all but the ESC
    (``sk ESC -ant``: it took ``-a``), ``drop == 2`` all but its first two characters
    (``sk ESC ( -ant``, ``sk ESC [ 0123``) and ``drop == 3`` what follows a CSI's
    parameters (``sk ESC [1; -ant``). String sequences and controls always go. Lines
    are unchanged (no sequence holds a newline).

    Returns the view, the view index where each removed sequence sat (ascending) and how
    many of its characters the view kept there.
    """
    pieces: list[str] = []
    points: list[int] = []
    kept: list[int] = []
    length = pos = 0
    regex, template = _LENIENT[drop]
    for match in regex.finditer(text):
        chunk = text[pos:match.start()]
        pieces.append(chunk)
        length += len(chunk)
        points.append(length)
        keep = match.expand(template)
        pieces.append(keep)
        kept.append(len(keep))
        length += len(keep)
        pos = match.end()
    pieces.append(text[pos:])
    return "".join(pieces), points, kept


# Which lines get which lenient views (Rulings 62j, 62l).
# A removed sequence other than a well-formed SGR/EL, or any other removed control.
_ODD_RE = re.compile(r"\x1b(?!\[[0-?]*[ -/]*[mK])|\x9b(?![0-?]*[ -/]*[mK])"
                     r"|[\x00-\x08\x0b\x0c\x0e-\x1a\x1c-\x1f\x7f-\x9a\x9c-\x9f]")
_TOKEN_CHARS = frozenset(
    "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789_-+/=.~:@")
_CONTROLS = r"\x00-\x08\x0b\x0c\x0e-\x1f\x7f-\x9f"
# Row-level scans (``^`` with MULTILINE: each tries only at line starts, so linear).
_ROW_WITH_CONTROL_RE = re.compile(rf"(?m)^[^\n{_CONTROLS}]*[{_CONTROLS}]")
_ROW_TOKEN_THEN_ESCAPE_RE = re.compile(rf"(?m)^[^\n]*?{_TOKEN_CLASS}[\x1b\x9b]")


def _lenient_rows(text: str) -> tuple[list[int], list[int], list[int]]:
    """``(rows for view 0, rows for views 4 and 1, rows for view 2)``, by index.

    View 0 runs on every row holding a removed sequence or control (Ruling 62l). Views
    4 and 1 differ from the stripped text, or from view 0, only where an escape other
    than SGR/EL sits (view 4 drops SGR/EL whole; view 1 keeps CSI out), so they run on
    those rows. View 2 runs there too, and wherever a token character is directly
    followed by an escape, SGR/EL included (Ruling 62l)."""
    newlines = [match.start() for match in re.finditer("\n", text)]

    def rows_of(regex: re.Pattern[str]) -> set[int]:
        return {bisect.bisect_left(newlines, m.start()) for m in regex.finditer(text)}

    every = rows_of(_ROW_WITH_CONTROL_RE)
    if not every:
        return [], [], []
    odd = rows_of(_ODD_RE)
    costly = odd | rows_of(_ROW_TOKEN_THEN_ESCAPE_RE)
    return sorted(every), sorted(odd), sorted(costly)


def _hit_lines(text: str, patterns: Sequence[SecretPattern]) -> dict[int, str]:
    """``{line index: pattern name}`` for each secret that touches a control sequence
    stripping removes (Ruling 62i), found on the lenient views (``_lenient_view``) of
    the lines where they can matter (``_lenient_rows``, Rulings 62j/62l).

    Stripping can eat part of a token (``ESC [`` takes the next letter as its final
    byte), so such a line is masked whole.
    """
    every, odd, costly = _lenient_rows(text)
    if not every:
        return {}
    rows = text.split("\n")
    lines: dict[int, str] = {}
    for drop, chosen in ((0, every), (4, odd), (1, odd), (2, costly)):
        if not chosen:
            continue
        regex, template = _LENIENT[drop]
        views = regex.sub(template, "\n".join(rows[i] for i in chosen)).split("\n")
        found = _hits_in_rows([rows[i] for i in chosen], views, patterns, drop)
        for index, name in found.items():
            lines.setdefault(chosen[index], name)
    return lines


def _hits_in_rows(rows: list[str], view_rows: list[str], patterns: Sequence[SecretPattern],
                  drop: int) -> dict[int, str]:
    """``_hit_lines`` on one lenient view (``view_rows``, made from ``rows``):
    ``{index into rows: name}``. Where a sequence sat and what it kept
    (``_lenient_view``) is worked out only for the rows a pattern matched in."""
    lines: dict[int, str] = {}
    view = "\n".join(view_rows)
    newlines = [m.start() for m in re.finditer("\n", view)]
    # Like _mask_patterns: \r as a line break (an overwritten header still anchors its
    # value) and, when there is one, \r removed (a token cut by \r is whole again).
    views: list[tuple[str, Callable[[int], int] | None]] = [(view.replace("\r", "\n"), None)]
    if "\r" in view:
        views.append(_without_cr(view))
    details: dict[tuple[int, int], tuple[str, list[int], list[int]]] = {}
    plains: dict[int, str] = {}
    for pattern in patterns:
        for candidate, to_view in views:
            for match in _matches(pattern, candidate):
                if to_view is None and _survives_stripping(match, rows, view_rows, newlines,
                                                           plains):
                    continue
                _check_hit(lines, pattern, match, to_view, rows, newlines, drop, details)
    return lines


def _survives_stripping(match: re.Match[str], rows: list[str], view_rows: list[str],
                        newlines: list[int], plains: dict[int, str]) -> bool:
    """The match lies in one row and its text occurs as often in that row with every
    sequence dropped as in the view: stripping left every occurrence whole, so the
    strict pass masks it, and no line needs masking (a fast skip)."""
    start, end = match.span()
    row = bisect.bisect_left(newlines, start)
    if row != bisect.bisect_left(newlines, max(start, end - 1)):
        return False
    if row not in plains:
        plains[row] = _REMOVED_RE.sub("", rows[row])
    text = match.group(0)
    return bool(text) and view_rows[row].count(text) == plains[row].count(text)


def _check_hit(lines: dict[int, str], pattern: SecretPattern, match: re.Match[str],
               to_view: Callable[[int], int] | None, rows: list[str], newlines: list[int],
               drop: int, details: dict[tuple[int, int], tuple[str, list[int], list[int]]],
               ) -> None:
    """Record the match's rows if a removed sequence touches what it masks."""
    # The masked part: the value of a key=value pattern, not its key.
    start, end = match.span(pattern.group)
    if start < 0 or end <= start:
        return
    whole_start, whole_end = match.span()
    if to_view is not None:
        start, end = to_view(start), to_view(end - 1) + 1
        whole_start, whole_end = to_view(whole_start), to_view(max(whole_start,
                                                                   whole_end - 1)) + 1
    first = bisect.bisect_left(newlines, whole_start)
    last = bisect.bisect_left(newlines, max(whole_start, whole_end - 1))
    base = newlines[first - 1] + 1 if first else 0  # where row ``first`` starts in the view
    if (first, last) not in details:
        details[first, last] = _lenient_view("\n".join(rows[first:last + 1]), drop)
    view, points, kept = details[first, last]
    start, end, whole_start, whole_end = (start - base, end - base, whole_start - base,
                                          whole_end - base)
    if (_touches(start, end, points, kept)
            or _keeps_punctuation(whole_start, whole_end, view, points, kept,
                                  any_kept=drop == 4, in_word=drop == 0)):
        for row in range(first, last + 1):
            lines.setdefault(row, pattern.name)


def _touches(start: int, end: int, points: list[int], kept: list[int]) -> bool:
    """A removed sequence sat strictly inside ``[start, end)``, or the view kept some of
    its characters inside it (``ESC [`` took the token's first letter)."""
    first = bisect.bisect_left(points, start)
    if first > 0 and points[first - 1] + kept[first - 1] > start:
        return True  # kept characters from just before ``start`` reach into it
    index = first
    while index < len(points) and points[index] < end:
        if points[index] > start or kept[index]:
            return True
        index += 1
    return False


def _keeps_punctuation(start: int, end: int, view: str, points: list[int],
                       kept: list[int], *, any_kept: bool = False,
                       in_word: bool = False) -> bool:
    """The view kept a non-alphanumeric character of a removed sequence inside the whole
    match ``[start, end)``: the escape took a separator of the secret's structure
    (``user:pass ESC @host``), so the line goes. With ``any_kept`` (view 4, where only
    escapes other than SGR/EL keep their final byte) any kept character counts: the
    escape took a letter of the key (``ESC [`` before ``API_KEY=``). With ``in_word``
    (view 0) a kept letter counts when token characters surround it: an SGR/EL inside a
    word took it (``API_ ESC[K EY=``)."""
    index = bisect.bisect_left(points, start)
    if index > 0:
        index -= 1
    while index < len(points) and points[index] < end:
        point, count = points[index], kept[index]
        if in_word and count and start <= point < end and _kept_run_in_word(
                view, points, kept, index):
            return True
        for offset in range(max(point, start), min(point + count, end)):
            if any_kept or not view[offset].isalnum():
                return True
        index += 1
    return False


def _kept_run_in_word(view: str, points: list[int], kept: list[int], index: int) -> bool:
    """The kept characters of sequence ``index``, together with those of the sequences
    right next to it (one chain, ``ESC[m ESC[K``), have token characters on both sides."""
    left, right = points[index], points[index] + kept[index]
    before = index - 1
    while before >= 0 and points[before] + kept[before] == left:
        left = points[before]
        before -= 1
    after = index + 1
    while after < len(points) and points[after] == right:
        right += kept[after]
        after += 1
    return (0 < left and right < len(view) and view[left - 1] in _TOKEN_CHARS
            and view[right] in _TOKEN_CHARS)


def _mask_lines(text: str, lines: Mapping[int, str]) -> str:
    rows = text.split("\n")
    for index, name in lines.items():
        if index < len(rows):
            rows[index] = f"[REDACTED:{name}]"
    return "\n".join(rows)


def redact_with(text: str, patterns: Sequence[SecretPattern]) -> str:
    """``redact`` with the given patterns (the perf tests' reference passes its own)."""
    hits = _hit_lines(text, patterns) if _CONTROL_RE.search(text) else {}
    text = strip_controls(text)
    if hits:
        text = _mask_lines(text, hits)
    return collapse_overwrites(_mask_patterns(text, patterns))


def redact(text: str) -> str:
    """Model-facing shell text with every known secret masked (Rulings 62h, 62i).

    1. A secret that touches a control sequence stripping removes (matched on the
       lenient view, ``_hit_lines``): its whole line is masked (after step 2).
    2. ``strip_controls``: escape sequences and controls go; a lone ``\\r`` stays.
    3. Every pattern, in file order; across a lone ``\\r`` also on the ``\\r``-as-newline
       and ``\\r``-removed views (``_mask_patterns``).
    4. ``collapse_overwrites``: an overwritten line keeps its final segment, only now
       that everything in it is masked.
    """
    return redact_with(text, PATTERNS)
