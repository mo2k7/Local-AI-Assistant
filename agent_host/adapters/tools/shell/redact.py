"""Secret masking for shell output.

Patterns live in ``tests/fixtures/shell/secrets.json`` so the Swift side can
bundle the same list. Each entry is ``{"name", "regex", "examples", ["group"]}``;
the match (or only capture ``group`` when given) is replaced with
``[REDACTED:<name>]``. Patterns are applied in file order, so more specific
ones come first. The regexes avoid Python-only syntax (named groups,
lookbehind) to stay portable to NSRegularExpression.

Terminal control sequences are stripped before matching (``strip_controls``,
Ruling 62h): CSI, OSC and the other string sequences (also unterminated, up to
a bound), charset designations (``ESC ( B``), every other two-character escape
(``ESC 7``, ``ESC =``), and C0/C1 controls except ``\\n`` and ``\\t``; ``\\r\\n``
becomes ``\\n`` and a ``\\r``-overwritten line keeps its final segment. A
colour code or charset switch inside or right before a value would otherwise
split it, or glue a letter to it, so no pattern matches. The returned text is
the stripped, redacted text. The app strips the same classes before it
redacts (docs/shell-protocol.md §3.2).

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
matches ``sub`` would find. ``url_credentials`` gets a *required* regex
instead: every match contains a match of it, so when it is absent the
pattern is skipped. Each entry is pinned to the SHA-256 of the regex text it
was derived for; if ``secrets.json`` changes that pattern, the entry is
ignored and the pattern runs as a plain ``sub`` (slower, never weaker).
"""

from __future__ import annotations

import hashlib
import json
import re
from dataclasses import dataclass
from functools import partial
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

#: How much of an unterminated OSC/DCS/SOS/PM/APC string is dropped (Ruling 62h). A
#: terminated one (BEL or ST) is dropped whole, however long.
OSC_UNTERMINATED_MAX = 2_048
# A string sequence ends at BEL or ST; it is cut at CAN, SUB, a line end or the start of
# another sequence (ESC, 8-bit introducers), so every scan stops there (linear time).
_STRING_STOP = "\\x07\\x1b\\x18\\x1a\\n\\r\\x90\\x98\\x9b-\\x9f"

# Terminal control sequences (ECMA-48), in the order they are tried at an ESC:
# * CSI ``ESC [ params intermediates final``, and a partial CSI (no final byte);
# * string sequences ``ESC ]`` (OSC), ``ESC P`` (DCS), ``ESC X`` (SOS), ``ESC ^`` (PM),
#   ``ESC _`` (APC): up to BEL or ST, or, unterminated, up to a line end, the next ESC
#   or ``OSC_UNTERMINATED_MAX`` characters;
# * nF escapes ``ESC <0x20-0x2f>+ <0x30-0x7e>`` (charset designations ``ESC ( B``,
#   ``ESC ) 0``, ``ESC * X``, ``ESC + X``, ``ESC # 8``…), and partial ones;
# * every other two-character escape ``ESC <0x30-0x7e>`` (``ESC 7``/``ESC 8``,
#   ``ESC =``/``ESC >``, ``ESC c``, ``ESC M``…);
# * the 8-bit forms: CSI ``\x9b…`` and the string introducers ``\x90 \x98 \x9d \x9e \x9f``.
# A lone ESC and every other C0/C1 control are removed afterwards (``_CONTROL_RE``).
_ANSI_RE = re.compile(
    r"\x1b\[[0-?]*[ -/]*[@-~]?"
    rf"|\x1b[\]PX^_][^{_STRING_STOP}]*(?:\x07|\x1b\\|\x9c)"
    rf"|\x1b[\]PX^_][^{_STRING_STOP}]{{0,{OSC_UNTERMINATED_MAX}}}"
    r"|\x1b[ -/]+[0-~]?"
    r"|\x1b[0-~]"
    r"|\x9b[0-?]*[ -/]*[@-~]?"
    rf"|[\x90\x98\x9d\x9e\x9f][^{_STRING_STOP}]*(?:\x07|\x1b\\|\x9c)"
    rf"|[\x90\x98\x9d\x9e\x9f][^{_STRING_STOP}]{{0,{OSC_UNTERMINATED_MAX}}}"
)
_SEQUENCE_START_RE = re.compile(r"[\x1b\x90\x98\x9b\x9d-\x9f]")
# C0 controls except \n and \t, DEL and C1 controls (after \r was normalised).
_CONTROL_RE = re.compile(r"[\x00-\x08\x0b-\x1f\x7f-\x9f]")
# A line holding a lone \r (a progress overwrite), after \r\n became \n.
_CR_LINE_RE = re.compile(r"[^\n\r]*\r[^\n]*")
_STRIP_PASSES = 8


