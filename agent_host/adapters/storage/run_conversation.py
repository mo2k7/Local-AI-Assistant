"""A run's task, answer and steps, read back from its own prompts in the encrypted
conversation store (Session 3, item 1).

A run's prompts are its request ids (``<run id>``, ``<run id>.2``, …); a session can also hold
other runs' and the chat's prompts, so every read is filtered to those ids. Reads are capped:
the session's last 200 messages and 200 progress events, an answer of at most 64,000 characters.
"""

from __future__ import annotations

import re
from typing import Any, Final

from agent_host.contracts.ports.run_archive import RunConversation
from agent_host.contracts.types.errors import AdapterError
from agent_host.contracts.types.runs import RunId, run_id_of
from agent_host.response_sanitizer import looks_like_json_payload, sanitize_user_visible_response

MAX_MESSAGES: Final = 200
MAX_PROGRESS: Final = 200
MAX_ANSWER_CHARS: Final = 64_000
MAX_STEPS: Final = 200
_TOOL_LINE: Final = re.compile(r"^([A-Za-z_][A-Za-z0-9_]{0,63}):\s")
_SOURCE: Final = "run_conversation"


class StoreRunConversation:
    """``store`` is the memory store (``list_messages``, ``list_progress``)."""

    def __init__(self, store: Any) -> None:
        self._store = store

    def read(self, session_id: str, run_id: RunId) -> RunConversation | None:
        try:
            messages = self._store.list_messages(session_id, limit=MAX_MESSAGES)
            progress = self._store.list_progress(session_id, limit=MAX_PROGRESS)
        except Exception as exc:          # sqlite, decryption or an unknown session
            raise AdapterError("the run's conversation can't be read", source=_SOURCE,
                               cause=exc) from exc

        def own(request_id: object) -> bool:
            return run_id_of(request_id) == run_id

        mine = [m for m in messages if own((getattr(m, "meta", None) or {}).get("request_id"))]
        if not mine:
            return None
        task = next((str(m.content) for m in mine if m.role == "user"), "").strip()
        answers = [str(m.content) for m in mine if m.role == "assistant"]
        answer = answers[-1] if answers else ""
        if looks_like_json_payload(answer):
            answer = sanitize_user_visible_response(answer)
        answer = answer.strip()
        steps: list[str] = []
        for event in progress:
            if not own(event.get("request_id")) or not str(event.get("event_id", "")).startswith(
                    "tool:"):
                continue
            for line in str(event.get("content", "")).splitlines():
                if (match := _TOOL_LINE.match(line)) and len(steps) < MAX_STEPS:
                    steps.append(match.group(1))
        return RunConversation(task=task, answer=answer[:MAX_ANSWER_CHARS],
                               answer_truncated=len(answer) > MAX_ANSWER_CHARS,
                               steps=tuple(steps))
