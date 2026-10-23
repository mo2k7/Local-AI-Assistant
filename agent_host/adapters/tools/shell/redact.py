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
"""

from __future__ import annotations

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


def redact(text: str) -> str:
    """Strip terminal escape sequences, then mask every known secret pattern."""
    text = _ANSI_RE.sub("", text)
    for pattern in PATTERNS:
        text = pattern.regex.sub(partial(_mask, pattern), text)
    return text
