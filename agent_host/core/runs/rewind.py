"""What a rewind can undo: read from the run's own conversation (core: no SDK imports).

Every ``files`` change the run made answers the model with an ``undo_token``; undoing those
newest first, through the files tool's own ``undo`` (same engine, run-time re-checks, Trash
never a hard delete), is how a rewind restores files. A shell command or an approved plan
has no such token: rewind can't undo it and says so.
"""

from __future__ import annotations

from collections.abc import Iterator, Sequence
from typing import Any, Final

_MAX_DEPTH: Final = 6
_CHANGING_FILE_ACTIONS: Final = frozenset({"apply"})


def _tokens(value: Any, depth: int = 0) -> Iterator[str]:
    if depth > _MAX_DEPTH:
        return
    if isinstance(value, dict):
        token = value.get("undo_token")
        if isinstance(token, str) and token:
            yield token
        for key, child in value.items():
            if key != "undo_token":
                yield from _tokens(child, depth + 1)
    elif isinstance(value, (list, tuple)):
        for child in value:
            yield from _tokens(child, depth + 1)


def _parts(history: Sequence[Any], start: int) -> Iterator[Any]:
    for content in history[start:]:
        yield from getattr(content, "parts", None) or ()


def undo_tokens_after(history: Sequence[Any], start: int) -> list[str]:
    """``undo_token``s of ``files`` responses after ``history[:start]``, newest first."""
    found: list[str] = []
    for part in _parts(history, start):
        response = getattr(part, "function_response", None)
        if response is not None and getattr(response, "name", "") == "files":
            found.extend(_tokens(getattr(response, "response", None)))
    return list(reversed(found))


def changes_not_undoable(history: Sequence[Any], start: int) -> int:
    """Steps after ``start`` that may have changed files without an undo token."""
    count = 0
    for part in _parts(history, start):
        function_call = getattr(part, "function_call", None)
        if function_call is None:
            continue
        name, args = getattr(function_call, "name", ""), getattr(function_call, "args", None) or {}
        if name == "shell" or (name == "files" and args.get("action") in _CHANGING_FILE_ACTIONS):
            count += 1
    return count
