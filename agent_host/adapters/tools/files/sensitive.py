"""Ruling 81b: which `files read` paths get the shell's sensitive-read card.

One table with the shell: its sensitive-read names (``~/.ssh``, keychains, ``.env*``
except templates, credential stores, ``id_*`` keys, …, from
``classifier._SENSITIVE_TEXT_RE``) and its Ruling 50 ``.pem`` rule (a ``.pem`` is
sensitive unless it holds only certificates). On top of that, the tier upgrade that
``schemas/files.json`` declares (``security.upgrade_when.path_patterns.sensitive``),
which only the iOS TierResolver applied until now.
"""

from __future__ import annotations

import json
import re
from functools import lru_cache
from pathlib import Path

from agent_host.adapters.tools.shell.classifier import (
    _PEM_NAME_RE,
    _pem_is_public_only,
    _read_bounded,
    _sensitive_text,
)

_SCHEMA = Path(__file__).parents[4] / "schemas" / "files.json"


@lru_cache(maxsize=1)
def _schema_patterns() -> tuple[re.Pattern[str], ...]:
    try:
        security = json.loads(_SCHEMA.read_text())["security"]
        patterns = security["upgrade_when"]["path_patterns"]["sensitive"]
    except (OSError, ValueError, KeyError, TypeError):
        return ()
    return tuple(re.compile(str(pattern), re.IGNORECASE) for pattern in patterns)


def _tilde_form(path: Path, home: Path) -> str:
    """``~/rest`` for a path in home (the schema's spelling), else the path itself."""
    text, base = str(path), str(home).rstrip("/")
    if text.casefold().startswith(base.casefold() + "/"):
        return "~" + text[len(base):]
    return text


def sensitive_name(path: Path | str) -> bool:
    """The shell's sensitive-read names only (no file content read)."""
    return _sensitive_text(str(path))


def normalize_member_name(name: object) -> str | None:
    """Ruling 81b (third addendum): an archive entry's name the way it names a file:
    ``\\`` becomes ``/``, leading ``./`` and ``/`` are stripped. None (fail closed) for
    a name that isn't text, is empty, has a control or other non-printable character,
    or has leading or trailing whitespace on the whole or on any component."""
    if not isinstance(name, str) or not name or not name.isprintable():
        return None
    text = name.replace("\\", "/")
    while True:
        if text.startswith("./"):
            text = text[2:]
        elif text.startswith("/"):
            text = text[1:]
        else:
            break
    parts = text.split("/")
    if not text or any(part != part.strip() for part in parts):
        return None
    return text


def sensitive_member_name(member: object) -> bool:
    """Ruling 81b (second and third addenda): ``sensitive_read``'s rules applied to an
    archive entry's normalized name (``normalize_member_name``; unclassifiable fails
    closed): the sensitive names (dot-folders, credential stores, ``.env*`` but not
    templates, keys), every ``.pem`` (its content isn't read here), and the schema's
    tier-upgrade patterns, matched as written and as if the archive held a home folder
    (``~/<member>``). The whole path and every component are checked. Callers pass
    the name of the entry the reader actually resolved, never the raw request."""
    text = normalize_member_name(member)
    if text is None:
        return True
    spellings = (text, "~/" + text)
    for candidate in (text, *text.split("/")):
        if _sensitive_text(candidate) or _PEM_NAME_RE.search(candidate):
            return True
    return any(pattern.search(item) for pattern in _schema_patterns() for item in spellings)


def sensitive_read(path: Path, home: Path) -> bool:
    """Reading ``path`` (resolved) needs the owner's card."""
    text = str(path)
    if _sensitive_text(text):
        return True
    if _PEM_NAME_RE.search(text):
        data = _read_bounded(text)
        if data is None or not _pem_is_public_only(data):
            return True
    shown = _tilde_form(path, home)
    return any(pattern.search(shown) for pattern in _schema_patterns())
