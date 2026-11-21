"""``task.list`` / ``task.receipt`` (Phase 2 R2; docs/redesign-protocol.md §15): the owner's
Task History, receipts and owner-initiated file reversals.

UI-only methods (D-21): never model tools (tests/regression/test_ui_only_methods_unreachable.py).
Only the Mac's own app reads them: receipts hold paths and commands. File reversals are audited before changing anything.
Every reply is an RPC reply (``client.send``), never through the outbox.
"""

from __future__ import annotations

import asyncio
import json
import logging
import re
from collections import Counter
from collections.abc import Awaitable, Callable, Mapping
from typing import Any, Final

from agent_host.contracts.ports.file_undo import FileUndoPort, UndoAttempt
from agent_host.contracts.ports.owner_auth import OwnerAuthClaim, OwnerAuthVerifier, owner_auth_error_reason
from agent_host.contracts.ports.receipt_store import ReceiptLoad
from agent_host.contracts.ports.receipt_retention import ReceiptRetentionPolicy
from agent_host.contracts.types.ipc_errors import ErrorReason, reason_error
from agent_host.contracts.types.ipc_messages import ResultMessage
from agent_host.contracts.types.receipts import FileOpEntry, ReceiptLimits, ReceiptRecord
from agent_host.contracts.types.task_context import is_task_id
from agent_host.core.services.receipt_rules import compute_outcome, event_counts, undo_unavailable_reason
from agent_host.core.services.receipt_wire import receipt_wire, summary_wire

