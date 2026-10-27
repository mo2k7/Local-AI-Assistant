"""`search_past_chats`: the agent checks relevant past chats for context (Projects, Session 4).

The scope is the caller's, never the model's: a run's workspace (its project, or general),
else its chat's signed project, else general. A project's chats search only that project's
chats; normal chats search only normal chats. Results are past chat text (agent and owner
words), so they are untrusted like any tool output. The audit records no query text.
"""

from __future__ import annotations

import json
from collections.abc import Callable, Mapping
from functools import lru_cache
from pathlib import Path
from typing import Any

import jsonschema

from agent_host.contracts.types.errors import AgentError, ErrorCode
from agent_host.contracts.types.projects import GENERAL_SCOPE, MemoryScope, scope_for_workspace
from agent_host.contracts.types.result import Failure, Result, Success
from agent_host.observability import get_request_context

MAX_QUERY_CHARS = 500
MAX_RESULTS = 8
DEFAULT_RESULTS = 5

# request id -> (workspace_id, lead chat session id or None) for a live run, else None
RunLookup = Callable[[str], "tuple[str, str | None] | None"]
SessionLookup = Callable[[str], "str | None"]


_SCHEMA_PATH = Path(__file__).resolve().parents[4] / "schemas" / "search_past_chats.json"


@lru_cache(maxsize=1)
def _validator() -> jsonschema.Draft7Validator:
    return jsonschema.Draft7Validator(json.loads(_SCHEMA_PATH.read_text(encoding="utf-8")))


class PastChatsPlugin:
    name = "search_past_chats"
    description = "Find relevant past chats in the current project (or among normal chats)."
    input_schema: dict[str, Any] = {}

    def __init__(self, *, memory: Any, run_for: RunLookup, session_for: SessionLookup) -> None:
        self._memory, self._run_for, self._session_for = memory, run_for, session_for

    def health_check(self) -> Result:
        return Success({"ok": True})

    def validate(self, arguments: Mapping[str, Any]) -> dict[str, Any]:
        """tools/executor.py's validation: exactly schemas/search_past_chats.json (no scope,
        project or session can be passed; the scope is always the caller's)."""
        errors = sorted(_validator().iter_errors(dict(arguments)), key=lambda e: list(e.path))
        if errors:
            raise ValueError(errors[0].message)
        return dict(arguments)

    def _caller(self) -> tuple[MemoryScope | None, str | None]:
        """The caller's scope, or None when it can't be resolved (then nothing is searched)."""
        request_id = str(get_request_context().get("request_id") or "")
        session_id = self._session_for(request_id) if request_id else None
        run = self._run_for(request_id) if request_id else None
        if run is not None:
            workspace_id, lead = run
            if lead:
                # A delegated agent searches its lead chat's (signed) project.
                if self._memory.get_session(lead) is None:
                    return None, session_id
                return self._memory.scope_of_session(lead), session_id
            try:
                return scope_for_workspace(workspace_id), session_id
            except ValueError:
                return None, session_id
        if session_id:
            return self._memory.scope_of_session(session_id), session_id
        return GENERAL_SCOPE, None

    def execute(self, arguments: Mapping[str, Any]) -> Result:
        unknown = set(arguments) - {"query", "limit"}
        query = arguments.get("query")
        limit = arguments.get("limit", DEFAULT_RESULTS)
        if unknown:
            return self._invalid("only query and limit are accepted (the scope is always this chat's)")
        if not isinstance(query, str) or not query.strip() or len(query) > MAX_QUERY_CHARS:
            return self._invalid(f"query must be 1-{MAX_QUERY_CHARS} characters")
        if type(limit) is not int or not 1 <= limit <= MAX_RESULTS:
            return self._invalid(f"limit must be 1-{MAX_RESULTS}")
        scope, session_id = self._caller()
        if scope is None:
            return Success({"ok": True, "scope": "none", "results": []})
        hits = self._memory.search_past_chats(scope=scope, query=query, exclude_session_id=session_id,
                                              limit=limit)
        return Success({
            "ok": True,
            "scope": scope.wire,
            "results": [{"session_id": hit["session_id"], "title": hit["title"], "snippet": hit["snippet"],
                         "last_activity": hit["last_activity"]} for hit in hits],
        })

    @staticmethod
    def _invalid(message: str) -> Result:
        return Failure(AgentError(code=ErrorCode.VALIDATION, source="search_past_chats", message=message))
