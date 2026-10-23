"""Secret masking for shell output.

Patterns live in ``tests/fixtures/shell/secrets.json`` so the Swift side can
bundle the same list. Each entry is ``{"name", "regex", "examples", ["group"]}``;
the match (or only capture ``group`` when given) is replaced with
``[REDACTED:<name>]``. Patterns are applied in file order, so more specific
ones come first. The regexes avoid Python-only syntax (named groups,
lookbehind) to stay portable to NSRegularExpression.

Terminal escape sequences (ANSI CSI/OSC colour and title codes) are stripped
before matching, because a colour code inside a value splits it into pieces no
pattern matches; the returned text is the stripped, redacted text. The Swift
side must strip the same sequences (``_ANSI_RE``) before applying the list.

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

# CSI (ESC [ … final), OSC (ESC ] … BEL or ESC \\) and two-character escapes.
_ANSI_RE = re.compile(
    r"\x1b\[[0-?]*[ -/]*[@-~]"  # CSI, e.g. colours
    r"|\x1b\][^\x07\x1b]*(?:\x07|\x1b\\)?"  # OSC, e.g. window title
    r"|\x1b[@-Z\\^_]"  # other two-character escapes
)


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
    """Strip terminal escape sequences, then mask every known secret pattern."""
    if "\x1b" in text:  # every escape sequence starts with ESC
        text = _ANSI_RE.sub("", text)
    for pattern in PATTERNS:
        if pattern.finder is not None:
            text = _sub_at_finder_hits(pattern, pattern.finder, text)
        elif pattern.required is not None and not pattern.required.search(text):
            continue  # no match is possible
        else:
            text = pattern.regex.sub(partial(_mask, pattern), text)
    return text