Handler = Callable[[Any, Any], Awaitable[None]]
TASK_METHODS: Final = ("task.list", "task.receipt")
MAX_SESSION_ID_CHARS: Final = 128
_OP_ID = re.compile(r"op-[0-9a-f]{32}")
_log = logging.getLogger(__name__)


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
    def __init__(self, *, journal: Any, retention: ReceiptRetentionPolicy, clock: Any,
                 undo: FileUndoPort | None = None, audit_logger: Any = None,
                 owner_auth: OwnerAuthVerifier | None = None) -> None:
        self._journal, self._retention, self._clock = journal, retention, clock
        self._undo, self._audit, self._owner_auth = undo, audit_logger, owner_auth

    def handlers(self) -> dict[str, Handler]:
        handlers = {"task.list": self._wrap(self._list), "task.receipt": self._wrap(self._receipt)}
        if self._undo is not None:
            handlers["files.undo"] = self._wrap(self._files_undo, authenticate_undo=True)
        return handlers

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
        record = self._loaded(load)
        now = self._clock.wall_ms()
        verify = params.get("check_undo") and self._undo is not None and record.state == "finished"
        checks = {}
        if verify and self._undo is not None:
            specs = [(op.op_id, op.undo) for op in sorted(record.ops, key=lambda op: -op.seq)
                     if op.status == "done" and op.undo is not None
                     and undo_unavailable_reason(op, now_ms=now) is None]
            checks = await asyncio.to_thread(self._undo.quick_check_many, specs, now_ms=now,
                                             budget_s=ReceiptLimits.CHECK_UNDO_SECONDS)
        return receipt_wire(record, now_ms=now, saved=load.saved, include_undo=self._undo is not None,
                            checks=checks, checked_at_ms=now if verify else None)

    @staticmethod
    def _loaded(load: ReceiptLoad) -> ReceiptRecord:
        if load.state == "missing" or (load.state == "ok" and load.record is None):
            raise _Refused("not_found", "There's no receipt for this task.")
        if load.state != "ok" or load.record is None:
            raise _Refused("store_unavailable", "This receipt couldn't be read.")
        return load.record

    async def _files_undo(self, params: Mapping[str, Any]) -> dict[str, Any]:
        task_id, selection = params.get("task_id"), params.get("op_ids")
        if not isinstance(task_id, str) or not is_task_id(task_id):
            raise _Refused("invalid_params", "task_id must be task-<32 hex>")
        targets: list[str] | None = None
        if selection != "all":
            if (not isinstance(selection, list)
                    or not 1 <= len(selection) <= ReceiptLimits.FILES_UNDO_MAX_OPS
                    or any(not isinstance(key, str) or not _OP_ID.fullmatch(key) for key in selection)
                    or len(set(selection)) != len(selection)):
                raise _Refused("invalid_params", "Choose one or more unique receipt operations.")
            targets = selection

        lock = self._journal.undo_lock(task_id)
        if lock.locked():
            raise _Refused("busy", "This receipt already has an undo in progress.")
        async with lock:
            record = self._loaded(await self._journal.receipt_record(task_id))
            if record.state != "finished" or self._journal.has_active_writers(task_id):
                raise _Refused("busy", "This task is still running.")
            indexed = {op.op_id: op for op in record.ops}
            keys = (targets if targets is not None
                    else [key for key, op in indexed.items() if op.status == "done"])
            ordered = sorted(keys, key=lambda key: -indexed[key].seq if key in indexed else 0)
            try:
                self._audit.log_event("files_undo", {"phase": "requested", "task_id": task_id,
                                     "scope": "all" if targets is None else "ops",
                                     "op_count": len(ordered)})
            except Exception:
                raise _Refused("store_unavailable", "The undo couldn't be audited.") from None

            # A worker thread can finish a move after its client disconnects. Keep its lock
            # and journal the completed act, then stop before starting another operation.
            stop = asyncio.Event()
            work = asyncio.create_task(self._reverse(task_id, record, ordered, indexed, stop))
            try:
                return await asyncio.shield(work)
            except asyncio.CancelledError:
                stop.set()
                while not work.done():
                    try:
                        await asyncio.shield(work)
                    except asyncio.CancelledError:
                        continue
                work.result()
                raise

    async def _reverse(self, task_id: str, record: ReceiptRecord, ordered: list[str],
                       indexed: dict[str, FileOpEntry], stop: asyncio.Event) -> dict[str, Any]:
        results: list[dict[str, Any]] = []
        attempts: dict[str, UndoAttempt] = {}
        assert self._undo is not None
        for key in ordered:
            if stop.is_set():
                break
            op = indexed.get(key)
            row: dict[str, Any] = {"op_id": key}
            if op is None:
                row["status"] = "not_found"
            elif op.status != "done":
                row["status"] = "already_undone" if op.status == "undone" else "not_applicable"
            else:
                now = self._clock.wall_ms()
                reason = undo_unavailable_reason(op, now_ms=now)
                if reason is not None or op.undo is None:
                    attempt = UndoAttempt("cant_undo", reason=reason or "interrupted")
                else:
                    try:
                        attempt = await asyncio.to_thread(self._undo.undo, op.undo, now_ms=now,
                                                          task_id=task_id, op_id=key)
                    except Exception:
                        # Preserve earlier successful rows if an adapter fails unexpectedly.
                        _log.warning("File undo adapter failed")
                        attempt = UndoAttempt("failed", failure="io")
                attempts[key] = attempt
                row["status"] = attempt.outcome
                if attempt.reason:
                    row["reason"] = attempt.reason
                if attempt.failure:
                    row["error"] = attempt.failure
            results.append(row)
        now = self._clock.wall_ms()
        try:
            self._audit.log_event("files_undo", {
                "phase": "done", "task_id": task_id,
                "undone": sum(row["status"] == "undone" for row in results),
                "failed": sum(row["status"] == "failed" for row in results),
                "cant_undo": dict(Counter(row["reason"] for row in results if "reason" in row)),
            })
        except Exception:
            _log.warning("Couldn't audit the completed file undo")
        if attempts:
            record = self._loaded(await self._journal.apply_undo_results(
                task_id, attempts, actor="owner", now_ms=now))
        return {"task_id": task_id, "results": results, "outcome": compute_outcome(record, now_ms=now),
                "undone_at_ms": record.undone_at_ms,
                "counts": event_counts(record.counts, ops=record.ops, now_ms=now, include_undo=True)}

    def _verify_undo(self, params: Mapping[str, Any], client: Any) -> None:
        # P2-D17: the explicit Mac receipt action suffices. A-22 additionally requires a
        # verified signature once this installation has switched to signed owner auth.
        if self._owner_auth is None or self._owner_auth.mode == "asserted":
            return
        claim = OwnerAuthClaim.from_params(str(getattr(client, "address", "")), params)
        try:
            result = self._owner_auth.verify("files.undo", params, claim)
        except Exception:
            raise _Refused("owner_auth_invalid", "Couldn't verify the owner's signature.") from None
        if reason := owner_auth_error_reason(result):
            raise _Refused(reason, "Undo needs the owner's signature.")

    def _wrap(self, method: Callable[[Mapping[str, Any]], Awaitable[dict[str, Any]]], *,
              authenticate_undo: bool = False) -> Handler:
        async def handle(request: Any, client: Any) -> None:
            if not getattr(client, "is_local_owner", False):
                await client.send(reason_error(request.id, "not_owner",
                                               "Receipts are shown in the Mac app.").to_bytes())
                return
            params = request.params if isinstance(request.params, Mapping) else {}
            try:
                if authenticate_undo:
                    self._verify_undo(params, client)
                body = await method(params)
            except _Refused as refused:
                await client.send(reason_error(request.id, refused.reason, str(refused)).to_bytes())
                return
            await client.send(ResultMessage.create(
                request.id, json.dumps(body, ensure_ascii=False, allow_nan=False)).to_bytes())
        return handle
