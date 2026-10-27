"""``usage.*`` (Session 6, docs/usage-protocol.md): the owner's usage page and chat totals.

UI-only methods: never model tools (tests/regression/test_ui_only_methods_unreachable.py).
Replies are counts and dollars only.
"""

from __future__ import annotations

import json
from collections.abc import Awaitable, Callable, Mapping
from typing import Any

from agent_host.contracts.types.ipc_errors import reason_error
from agent_host.contracts.types.ipc_messages import ResultMessage
from agent_host.core.services.usage_ledger import MAX_ID_CHARS, UsageLedger

Handler = Callable[[Any, Any], Awaitable[None]]
USAGE_METHODS = ("usage.summary", "usage.chat")


class UsageUseCases:
    def __init__(self, ledger: UsageLedger) -> None:
        self._ledger = ledger

    def handlers(self) -> dict[str, Handler]:
        return {"usage.summary": self._wrap(self._summary), "usage.chat": self._wrap(self._chat)}

    def _summary(self, params: Mapping[str, Any]) -> dict[str, Any]:
        period = params.get("period", "today")
        if period not in ("today", "month"):
            raise ValueError("period must be today or month")
        return self._ledger.summary(period)

    def _chat(self, params: Mapping[str, Any]) -> dict[str, Any]:
        session_id = params.get("session_id")
        if not isinstance(session_id, str) or not 0 < len(session_id) <= MAX_ID_CHARS:
            raise ValueError("session_id must be a non-empty string")
        return self._ledger.chat(session_id)

    @staticmethod
    def _wrap(method: Callable[[Mapping[str, Any]], dict[str, Any]]) -> Handler:
        async def handle(request: Any, client: Any) -> None:
            params = request.params if isinstance(request.params, Mapping) else {}
            try:
                body = method(params)
            except ValueError as exc:
                await client.send(reason_error(request.id, "invalid_params",
                                               str(exc)[:200]).to_bytes())
                return
            await client.send(ResultMessage.create(request.id, json.dumps(body)).to_bytes())
        return handle
