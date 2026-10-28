"""Self-explaining timeouts for the real-server test harnesses.

When a harness wait runs out, the error names what was still pending (each task's coroutine and
where it waits) and the request's own replies, so a timeout under load explains itself instead
of needing a rerun with extra logging (2026-10-27: two "did not complete" timeouts were an error
reply and a startup race, found only by dumping every task).
"""

from __future__ import annotations

import asyncio
from collections.abc import Iterable, Mapping
from typing import Any


def stuck_tasks(limit: int = 12) -> str:
    """The pending tasks other than the caller, as ``coroutine @ file:line``, sorted."""
    try:
        current, tasks = asyncio.current_task(), asyncio.all_tasks()
    except RuntimeError:  # called outside a running loop
        return "no event loop"
    lines = []
    for task in tasks:
        if task is current or task.done():
            continue
        coro = task.get_coro()
        name = getattr(coro, "__qualname__", type(coro).__name__)
        frames = task.get_stack(limit=1)
        where = (f"{frames[-1].f_code.co_filename.rsplit('/', 1)[-1]}:{frames[-1].f_lineno}"
                 if frames else "not started")
        lines.append(f"{name} @ {where}")
    lines.sort()
    shown, more = lines[:limit], len(lines) - limit
    return "; ".join(shown) + (f"; +{more} more" if more > 0 else "") if lines else "none"


def replies_for(sent: Iterable[Mapping[str, Any]], request_id: str) -> str:
    """What the request got back: each reply's type, with an error's message."""
    replies = []
    for message in sent:
        if message.get("id") != request_id:
            continue
        kind = str(message.get("type"))
        if kind == "error":
            error = message.get("error") or {}
            kind += f" {str(error.get('message', ''))[:200]!r}"
        elif kind == "status":
            kind += f" {message.get('status')}"
        replies.append(kind)
    return ", ".join(replies) or "nothing"


def explain(what: str, *, sent: Iterable[Mapping[str, Any]] | None = None,
            request_id: str | None = None) -> str:
    """The timeout message: what was awaited, the request's replies, the pending tasks."""
    replies = (f"; replies: {replies_for(sent, request_id)}"
               if sent is not None and request_id is not None else "")
    return f"timed out waiting for {what}{replies}; pending: {stuck_tasks()}"
