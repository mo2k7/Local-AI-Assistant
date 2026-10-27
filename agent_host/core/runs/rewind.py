"""What a rewind can undo: read from the run's own conversation (core: no SDK imports).

Every direct ``files`` change the run made answers the model with an ``undo_token``; an
approved plan is undone by its ``plan_id`` through the files engine's owner-side undo (each
op re-checked, nothing replaced, Trash never a hard delete). Both are undone newest first,
in the order the run made them. A shell command has neither: rewind can't undo it and says
so.
"""

from __future__ import annotations

from collections.abc import Iterator, Sequence
from typing import Any, Final

_MAX_DEPTH: Final = 6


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


def proposed_plans_after(history: Sequence[Any], start: int) -> list[str]:
    """Plans the run proposed after ``history[:start]``, oldest first. An approved apply ends
    the prompt's turn without a function response, so the proposal is what history keeps;
    the files engine's ledger knows which of them were applied, and by which prompt."""
    found: list[str] = []
    for part in _parts(history, start):
        response = getattr(part, "function_response", None)
        if response is None or getattr(response, "name", "") != "files":
            continue
        payload = getattr(response, "response", None) or {}
        output = payload.get("output") if isinstance(payload, dict) else None
        plan_id = (output or {}).get("plan_id") if isinstance(output, dict) else None
        if isinstance(plan_id, str) and plan_id and plan_id not in found:
            found.append(plan_id)
    return found


def changes_not_undoable(history: Sequence[Any], start: int) -> int:
    """Shell commands after ``start``: they may have changed files with no undo."""
    count = 0
    for part in _parts(history, start):
        function_call = getattr(part, "function_call", None)
        if function_call is not None and getattr(function_call, "name", "") == "shell":
            count += 1
    return count
