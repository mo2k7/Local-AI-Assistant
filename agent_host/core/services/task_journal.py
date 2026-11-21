"""Request identity and bounded host-fact journal, independent of transport and tools.

Not advertised until lifecycle wiring and every source recorder have been integrated.
"""
from __future__ import annotations

import asyncio
import logging
import threading
from collections.abc import Callable, Coroutine, Iterable, Mapping, Sequence
from contextlib import contextmanager
from dataclasses import dataclass, field, replace
from pathlib import PurePath
from typing import Any, Iterator, Literal, TypeVar, cast
from weakref import WeakKeyDictionary, WeakValueDictionary

from agent_host.contracts.ports.clock import Clock
from agent_host.contracts.ports.file_undo import UndoAttempt
from agent_host.contracts.ports.receipt_retention import ReceiptRetentionPolicy
from agent_host.contracts.ports.receipt_store import ReceiptLoad, ReceiptStore
from agent_host.contracts.types.approval import ApprovalOutcome, ApprovalRequest
from agent_host.contracts.types.errors import AdapterError
from agent_host.contracts.types.receipts import (
    PERMANENT_UNDO_REASONS, RETENTION_DAYS, UNDO_WINDOW_MS, ApprovalEntry, CommandEntry, CommandUpdate,
    CreatedEntry, FileOpEntry, ProblemCode, ProblemEntry, ReceiptLimits, ReceiptRecord,
    TaskCounts, TaskEnding, TaskSummary, TerminalError, UndoActor, UndoRefusal, UndoSpec, new_op_id,
    new_problem_id,
)
from agent_host.contracts.types.task_context import (
    TaskContext, TaskOrigin, current_task, new_task_id,
)
from agent_host.core.services.receipt_rules import (
    apply_op_to_counts, compute_outcome, event_counts, sanitize_display, summary,
    title_from_prompt, undo_unavailable_reason, wire_op_status,
)

_log = logging.getLogger(__name__)
# Byte admission keeps pathological paths/command rows from growing past a sealed file's cap.
_ENTRY_BYTES = 8 * 1024 * 1024
_DISCOVERY_BATCH_SIZE = 64
_Result = TypeVar("_Result")


# The only fields each `task` event may carry (the outbox is plaintext: never display text).
TASK_EVENT_FIELDS: dict[str, frozenset[str]] = {
    'started': frozenset({'parent_task_id', 'plan_id', 'request_id', 'session_id', 'origin',
                          'mode', 'deep_think', 'started_at_ms'}),
    'updated': frozenset({'counts', 'amended'}),
    'finished': frozenset({'outcome', 'ending', 'counts', 'ended_at_ms', 'stopped_at_step',
                           'problem_codes', 'saved', 'usage'}),
}


@dataclass
class _LiveTask:
    record: ReceiptRecord
    client: Any
    send_lock: asyncio.Lock = field(default_factory=asyncio.Lock)
    seq: int = 0
    step: int = 0
    writers: int = 0
    announced: bool = False
    finished_event: bool = False
    finishing: bool = False
    stop: str | None = None
    dirty: int = 1
    dirty_at: int = 0
    flush_now: bool = True
    amended: bool = False
    saved: bool = False
    version: int = 0
    entry_bytes: int = 0
    folders: set[str] = field(default_factory=set)
    last_counts: dict[str, int] | None = None
    from_disk: bool = False


