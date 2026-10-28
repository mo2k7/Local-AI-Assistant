"""``task.list`` / ``task.receipt`` (Phase 2 R2; docs/redesign-protocol.md §15): the owner's
Task History and receipts.

UI-only methods (D-21): never model tools (tests/regression/test_ui_only_methods_unreachable.py).
Only the Mac's own app reads them: receipts hold paths and commands. Read-only, not audited.
Every reply is an RPC reply (``client.send``), never through the outbox.
"""

from __future__ import annotations

import json
from collections.abc import Awaitable, Callable, Mapping
from typing import Any, Final

from agent_host.contracts.ports.receipt_retention import ReceiptRetentionPolicy
from agent_host.contracts.types.ipc_errors import ErrorReason, reason_error
from agent_host.contracts.types.ipc_messages import ResultMessage
from agent_host.contracts.types.receipts import ReceiptLimits
from agent_host.contracts.types.task_context import is_task_id
from agent_host.core.services.receipt_wire import receipt_wire, summary_wire

Handler = Callable[[Any, Any], Awaitable[None]]
TASK_METHODS: Final = ("task.list", "task.receipt")
MAX_SESSION_ID_CHARS: Final = 128


class _Refused(Exception):
    def __init__(self, reason: ErrorReason, message: str) -> None:
        super().__init__(message)
        self.reason: ErrorReason = reason


def _optional_int(params: Mapping[str, Any], key: str, *, low: int, high: int | None = None) -> int | None:
    value = params.get(key)
    if value is None:
        return None
    if isinstance(value, bool) or not isinstance(value, int) or value < low or (
            high is not None and value > high):
        bound = f"{low}-{high}" if high is not None else f"at least {low}"
        raise _Refused("invalid_params", f"{key} must be an integer {bound}")
    return value


class TaskUseCases:
    def __init__(self, *, journal: Any, retention: ReceiptRetentionPolicy, clock: Any) -> None:
        self._journal, self._retention, self._clock = journal, retention, clock

    def handlers(self) -> dict[str, Handler]:
        return {"task.list": self._wrap(self._list), "task.receipt": self._wrap(self._receipt)}

    async def _list(self, params: Mapping[str, Any]) -> dict[str, Any]:
        session_id = params.get("session_id")
        if session_id is not None and (not isinstance(session_id, str)
                                       or not 0 < len(session_id) <= MAX_SESSION_ID_CHARS):
            raise _Refused("invalid_params", "session_id must be 1-128 characters")
        before_ms = _optional_int(params, "before_ms", low=0)
        limit = _optional_int(params, "limit", low=1, high=ReceiptLimits.TASK_LIST_MAX)
        rows, next_before_ms = await self._journal.list_summaries(
            session_id=session_id, before_ms=before_ms,
            limit=ReceiptLimits.TASK_LIST_DEFAULT if limit is None else limit)
        state = self._journal.store_state
        return {"tasks": [summary_wire(row) for row in rows], "next_before_ms": next_before_ms,
                "retention": self._retention.current(),
                "store": state if state in ("ok", "damaged") else "unavailable"}

    async def _receipt(self, params: Mapping[str, Any]) -> dict[str, Any]:
        task_id = params.get("task_id")
        if not is_task_id(task_id):
            raise _Refused("invalid_params", "task_id must be task-<32 hex>")
        if not isinstance(params.get("check_undo", False), bool):
            raise _Refused("invalid_params", "check_undo must be true or false")
        load = await self._journal.receipt_record(task_id)
        if load.state == "missing" or (load.state == "ok" and load.record is None):
            raise _Refused("not_found", "There's no receipt for this task.")
        if load.state != "ok":
            raise _Refused("store_unavailable", "This receipt couldn't be read.")
        # check_undo is ignored until files.undo is on the wire (no undo objects yet).
        return receipt_wire(load.record, now_ms=self._clock.wall_ms(), saved=load.saved)

    @staticmethod
    def _wrap(method: Callable[[Mapping[str, Any]], Awaitable[dict[str, Any]]]) -> Handler:
        async def handle(request: Any, client: Any) -> None:
            if not getattr(client, "is_local_owner", False):
                await client.send(reason_error(request.id, "not_owner",
                                               "Receipts are shown in the Mac app.").to_bytes())
                return
            params = request.params if isinstance(request.params, Mapping) else {}
            try:
                body = await method(params)
            except _Refused as refused:
                await client.send(reason_error(request.id, refused.reason, str(refused)).to_bytes())
                return
            await client.send(ResultMessage.create(
                request.id, json.dumps(body, ensure_ascii=False, allow_nan=False)).to_bytes())
        return handle
