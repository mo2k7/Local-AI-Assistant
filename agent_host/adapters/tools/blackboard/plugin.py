"""`blackboard`: the agents of one workspace share findings on one notes page.

The workspace is the calling run's (chats use "general"); the model can't choose it. The
page is data the agents wrote, so it is untrusted text like any tool output.
"""

from __future__ import annotations

import time
from collections.abc import Callable, Mapping
from typing import Any

from agent_host.contracts.ports.blackboard import BlackboardStore
from agent_host.contracts.types.errors import AgentError, ErrorCode
from agent_host.contracts.types.result import Failure, Result, Success
from agent_host.observability import get_request_context

GENERAL_WORKSPACE = "general"
MAX_ENTRY_CHARS = 4000
_TITLE_CHARS = 60

# request id -> (workspace_id, run task) for a live run, else None
RunLookup = Callable[[str], "tuple[str, str] | None"]


class BlackboardPlugin:
    name = "blackboard"
    description = "Read or post to the current workspace's shared notes page."
    input_schema: dict[str, Any] = {}

    def __init__(self, *, store: BlackboardStore, run_for: RunLookup,
                 clock: Callable[[], str] = lambda: time.strftime("%H:%M")) -> None:
        self._store, self._run_for, self._clock = store, run_for, clock

    def health_check(self) -> Result:
        return Success({"ok": True})

    def execute(self, arguments: Mapping[str, Any]) -> Result:
        request_id = str(get_request_context().get("request_id") or "")
        run = self._run_for(request_id) if request_id else None
        workspace_id, task = run if run is not None else (GENERAL_WORKSPACE, "Chat")
        action = arguments.get("action")
        if action == "read":
            return Success({"ok": True, "workspace_id": workspace_id,
                            "text": self._store.read(workspace_id)})
        if action == "post":
            note = arguments.get("text")
            if not isinstance(note, str) or not note.strip() or len(note) > MAX_ENTRY_CHARS:
                return Failure(AgentError(code=ErrorCode.VALIDATION, source="blackboard",
                                          message=f"text must be 1-{MAX_ENTRY_CHARS} characters"))
            title = " ".join(task.split())[:_TITLE_CHARS]
            size = self._store.append(workspace_id,
                                      f"## {title} · {self._clock()}\n{note.strip()}\n\n")
            return Success({"ok": True, "workspace_id": workspace_id, "chars": size})
        return Failure(AgentError(code=ErrorCode.VALIDATION, source="blackboard",
                                  message="action must be read or post"))