class TaskJournal:
    def __init__(self, *, ipc_bridge: Any, clock: Clock, audit_logger: Any,
                 store: ReceiptStore | None, retention: ReceiptRetentionPolicy,
                 oplog_position: Callable[[], int] | None = None,
                 oplog_reader: Callable[[int, int], Iterable[Mapping[str, object]]] | None = None,
                 undo_reporting: bool = False) -> None:
        self._bridge, self._clock, self._audit = ipc_bridge, clock, audit_logger
        self._store, self._retention = store, retention
        self._position, self._reader = oplog_position, oplog_reader
        self._undo_reporting = undo_reporting
        self._lock = threading.RLock()
        self._write_lock = asyncio.Lock()
        self._live: dict[str, _LiveTask] = {}
        self._undo_locks: WeakValueDictionary[str, asyncio.Lock] = WeakValueDictionary()
        self._undo_origins: WeakKeyDictionary[asyncio.Lock, ReceiptRecord] = WeakKeyDictionary()
        # Direct-action tokens can outlive the live receipt cache. The next flush merges
        # their host facts into the sealed origin receipt, through the usual write lane.
        self._pending_marks: dict[str, dict[str, tuple[UndoActor, int, str | None]]] = {}
        self._retry_marks_at: dict[str, int] = {}
        self._summary_validity: dict[str, tuple[int | None, int | None]] = {}
        self._index: dict[str, TaskSummary] = {}
        self._by_request: dict[str, str] = {}
        self._parents: dict[str, tuple[str, str, int]] = {}
        self._state: Literal['loading', 'ok', 'damaged', 'unavailable'] = 'unavailable'
        self._loop: asyncio.AbstractEventLoop | None = None
        self._wake = asyncio.Event()
        self._ready = asyncio.Event()
        self._jobs: list[asyncio.Task[None]] = []
        self._unsupported_index = False
        self._damaged_files: set[str] = set()

    @property
    def retention(self) -> ReceiptRetentionPolicy:
        return self._retention

    @property
    def store_state(self) -> Literal['loading', 'ok', 'damaged', 'unavailable']:
        return self._state

    async def start(self) -> None:
        self._loop = asyncio.get_running_loop()
        self._state = 'loading' if self._store else 'unavailable'
        self._jobs = [asyncio.create_task(self._startup()), asyncio.create_task(self._pump()),
                      asyncio.create_task(self._purge_loop())]

    async def wait_ready(self) -> None:
        await self._ready.wait()

    async def _settled(self, operation: Coroutine[Any, Any, _Result]) -> _Result:
        """Own a complete persistence transaction until its physical worker has settled.

        Cancelling a to_thread await does not stop its worker. Defer even repeated caller
        cancellation instead of releasing the write lane while that worker can still land.
        The event loop stays free; only the cancelled persistence caller waits longer.
        """
        pending = asyncio.create_task(operation)
        cancelled = False
        while not pending.done():
            try:
                await asyncio.shield(pending)
            except asyncio.CancelledError:
                if pending.cancelled():
                    raise
                cancelled = True
        result = pending.result()
        if cancelled:
            raise asyncio.CancelledError
        return result

    async def _startup(self) -> None:
        try:
            await self._settled(self._initialize())
        finally:
            self._ready.set()

    async def _initialize(self) -> None:
        async with self._write_lock:
            try:
                if self._store:
                    index = await asyncio.to_thread(self._store.load_index)
                    self._unsupported_index = index.state == 'unsupported'
                    self._state = 'damaged' if index.state in ('damaged', 'unsupported') else 'ok'
                    await self._discover_files()
                    if index.state in ('damaged', 'unsupported'):
                        await self._audit_event('receipt_store_damaged',
                                                {'file': 'index', 'state': index.state})
                    # Apply capacity/retention before persisting an index; capacity never
                    # acts as a filename scan limit.
                    await self._purge_locked()
                    await self._save_index()
            except Exception:
                self._state = 'unavailable'
                _log.warning('Receipt startup unavailable')

    async def _discover_files(self) -> None:
        if self._store is None:
            return
        ids = await asyncio.to_thread(self._store.stored_task_ids)
        rows: dict[str, TaskSummary] = {}
        damaged = set()
        for offset in range(0, len(ids), _DISCOVERY_BATCH_SIZE):
            # Only one decrypted record is retained at a time. A batch is a scheduling
            # boundary, not a list of up to 64 sixteen-megabyte decrypted documents.
            for task_id in ids[offset:offset + _DISCOVERY_BATCH_SIZE]:
                loaded = await asyncio.to_thread(self._store.load, task_id)
                if loaded.state != 'ok' or loaded.record is None:
                    if loaded.state == 'damaged':
                        damaged.add(task_id)
                    continue  # Future schemas remain opaque and are never purge candidates.
                record = loaded.record
                if record.state == 'running':
                    before = record.counts.performed
                    record = await asyncio.to_thread(self._recover, record)
                    await asyncio.to_thread(self._store.save, record)
                    await self._audit_event('task_recovered', {'task_id': task_id,
                        'recovered_ops': record.counts.performed - before})
                rows[task_id] = self._index_summary(record)
            await asyncio.sleep(0)
        with self._lock:
            # Discovery reconciles missing files too. A current live task wins over disk.
            self._index = rows
            self._damaged_files = damaged

    def _recover(self, record: ReceiptRecord) -> ReceiptRecord:
        # Runs on a worker. Recovery records only journaled host mutations and never mints
        # fingerprints: the owner may already have edited an item since the crash.
        ops, counts, dropped = list(record.ops), record.counts, record.ops_dropped
        keys: set[tuple[object, ...]] = {(op.plan_id, op.plan_index, 'cleanup' if op.cause == 'overwrite' else 'op')
                if op.plan_id else ('direct', op.direct_action, op.destination) for op in ops}
        used_bytes = sum(len(repr(op).encode('utf-8')) for op in ops)
        if self._reader is not None and record.oplog_offset is not None:
            for event in self._reader(record.oplog_offset, 64 * 1024 * 1024):
                phase, action = event.get('phase'), event.get('op')
                if (event.get('task_id') != record.task_id or phase not in
                        ('after_mutation', 'after_overwrite_cleanup') or action in
                        ('undo', 'undo_move') or 'undo_of_task_id' in event):
                    continue
                cleanup = phase == 'after_overwrite_cleanup'
                kinds = {'move': 'move', 'rename': 'rename', 'copy': 'copy',
                         'delete': 'trash', 'create_folder': 'create'}
                if not isinstance(action, str) or action not in kinds:
                    continue
                plan = event.get('plan_id')
                if plan is not None and not isinstance(plan, str):
                    continue
                index = event.get('index')
                if index is not None and (type(index) is not int or index < 0):
                    continue
                key = (plan, index, 'cleanup' if cleanup else 'op') if plan else (
                    'direct', action, event.get('dest') or event.get('path')
                    or event.get('trashed_to'))
                if key in keys:
                    continue
                keys.add(key)
                source = event.get('path') if cleanup else event.get('src') or event.get('path')
                destination = (event.get('trashed_to') if cleanup or action == 'delete'
                               else event.get('dest') or event.get('path'))
                if not isinstance(source, str) or not isinstance(destination, str):
                    continue
                at = event.get('at_ms', record.last_write_ms)
                if type(at) is not int or at < 0:
                    at = record.last_write_ms
                kind = 'trash' if cleanup else kinds[action]
                undo = UndoSpec('put_back' if kind == 'trash' else 'to_trash'
                                if kind in ('copy', 'create') else 'move_back',
                                destination, None if kind in ('copy', 'create') else source,
                                None, at + UNDO_WINDOW_MS, 'interrupted')
                entry = FileOpEntry(new_op_id(), len(ops) + 1,
                                    cast(Literal['move', 'rename', 'copy', 'trash', 'create'], kind),
                                    source, destination,
                                    'done', at, 0, cause='overwrite' if cleanup else 'op',
                                    plan_id=plan, plan_index=index,
                                    direct_action=None if plan else action, undo=undo)
                counts = apply_op_to_counts(counts, entry, new=True)
                size = len(repr(entry).encode('utf-8'))
                if len(ops) < ReceiptLimits.MAX_OPS_RECORDED and used_bytes + size <= _ENTRY_BYTES:
                    ops.append(entry)
                    used_bytes += size
                else:
                    dropped += 1
        commands = tuple(replace(c, status='stopped', note='The agent stopped while it ran')
                         if c.status == 'running' else c for c in record.commands)
        problem = ProblemEntry(new_problem_id(), 'interrupted', 0, 1)
        return replace(record, state='finished', ending='interrupted', ops=tuple(ops),
                       ops_dropped=dropped, ended_at_ms=record.last_write_ms, commands=commands,
                       problems=(problem, *record.problems)[:ReceiptLimits.MAX_PROBLEMS],
                       counts=replace(counts, problems=counts.problems + 1))

    def begin(self, *, request_id: str, session_id: str, client: Any, prompt: str,
              mode: str, deep_think: bool, origin: TaskOrigin = 'prompt') -> TaskContext:
        task_id, now = new_task_id(), self._clock.wall_ms()
        try:
            offset = self._position() if self._position else None
            record = ReceiptRecord(1, task_id, origin, None, (), request_id, session_id,
                                   title_from_prompt(prompt), cast(Literal['direct', 'plan', 'teacher'], mode), deep_think, 'running',
                                   'running', None, now, None, None, None, offset, now,
                                   (), 0, 0, (), 0, (), 0, (), 0, (), TaskCounts(), None)  # type: ignore[arg-type]
            with self._lock:
                self._live[task_id] = _LiveTask(record, client, dirty_at=self._clock.monotonic_ms())
                self._by_request[request_id] = task_id
            self._kick()
            return TaskContext(task_id, request_id, session_id, origin, now, self, self)
        except Exception:
            _log.warning('Task receipt could not begin')
            return TaskContext(task_id, request_id, session_id, origin, now)

    def _kick(self) -> None:
        if self._loop and not self._loop.is_closed():
            self._loop.call_soon_threadsafe(self._wake.set)

    def _change(self, task_id: str, change: Callable[[ReceiptRecord], ReceiptRecord],
                *, force: bool = False, entries: int = 1) -> None:
        try:
            with self._lock:
                live = self._live.get(task_id)
                if live is None:
                    return
                live.record = change(live.record)
                if not live.dirty:
                    live.dirty_at = self._clock.monotonic_ms()
                live.dirty += max(1, entries)
                live.version += 1
                live.flush_now |= force
                live.amended |= live.finished_event
            self._kick()
        except Exception:
            _log.warning('Receipt fact could not be recorded')

    def _admit(self, live: _LiveTask, entry: Any) -> bool:
        size = len(repr(entry).encode('utf-8'))
        if live.entry_bytes + size > _ENTRY_BYTES:
            return False
        live.entry_bytes += size
        return True

    def count_planned(self, task_id: str, count: int) -> None:
        self._change(task_id, lambda r: replace(r, counts=replace(
            r.counts, planned=r.counts.planned + max(0, count))))

    def count_failed_call(self, task_id: str) -> None:
        self._change(task_id, lambda r: replace(r, counts=replace(
            r.counts, failed_calls=r.counts.failed_calls + 1)))

    def reserve_undo_slot(self, task_id: str) -> bool:
        with self._lock:
            live = self._live.get(task_id)
            if live is None or live.record.undo_records >= ReceiptLimits.MAX_UNDO_RECORDS:
                return False
            self._change(task_id, lambda r: replace(r, undo_records=r.undo_records + 1))
            return True

    def record_file_ops(self, task_id: str, entries: Sequence[FileOpEntry]) -> None:
        def update(r: ReceiptRecord) -> ReceiptRecord:
            live = self._live[task_id]
            ops, counts, dropped = list(r.ops), r.counts, r.ops_dropped
            for entry in entries:
                counts = apply_op_to_counts(counts, entry, new=True)
                if entry.kind == 'move' and entry.status == 'done':
                    live.folders.add(str(PurePath(entry.destination).parent))
                if len(ops) < ReceiptLimits.MAX_OPS_RECORDED and self._admit(live, entry):
                    ops.append(replace(entry, seq=len(ops) + 1))
                else:
                    dropped += 1
            return replace(r, ops=tuple(ops), ops_dropped=dropped,
                           counts=replace(counts, folders=len(live.folders)))
        self._change(task_id, update, entries=len(entries))

    def record_command(self, task_id: str, entry: CommandEntry) -> None:
        truncated = len(entry.command) > ReceiptLimits.MAX_COMMAND_CHARS
        entry = replace(entry, command=entry.command[:ReceiptLimits.MAX_COMMAND_CHARS],
                        command_truncated=entry.command_truncated or truncated)
        def update(r: ReceiptRecord) -> ReceiptRecord:
            if any(c.run_id == entry.run_id for c in r.commands):
                return r
            admitted = len(r.commands) < ReceiptLimits.MAX_COMMANDS and self._admit(
                self._live[task_id], entry)
            return replace(r, commands=(*r.commands, entry) if admitted else r.commands,
                           commands_dropped=r.commands_dropped + (not admitted),
                           counts=replace(r.counts, commands=r.counts.commands + 1,
                                          commands_failed=r.counts.commands_failed
                                          + (entry.status == 'fail')))
        self._change(task_id, update)

    def finish_command(self, task_id: str, run_id: str, update: CommandUpdate) -> None:
        def change(r: ReceiptRecord) -> ReceiptRecord:
            old = next((c for c in r.commands if c.run_id == run_id), None)
            if old is None:
                return r
            commands = tuple(replace(c, status=update.status, exit_code=update.exit_code,
                                     duration_ms=update.duration_ms, note=update.note,
                                     timed_out=update.timed_out) if c.run_id == run_id else c
                             for c in r.commands)
            return replace(r, commands=commands, counts=replace(r.counts,
                           commands_failed=r.counts.commands_failed
                           + (update.status == 'fail') - (old.status == 'fail')))
        self._change(task_id, change)

    def record_approval(self, task_id: str, entry: ApprovalEntry) -> None:
        entry = replace(entry, what=sanitize_display(entry.what, max_chars=120))
        def update(r: ReceiptRecord) -> ReceiptRecord:
            if any(a.approval_id == entry.approval_id for a in r.approvals):
                return r
            admitted = len(r.approvals) < ReceiptLimits.MAX_APPROVALS and self._admit(
                self._live[task_id], entry)
            return replace(r, approvals=(*r.approvals, entry) if admitted else r.approvals,
                           approvals_dropped=r.approvals_dropped + (not admitted),
                           counts=replace(r.counts, approvals=r.counts.approvals + 1,
                           approvals_denied=r.counts.approvals_denied
                           + (entry.decision in ('deny', 'timeout'))))
        self._change(task_id, update, force=True)

    def record_approval_outcome(self, outcome: ApprovalOutcome, request: ApprovalRequest) -> None:
        ctx = current_task()
        if ctx is None:
            return
        decision = ('timeout' if outcome.decision == 'timedOut' else outcome.effective)
        self.record_approval(ctx.task_id, ApprovalEntry(
            outcome.approval_id, outcome.tool, request.risk, request.title,
            cast(Literal['once', 'always', 'deny', 'timeout'], decision),
            outcome.decision in ('disconnected', 'undelivered'), outcome.owner_authenticated,
            outcome.via, outcome.at_ms, self.current_step(ctx.task_id)))

    def record_created(self, task_id: str, entry: CreatedEntry) -> None:
        entry = replace(entry, name=sanitize_display(entry.name, max_chars=120))
        def update(r: ReceiptRecord) -> ReceiptRecord:
            admitted = len(r.created) < ReceiptLimits.MAX_CREATED and self._admit(
                self._live[task_id], entry)
            return replace(r, created=(*r.created, entry) if admitted else r.created,
                           created_dropped=r.created_dropped + (not admitted),
                           counts=replace(r.counts, notes_created=r.counts.notes_created
                                          + (entry.kind == 'note')))
        self._change(task_id, update)

    def record_problem(self, task_id: str, code: ProblemCode, *, path: str | None = None,
                       count: int = 1) -> None:
        def update(r: ReceiptRecord) -> ReceiptRecord:
            for index, old in enumerate(r.problems):
                if old.code == code and old.step == self.current_step(task_id):
                    entries = list(r.problems)
                    entries[index] = replace(old, count=old.count + max(1, count))
                    return replace(r, problems=tuple(entries))
            entry = ProblemEntry(new_problem_id(), code, self.current_step(task_id),
                                 max(1, count), path)
            if len(r.problems) >= ReceiptLimits.MAX_PROBLEMS or not self._admit(
                    self._live[task_id], entry):
                return r
            return replace(r, problems=(*r.problems, entry),
                           counts=replace(r.counts, problems=r.counts.problems + 1))
        self._change(task_id, update)

    def undo_lock(self, task_id: str) -> asyncio.Lock:
        """Serialise owner actions on the event loop while a request holds the lock."""
        return self._undo_locks.setdefault(task_id, asyncio.Lock())

    def has_active_writers(self, task_id: str) -> bool:
        with self._lock:
            live = self._live.get(task_id)
            return bool(live and (live.writers or live.finishing))

    @staticmethod
    def _after_undo(record: ReceiptRecord, attempts: Mapping[str, UndoAttempt], *,
                    actor: UndoActor, now_ms: int, can_latch: bool = True) -> ReceiptRecord:
        updated_ops = []
        undone = record.counts.undone
        for op in record.ops:
            attempt = attempts.get(op.op_id)
            if op.status == 'done' and attempt is not None:
                if attempt.outcome == 'undone':
                    op = replace(op, status='undone', undone_at_ms=now_ms, undone_by=actor,
                                 trashed_to=attempt.trashed_to, refusal=None)
                    undone += 1
                elif (attempt.outcome == 'cant_undo' and attempt.reason is not None
                        and attempt.reason in PERMANENT_UNDO_REASONS and op.refusal is None):
                    op = replace(op, refusal=UndoRefusal(at_ms=now_ms, reason=attempt.reason))
            updated_ops.append(op)
        latched = record.undone_at_ms
        if (latched is None and can_latch and record.state == 'finished' and undone
                and not any(wire_op_status(op, now_ms=now_ms) == 'done' for op in updated_ops)
                and record.counts.performed <= sum(op.status in ('done', 'undone')
                                                   for op in updated_ops)):
            latched = now_ms
        return replace(record, ops=tuple(updated_ops), undone_at_ms=latched,
                       counts=replace(record.counts, undone=undone))

    def mark_undone(self, task_id: str, op_id: str, *, by: UndoActor, at_ms: int,
                    trashed_to: str | None) -> None:
        with self._lock:
            if task_id in self._live:
                attempts = {op_id: UndoAttempt('undone', trashed_to=trashed_to)}
                self._change(task_id, lambda record: self._after_undo(
                    record, attempts, actor=by, now_ms=at_ms,
                    can_latch=not self.has_active_writers(task_id)), force=True)
                return
            if task_id in self._index:
                self._pending_marks.setdefault(task_id, {})[op_id] = (by, at_ms, trashed_to)
                self._retry_marks_at.pop(task_id, None)
                self._kick()

    async def apply_undo_results(self, task_id: str, attempts: Mapping[str, UndoAttempt], *,
                                 actor: UndoActor, now_ms: int) -> ReceiptLoad:
        await self.wait_ready()
        return await self._settled(self._save_undo(task_id, attempts, actor=actor, now_ms=now_ms))

    async def _save_undo(self, task_id: str, attempts: Mapping[str, UndoAttempt], *,
                         actor: UndoActor, now_ms: int) -> ReceiptLoad:
        async with self._write_lock:
            loaded = await self._merge_undo(task_id, attempts, actor=actor, now_ms=now_ms)
            live = self._live.get(task_id)
            if live is None:
                return loaded
            await self._flush_task(task_id, live)
            result = ReceiptLoad('ok', live.record, saved=live.saved and not live.dirty)
            self._evict()
            return result

    async def _merge_undo(self, task_id: str, attempts: Mapping[str, UndoAttempt], *,
                          actor: UndoActor, now_ms: int) -> ReceiptLoad:
        """Caller holds the write lane. Merge into the latest journal state after any disk IO."""
        live = self._live.get(task_id)
        if live is None:
            origin = self._undo_origins.get(self.undo_lock(task_id))
            if origin is not None:
                loaded = ReceiptLoad('ok', origin)
            elif self._store is None:
                return ReceiptLoad('missing')
            else:
                loaded = await asyncio.to_thread(self._store.load, task_id)
            if loaded.state != 'ok' or loaded.record is None:
                return loaded
            live = _LiveTask(loaded.record, client=None, dirty=0, saved=True, from_disk=True)
        with self._lock:
            old = live.record
            updated = self._after_undo(old, attempts, actor=actor, now_ms=now_ms)
            if updated != old:
                self._live[task_id] = live
                self._change(task_id, lambda _: updated, force=True)
                live.saved = False
            return ReceiptLoad('ok', live.record, saved=live.saved)

    def next_step(self, task_id: str) -> int:
        with self._lock:
            live = self._live.get(task_id)
            if live is None:
                return 0
            live.step += 1
            return live.step

    def current_step(self, task_id: str) -> int:
        with self._lock:
            live = self._live.get(task_id)
            return live.step if live else 0

    @contextmanager
    def writer(self, task_id: str) -> Iterator[None]:
        with self._lock:
            live = self._live.get(task_id)
            if live:
                live.writers += 1
        try:
            yield
        finally:
            with self._lock:
                if live:
                    live.writers -= 1
            self._kick()

    def attach_usage(self, task_id: str, usage: Mapping[str, object]) -> None:
        self._change(task_id, lambda r: replace(r, usage=dict(usage)))

    def note_terminal_error(self, task_id: str, error: TerminalError) -> None:
        self._change(task_id, lambda r: replace(r, terminal_error=error))

    def note_stop_requested(self, request_id: str, reason: Literal['owner', 'disconnected']) -> None:
        with self._lock:
            live = self._live.get(self._by_request.get(request_id, ''))
            if live and live.stop is None:
                live.stop = reason

    def stop_reason(self, task_id: str) -> TaskEnding:
        with self._lock:
            live = self._live.get(task_id)
            return {'owner': 'cancelled', 'disconnected': 'disconnected'}.get(
                live.stop if live else None, 'interrupted')  # type: ignore[return-value, arg-type]

    def note_plan(self, task_id: str, plan_id: str) -> None:
        self._change(task_id, lambda r: replace(r, plan_ids=tuple(dict.fromkeys(
            (*r.plan_ids, plan_id)))[:32]))
        with self._lock:
            live = self._live.get(task_id)
            if live:
                self._parents[live.record.session_id] = (task_id, plan_id, self._clock.wall_ms())
                while len(self._parents) > 100:
                    self._parents.pop(next(iter(self._parents)))

    def parent_for_approval_turn(self, session_id: str) -> tuple[str, str] | None:
        with self._lock:
            parent = self._parents.get(session_id)
            return parent[:2] if parent and self._clock.wall_ms() - parent[2] < 600_000 else None

    def task_title(self, task_id: str) -> str | None:
        with self._lock:
            live, row = self._live.get(task_id), self._index.get(task_id)
            return live.record.title if live else row.title if row else None

    async def announce(self, task_id: str, *, parent_task_id: str | None = None,
                       plan_id: str | None = None, root_prompt: str | None = None,
                       mode: str | None = None) -> None:
        with self._lock:
            live = self._live.get(task_id)
            if live is None or live.announced:
                return
            live.announced = True
            r = live.record
            live.record = r = replace(r, parent_task_id=parent_task_id,
                plan_ids=(*r.plan_ids, plan_id) if plan_id and plan_id not in r.plan_ids else r.plan_ids,
                mode=cast(Literal['direct', 'plan', 'teacher'], mode or r.mode), title=self.task_title(parent_task_id) if parent_task_id
                and self.task_title(parent_task_id) else title_from_prompt(root_prompt)
                if root_prompt else r.title)  # type: ignore[arg-type]
            payload = {name: getattr(r, name) for name in ('parent_task_id', 'request_id',
                'session_id', 'origin', 'mode', 'deep_think', 'started_at_ms')}
            payload['plan_id'] = plan_id
        await self.emit(task_id, 'task', 'started', payload, require_in_flight=True)

    async def emit(self, task_id: str, domain: str, action: str, payload: Mapping[str, object],
                   *, require_in_flight: bool) -> bool:
        live = self._live.get(task_id)
        if live is None:
            return False
        # The outbox is plaintext: task-family events never accept display text.
        if domain == 'task':
            allowed = TASK_EVENT_FIELDS
            if action not in allowed or set(payload) - allowed[action]:
                return False
            counts = payload.get('counts')
            if counts is not None and (not isinstance(counts, Mapping)
                    or any(type(v) is not int or v < 0 for v in counts.values())
                    or set(counts) != set(TaskCounts.__dataclass_fields__)):
                return False
        try:
            async with live.send_lock:
                live.seq += 1
                return bool(await self._bridge.send_task_event(client=live.client,
                    request_id=live.record.request_id, domain=domain, action=action,
                    payload={**payload, 'task_id': task_id}, task_seq=live.seq,
                    require_in_flight=require_in_flight))
        except Exception:
            _log.warning('Task event delivery failed')
            return False

    async def publish_progress(self, task_id: str) -> None:
        live = self._live.get(task_id)
        if live is None or not live.announced:
            return
        counts = self._counts(live.record)
        if counts != live.last_counts:
            live.last_counts = counts
            await self.emit(task_id, 'task', 'updated', {'counts': counts, 'amended': False},
                            require_in_flight=True)

    def _counts(self, record: ReceiptRecord) -> dict[str, int]:
        return event_counts(record.counts, ops=record.ops, now_ms=self._clock.wall_ms(),
                            include_undo=self._undo_reporting)

    async def finish(self, task_id: str, *, ending: TaskEnding) -> None:
        live = self._live.get(task_id)
        if live is None or live.finished_event or live.finishing:
            return
        live.finishing = True
        # asyncio's timer bounds waiting even when a deterministic Clock is not advanced.
        deadline = asyncio.get_running_loop().time() + 5
        while live.writers and asyncio.get_running_loop().time() < deadline:
            await asyncio.sleep(0.05)
        self._change(task_id, lambda r: replace(r, state='finished', ending=ending,
            ended_at_ms=self._clock.wall_ms(), stopped_at_step=live.step if ending == 'cancelled'
            else None, commands=tuple(replace(c, status='stopped', note='Stopped with the task')
            if c.status == 'running' else c for c in r.commands)), force=True)
        live.amended = False
        if ending in ('timed_out', 'disconnected', 'interrupted'):
            self.record_problem(task_id, ending)  # type: ignore[arg-type]
        if live.record.terminal_error:
            code = {'step_timeout': 'timed_out', 'malformed_response': 'model_error'}.get(
                live.record.terminal_error, live.record.terminal_error)
            self.record_problem(task_id, code)  # type: ignore[arg-type]
        if live.record.ops_dropped:
            self.record_problem(task_id, 'ops_truncated', count=live.record.ops_dropped)
        live.amended = False
        await self.announce(task_id)
        await self.flush()
        record = live.record
        payload: dict[str, object] = {'outcome': compute_outcome(record, now_ms=self._clock.wall_ms()),
            'ending': ending, 'counts': self._counts(record), 'ended_at_ms': record.ended_at_ms,
            'stopped_at_step': record.stopped_at_step,
            'problem_codes': list(dict.fromkeys(p.code for p in record.problems))[:20],
            'saved': live.saved}
        if record.usage is not None:
            payload['usage'] = dict(record.usage)
        await self.emit(task_id, 'task', 'finished', payload, require_in_flight=False)
        live.finished_event = True
        live.finishing = False
        with self._lock:
            self._by_request.pop(record.request_id, None)

    def _meaningful(self, record: ReceiptRecord) -> bool:
        return bool(record.ops or record.commands or record.approvals or record.created
                    or record.problems or record.counts.failed_calls)

    async def _save_index(self) -> None:
        if self._store and not self._unsupported_index:
            with self._lock:
                # Protected recent receipts can temporarily exceed the capacity. Keep
                # their files, persist the newest bounded cache, and rediscover every
                # file at startup rather than forgetting overflow files.
                entries = tuple(sorted(self._index.values(),
                    key=lambda row: (row.started_at_ms, row.task_id), reverse=True)
                    [:ReceiptLimits.MAX_RECEIPTS])
            await asyncio.to_thread(self._store.save_index, entries)

    async def flush(self) -> None:
        await self.wait_ready()
        await self._settled(self._flush())

    async def _flush(self) -> None:
        async with self._write_lock:
            now = self._clock.monotonic_ms()
            with self._lock:
                pending = {key: self._pending_marks.pop(key) for key in tuple(self._pending_marks)
                           if self._retry_marks_at.get(key, 0) <= now}
            for task_id, marks in pending.items():
                remaining = dict(marks)
                for op_id, (by, at_ms, trashed_to) in marks.items():
                    result = await self._merge_undo(
                        task_id, {op_id: UndoAttempt('undone', trashed_to=trashed_to)},
                        actor=by, now_ms=at_ms)
                    if result.state != 'ok':
                        break
                    remaining.pop(op_id)
                with self._lock:
                    self._retry_marks_at.pop(task_id, None)
                    if remaining and result.state == 'damaged' and task_id in self._index:
                        # A temporary read failure is indistinguishable from corrupt
                        # ciphertext. Keep the host facts, and never write an unread origin.
                        newer = self._pending_marks.get(task_id, {})
                        self._pending_marks[task_id] = {**remaining, **newer}
                        self._retry_marks_at[task_id] = now + 5000
            for task_id, live in list(self._live.items()):
                await self._flush_task(task_id, live)
            self._evict()

    async def _flush_task(self, task_id: str, live: _LiveTask) -> None:
        with self._lock:
            if not live.dirty:
                return
            version = live.version
            record = replace(live.record, last_write_ms=self._clock.wall_ms())
            amended = live.amended
        if amended:
            await self.emit(task_id, 'task', 'updated',
                {'counts': self._counts(record), 'amended': True}, require_in_flight=False)
        try:
            if self._store and self._meaningful(record):
                await asyncio.to_thread(self._store.save, record)
                with self._lock:
                    self._index[task_id] = self._index_summary(record)
                await self._save_index()
                live.saved = True
            with self._lock:
                if version == live.version:
                    live.dirty, live.flush_now, live.amended = 0, False, False
        except AdapterError:
            live.saved = False
            _log.warning('Receipt save failed; retained for retry')

    def _evict(self) -> None:
        now = self._clock.wall_ms()
        with self._lock:
            unsaved = [key for key, live in self._live.items()
                       if live.record.state == 'finished' and not live.saved]
            drop = {key for key in unsaved[:-64] if not self.undo_lock(key).locked()}
            for key, live in self._live.items():
                if (live.record.state == 'finished' and live.saved and not live.writers
                        and not live.dirty and not live.finishing and not self.undo_lock(key).locked()
                        and live.record.ended_at_ms is not None
                        and now - live.record.ended_at_ms > 600_000):
                    drop.add(key)
            for key in drop:
                live = self._live.pop(key)
                if not live.from_disk:
                    self._bridge.release_task_events(live.record.request_id)

    async def _pump(self) -> None:
        await self.wait_ready()
        while True:
            try:
                await asyncio.wait_for(self._wake.wait(), timeout=1)
            except TimeoutError:
                pass
            self._wake.clear()
            now = self._clock.monotonic_ms()
            with self._lock:
                pending = any(self._retry_marks_at.get(key, 0) <= now for key in self._pending_marks)
            if pending or any(live.dirty and (live.flush_now or live.dirty >= 20
                   or now - live.dirty_at >= 1000) for live in list(self._live.values())):
                await self.flush()

    async def _purge_loop(self) -> None:
        while True:
            await asyncio.sleep(6 * 60 * 60)
            await self.purge()

    async def purge(self) -> int:
        await self.wait_ready()
        return await self._settled(self._purge())

    async def _purge(self) -> int:
        async with self._write_lock:
            return await self._purge_locked()

    async def _purge_locked(self) -> int:
        if self._store is None or self._retention.suspended():
            return 0
        days = RETENTION_DAYS[self._retention.current()]
        now = self._clock.wall_ms()
        cutoff = now - days * 86400000 if days is not None else None
        rows = sorted(self._index.values(), key=lambda row: (
            row.ended_at_ms if row.ended_at_ms is not None else now, row.task_id))
        candidates: list[TaskSummary] = []
        for row in rows:
            if (row.state != 'finished' or row.ended_at_ms is None
                    or row.ended_at_ms >= now - UNDO_WINDOW_MS):
                continue
            live = self._live.get(row.task_id)
            if (self.undo_lock(row.task_id).locked() or row.task_id in self._pending_marks
                    or (live and (live.writers or live.dirty or live.record.state != 'finished'))):
                continue
            # Re-read before deleting: late work can carry a newer undo window, or
            # another version may have replaced a file with a future schema.
            loaded = await asyncio.to_thread(self._store.load, row.task_id)
            record = loaded.record
            if (loaded.state != 'ok' or record is None or record.state != 'finished'
                    or record.ended_at_ms is None or record.ended_at_ms >= now - UNDO_WINDOW_MS):
                continue
            if any(op.undo and op.undo.until_ms >= now for op in record.ops):
                continue
            retention_due = cutoff is not None and record.ended_at_ms < cutoff
            capacity_due = len(rows) - len(candidates) > ReceiptLimits.MAX_RECEIPTS
            if retention_due or capacity_due:
                candidates.append(row)
        count = 0
        for row in candidates:
            if self.undo_lock(row.task_id).locked() or row.task_id in self._pending_marks:
                continue
            try:
                await asyncio.to_thread(self._store.delete, row.task_id)
            except AdapterError:
                continue
            with self._lock:
                self._index.pop(row.task_id, None)
                self._live.pop(row.task_id, None)
                self._summary_validity.pop(row.task_id, None)
            count += 1
        if cutoff is not None:
            for task_id in tuple(self._damaged_files):
                mtime = await asyncio.to_thread(self._store.file_mtime_ms, task_id)
                if mtime is None or mtime >= cutoff:
                    continue
                # Never infer an age from an unreadable future-schema document.
                loaded = await asyncio.to_thread(self._store.load, task_id)
                if loaded.state != 'damaged':
                    self._damaged_files.discard(task_id)
                    continue
                try:
                    await asyncio.to_thread(self._store.delete, task_id)
                except AdapterError:
                    continue
                self._damaged_files.discard(task_id)
                count += 1
        if count:
            await self._save_index()
            await self._audit_event('receipts_purged',
                {'count': count, 'retention': self._retention.current()})
        return count

    async def _audit_event(self, name: str, data: dict[str, object]) -> None:
        try:
            await asyncio.to_thread(self._audit.log_event, name, data)
        except Exception:
            _log.warning('Receipt maintenance audit unavailable')

    def _index_summary(self, record: ReceiptRecord) -> TaskSummary:
        now = self._clock.wall_ms()
        if self._undo_reporting:
            # The index omits undo specs. Keep only the two wall-clock boundaries around
            # the cached count so paging normally needs no disk IO, even after restart.
            before = after = None
            for op in record.ops:
                if (op.status != 'done' or op.undo is None
                        or undo_unavailable_reason(op, now_ms=op.undo.until_ms) is not None):
                    continue
                until = op.undo.until_ms
                if until < now:
                    before = until if before is None else max(before, until)
                else:
                    after = until if after is None else min(after, until)
            if before is not None or after is not None:
                self._summary_validity[record.task_id] = before, after
            else:
                self._summary_validity.pop(record.task_id, None)
        return summary(record, now_ms=now, include_undo=self._undo_reporting)

    async def _refresh_summary(self, task_id: str) -> TaskSummary | None:
        async with self._write_lock:
            with self._lock:
                live = self._live.get(task_id)
                if live:
                    return summary(live.record, now_ms=self._clock.wall_ms(),
                                   include_undo=self._undo_reporting)
            loaded = await asyncio.to_thread(self._store.load, task_id) if self._store else None
            if loaded is None or loaded.state != 'ok' or loaded.record is None:
                return None
            row = self._index_summary(loaded.record)
            self._index[task_id] = row
            return row

    async def list_summaries(self, *, session_id: str | None, before_ms: int | None,
                             limit: int) -> tuple[list[TaskSummary], int | None]:
        await self.wait_ready()
        with self._lock:
            rows = dict(self._index)
            rows.update({key: summary(live.record, now_ms=self._clock.wall_ms(),
                                      include_undo=self._undo_reporting)
                         for key, live in self._live.items() if self._meaningful(live.record)})
        ordered = sorted((r for r in rows.values() if (session_id is None or r.session_id == session_id)
                          and (before_ms is None or r.started_at_ms < before_ms)),
                         key=lambda r: (r.started_at_ms, r.task_id), reverse=True)
        count = min(max(1, limit), ReceiptLimits.TASK_LIST_MAX)
        while count < len(ordered) and ordered[count].started_at_ms == ordered[count-1].started_at_ms:
            count += 1
        page = ordered[:count]
        next_before_ms = page[-1].started_at_ms if page and len(ordered) > count else None
        refreshed = []
        now = self._clock.wall_ms()
        for row in page:
            before, after = self._summary_validity.get(row.task_id, (None, None))
            if row.task_id not in self._live and (
                    (before is not None and now <= before) or (after is not None and now > after)):
                updated = await self._refresh_summary(row.task_id)
                if updated is None:
                    continue
                row = updated
            refreshed.append(row)
        return refreshed, next_before_ms

    async def receipt_record(self, task_id: str) -> ReceiptLoad:
        with self._lock:
            retry = task_id in self._pending_marks
            if retry:
                self._retry_marks_at.pop(task_id, None)
        if retry:
            await self.flush()
        with self._lock:
            live = self._live.get(task_id)
            if live:
                return ReceiptLoad('ok', live.record, saved=live.saved and not live.dirty)
        await self.wait_ready()
        async with self._write_lock:
            # A pending model-token result may have rehydrated the receipt while this
            # reader waited for a flush, including one which couldn't save to disk.
            with self._lock:
                live = self._live.get(task_id)
                if live:
                    return ReceiptLoad('ok', live.record, saved=live.saved and not live.dirty)
            if self._store is None:
                return ReceiptLoad('missing')
            loaded = await asyncio.to_thread(self._store.load, task_id)
            lock = self.undo_lock(task_id)
            if loaded.state == 'ok' and loaded.record and lock.locked():
                # Hold the authenticated origin through the physical act and its save.
                # A second disk read after the act may fail even though the reversal landed.
                self._undo_origins[lock] = loaded.record
            return loaded

    def count_receipts(self, *, ended_before_ms: int | None = None) -> int:
        with self._lock:
            return sum(r.state == 'finished' and r.ended_at_ms is not None
                       and (ended_before_ms is None or r.ended_at_ms < ended_before_ms)
                       for r in self._index.values())

    async def shutdown(self) -> None:
        for task_id, live in list(self._live.items()):
            if live.record.state == 'running':
                await self.finish(task_id, ending='interrupted')
        try:
            await asyncio.wait_for(self.flush(), timeout=5)
        finally:
            for job in self._jobs:
                job.cancel()
            await asyncio.gather(*self._jobs, return_exceptions=True)