def _final_segment(match: re.Match[str]) -> str:
    """A terminal shows the last write of a ``\\r``-overwritten line: keep the last
    non-empty segment (a trailing ``\\r`` with nothing after it overwrites nothing)."""
    for segment in reversed(match.group(0).split("\r")):
        if segment:
            return segment
    return ""


def strip_controls(text: str) -> str:
    """Shell text without terminal control sequences (Ruling 62h).

    1. Remove escape sequences (``_ANSI_RE``). Removing one can join an ESC left in
       front of it with the text after it into a new sequence (``ESC ESC[m (B``), so
       this repeats while one is left and something changed (at most
       ``_STRIP_PASSES`` passes; what is left is removed as plain controls in step 3).
    2. ``\\r\\n`` → ``\\n``; a line with a lone ``\\r`` keeps its final segment.
    3. Remove every remaining C0 control but ``\\n`` and ``\\t``, DEL and C1 controls.

    A secret with an escape right before or inside it is then contiguous again when
    the patterns run. Each pass is linear in the text length.
    """
    if not _CONTROL_RE.search(text):
        return text
    for _ in range(_STRIP_PASSES):
        if not _SEQUENCE_START_RE.search(text):
            break
        stripped = _ANSI_RE.sub("", text)
        if stripped == text:
            break
        text = stripped
    if "\r" in text:
        text = _CR_LINE_RE.sub(_final_segment, text.replace("\r\n", "\n"))
    return _CONTROL_RE.sub("", text)


def _mask(pattern: SecretPattern, match: re.Match[str]) -> str:
    whole = match.group(0)
    tag = f"[REDACTED:{pattern.name}]"
    if pattern.group == 0:
        return tag
    start, end = match.span(pattern.group)
    if start < 0:
        return whole
    offset = match.start()
    return whole[: start - offset] + tag + whole[end - offset:]


def _sub_at_finder_hits(pattern: SecretPattern, finder: re.Pattern[str], text: str) -> str:
    """``pattern.regex.sub(mask, text)``, trying the pattern only where ``finder`` matches.

    ``sub`` takes the leftmost match, continues from its end, and repeats.
    A match can only start at a finder hit, so trying hits in order finds the
    same matches. ``match(text, pos)`` sees the text before ``pos``, so ``\\b``
    behaves as in ``sub``.
    """
    regex = pattern.regex
    pieces: list[str] = []
    last = 0
    hit = finder.search(text)
    while hit is not None:
        start = hit.start()
        match = regex.match(text, start)
        if match is None:
            hit = finder.search(text, start + 1)
            continue
        end = match.end()
        if end == start:  # pragma: no cover - no accelerated pattern matches empty text
            return regex.sub(partial(_mask, pattern), text)  # sub's empty-match rules
        pieces.append(text[last:start])
        pieces.append(_mask(pattern, match))
        last = end
        hit = finder.search(text, end)
    if not pieces:
        return text
    pieces.append(text[last:])
    return "".join(pieces)


def redact(text: str) -> str:
    """Strip terminal control sequences (``strip_controls``), then mask every known
    secret pattern."""
    text = strip_controls(text)
    for pattern in PATTERNS:
        if pattern.finder is not None:
            text = _sub_at_finder_hits(pattern, pattern.finder, text)
        elif pattern.required is not None and not pattern.required.search(text):
            continue  # no match is possible
        else:
            text = pattern.regex.sub(partial(_mask, pattern), text)
    return text
