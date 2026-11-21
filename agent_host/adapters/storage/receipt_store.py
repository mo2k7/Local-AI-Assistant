"""Strict, purpose-sealed receipt documents. No model-facing access or plaintext index."""
from __future__ import annotations

import math
import os
import stat
import types
from collections.abc import Mapping, Sequence
from pathlib import Path
from typing import Any, Literal, Union, get_args, get_origin, get_type_hints

from agent_host.contracts.ports.receipt_store import ReceiptIndexLoad, ReceiptLoad
from agent_host.contracts.types import receipts as value_types
from agent_host.contracts.types.errors import AdapterError
from agent_host.contracts.types.receipts import ReceiptLimits, ReceiptRecord, TaskSummary
from agent_host.contracts.types.task_context import is_task_id
from agent_host.memory.private_files import open_directory, storage_path
from agent_host.memory.sealed_file import SealedDocument

# Only these value objects and their declared fields may ever reach the encoder.
_FIELDS: dict[type, tuple[str, ...]] = {
    value_types.UndoFingerprint: ('kind', 'dev', 'ino', 'size', 'mtime_ns', 'sha256', 'child_count', 'child_names_sha256', 'link_target_sha256', 'tree_sha256'),
    value_types.UndoRefusal: ('reason', 'at_ms'),
    value_types.UndoSpec: ('action', 'path', 'original', 'fingerprint', 'until_ms', 'not_undoable', 'workspace_id'),
    value_types.FileOpEntry: ('op_id', 'seq', 'kind', 'source', 'destination', 'status', 'at_ms', 'step', 'cause', 'plan_id', 'plan_index', 'direct_action', 'problem', 'undo', 'refusal', 'undone_at_ms', 'undone_by', 'trashed_to'),
    value_types.CommandEntry: ('run_id', 'command', 'command_truncated', 'cwd', 'decision', 'status', 'step', 'started_at_ms', 'background', 'exit_code', 'duration_ms', 'note', 'timeout_s', 'timed_out', 'rerun_of'),
    value_types.CommandUpdate: ('status', 'exit_code', 'duration_ms', 'note', 'timed_out'),
    value_types.CommandHistoryEntry: ('run_id', 'task_id', 'session_id', 'command', 'cwd', 'started_at_ms', 'duration_ms', 'exit_code', 'timed_out', 'stopped', 'refused', 'denied', 'background', 'timeout_s', 'rerun_of'),
    value_types.CommandPage: ('entries', 'next_before_ms', 'unreadable_tasks'),
    value_types.ApprovalEntry: ('approval_id', 'tool', 'risk', 'what', 'decision', 'auto_denied', 'via_owner_auth', 'via', 'at_ms', 'step'),
    value_types.CreatedEntry: ('kind', 'name', 'location', 'detail', 'at_ms', 'step', 'note_id', 'session_id', 'op_id', 'path'),
    value_types.ProblemEntry: ('problem_id', 'code', 'step', 'count', 'path'),
    value_types.TaskCounts: ('planned', 'performed', 'moved', 'renamed', 'copied', 'trashed', 'created', 'skipped', 'locked', 'kept', 'folders', 'undone', 'undo_eligible', 'commands', 'commands_failed', 'approvals', 'approvals_denied', 'notes_created', 'problems', 'failed_calls'),
    value_types.TaskSummary: ('task_id', 'origin', 'parent_task_id', 'session_id', 'title', 'mode', 'state', 'outcome', 'started_at_ms', 'ended_at_ms', 'undone_at_ms', 'stopped_at_step', 'first_problem', 'counts'),
    value_types.ReceiptRecord: ('schema_version', 'task_id', 'origin', 'parent_task_id', 'plan_ids', 'request_id', 'session_id', 'title', 'mode', 'deep_think', 'state', 'ending', 'terminal_error', 'started_at_ms', 'ended_at_ms', 'undone_at_ms', 'stopped_at_step', 'oplog_offset', 'last_write_ms', 'ops', 'ops_dropped', 'undo_records', 'commands', 'commands_dropped', 'approvals', 'approvals_dropped', 'created', 'created_dropped', 'problems', 'counts', 'usage'),
}
_USAGE_KEYS = frozenset({'model', 'model_calls', 'calls_reported', 'models', 'tokens_in', 'tokens_out',
                         'tokens_thinking', 'duration_ms', 'mode', 'deep_think', 'steps_run',
                         'steps_total'})


def encode(value: Any) -> Any:
    if type(value) in _FIELDS:
        return {name: encode(getattr(value, name)) for name in _FIELDS[type(value)]}
    if isinstance(value, (tuple, list)):
        return [encode(item) for item in value]
    if isinstance(value, Mapping):
        return {key: encode(item) for key, item in value.items()}
    if value is None or type(value) in (str, int, bool):
        return value
    if type(value) is float and math.isfinite(value):
        return value
    raise ValueError('Unsupported receipt value')


def _decode(kind: Any, value: Any) -> Any:
    origin, args = get_origin(kind), get_args(kind)
    if origin in (Union, types.UnionType):
        for candidate in args:
            try:
                return _decode(candidate, value)
            except (ValueError, TypeError):
                continue
        raise ValueError('Invalid union field')
    if origin is Literal:
        if any(type(value) is type(option) and value == option for option in args):
            return value
        raise ValueError('Invalid enum')
    if kind in _FIELDS:
        # Existing sealed v1 records predate workspace binding and recursive digests.
        # Only these two absent fields are tolerated. Eligibility still verifies both.
        if kind is value_types.UndoSpec and isinstance(value, Mapping):
            value = {"workspace_id": None, **value}
        if kind is value_types.UndoFingerprint and isinstance(value, Mapping):
            value = {"tree_sha256": None, **value}
        if not isinstance(value, Mapping) or set(value) != set(_FIELDS[kind]):
            raise ValueError('Invalid receipt fields')
        hints = get_type_hints(kind)
        return kind(**{name: _decode(hints[name], value[name]) for name in _FIELDS[kind]})
    if origin is tuple:
        if not isinstance(value, list):
            raise ValueError('Invalid sequence')
        return tuple(_decode(args[0], entry) for entry in value)
    if origin is Mapping:
        if not isinstance(value, Mapping):
            raise ValueError('Invalid usage')
        result = {}
        for key, item in value.items():
            if key not in _USAGE_KEYS:
                continue
            if key == 'models':
                if (not isinstance(item, list) or len(item) > 8
                        or any(type(model) is not str or not model or len(model) > 120
                               for model in item)):
                    raise ValueError('Invalid usage models')
            elif key == 'model':
                if type(item) is not str or not item or len(item) > 120:
                    raise ValueError('Invalid usage model')
            elif key == 'mode':
                if item not in ('direct', 'plan', 'teacher'):
                    raise ValueError('Invalid usage mode')
            elif key == 'deep_think':
                if type(item) is not bool:
                    raise ValueError('Invalid usage deep_think')
            elif type(item) is not int or item < 0:
                raise ValueError('Invalid usage count')
            result[key] = item
        return result
    if kind is type(None) and value is None:
        return None
    if kind in (str, int, bool) and type(value) is kind:
        return value
    if kind is float and type(value) in (float, int) and math.isfinite(value):
        return value
    raise ValueError('Invalid field type')


def _nonnegative(value: Any) -> None:
    if type(value) in _FIELDS:
        for name in _FIELDS[type(value)]:
            item = getattr(value, name)
            if type(item) is int and name != 'exit_code' and item < 0:
                raise ValueError('Negative receipt number')
            if name == 'count' and item < 1:
                raise ValueError('Invalid problem count')
            _nonnegative(item)
    elif isinstance(value, tuple):
        for item in value:
            _nonnegative(item)


def _validate(value: ReceiptRecord | TaskSummary) -> None:
    _nonnegative(value)
    if not is_task_id(value.task_id) or (value.parent_task_id is not None
                                       and not is_task_id(value.parent_task_id)):
        raise ValueError('Invalid task identity')
    if len(value.session_id) > 128 or len(value.title) > ReceiptLimits.MAX_TITLE_CHARS:
        raise ValueError('Receipt field exceeds limit')
    if value.started_at_ms < 0 or any(number is not None and number < 0 for number in
                                    (value.ended_at_ms, value.undone_at_ms,
                                     value.stopped_at_step)):
        raise ValueError('Negative timestamp')
    if any(getattr(value.counts, name) < 0 for name in _FIELDS[value_types.TaskCounts]):
        raise ValueError('Negative count')
    if isinstance(value, ReceiptRecord):
        if value.schema_version != 1 or len(value.request_id) > 128 or len(value.plan_ids) > 32:
            raise ValueError('Invalid receipt header')
        for name, cap in [('ops', ReceiptLimits.MAX_OPS_RECORDED),
                          ('commands', ReceiptLimits.MAX_COMMANDS),
                          ('approvals', ReceiptLimits.MAX_APPROVALS),
                          ('created', ReceiptLimits.MAX_CREATED),
                          ('problems', ReceiptLimits.MAX_PROBLEMS)]:
            if len(getattr(value, name)) > cap:
                raise ValueError('Receipt entries exceed limit')
        for name in ('last_write_ms', 'ops_dropped', 'undo_records', 'commands_dropped',
                     'approvals_dropped', 'created_dropped'):
            if getattr(value, name) < 0:
                raise ValueError('Negative receipt count')
        if value.undo_records > ReceiptLimits.MAX_UNDO_RECORDS:
            raise ValueError('Too many undo records')
        for command in value.commands:
            if len(command.command) > ReceiptLimits.MAX_COMMAND_CHARS:
                raise ValueError('Command exceeds limit')


class SealedReceiptStore:
    def __init__(self, directory: Path, key: bytes) -> None:
        self._directory = storage_path(directory)
        self._key = key
        self._index = SealedDocument(self._directory / 'index.bin', key,
                                     b'receipt-index:v1', ReceiptLimits.INDEX_MAX_BYTES,
                                     source='receipt_store')

    def _document(self, task_id: str) -> SealedDocument:
        if not is_task_id(task_id):
            raise ValueError('Invalid task id')
        return SealedDocument(self._directory / (task_id + '.bin'), self._key,
                              ('receipt:v1:' + task_id).encode(),
                              ReceiptLimits.TASK_FILE_MAX_BYTES, source='receipt_store')

    def load(self, task_id: str) -> ReceiptLoad:
        try:
            loaded = self._document(task_id).load()
            if loaded.state != 'ok':
                return ReceiptLoad(loaded.state)
            document = loaded.document
            assert document is not None
            version = document.get('schema_version')
            if type(version) is int and version > 1:
                return ReceiptLoad('unsupported')
            record = _decode(ReceiptRecord, document)
            _validate(record)
            if record.task_id != task_id:
                raise ValueError('Receipt id mismatch')
            return ReceiptLoad('ok', record)
        except Exception:
            return ReceiptLoad('damaged')

    def save(self, record: ReceiptRecord) -> None:
        try:
            _validate(record)
            if self.load(record.task_id).state in ('damaged', 'unsupported'):
                raise ValueError('Cannot replace a damaged or unsupported receipt')
            document = encode(record)
            _decode(ReceiptRecord, document)
            self._document(record.task_id).save(document)
        except Exception as exc:
            raise AdapterError('Could not save receipt', source='receipt_store', cause=exc) from exc

    def load_index(self) -> ReceiptIndexLoad:
        try:
            loaded = self._index.load()
            if loaded.state != 'ok':
                return ReceiptIndexLoad(loaded.state)
            document = loaded.document
            assert document is not None
            version = document.get('schema_version')
            if type(version) is int and version > 1:
                return ReceiptIndexLoad('unsupported')
            if type(version) is not int or version != 1 or set(document) != {'schema_version', 'entries'}:
                raise ValueError('Invalid index')
            entries = _decode(tuple[TaskSummary, ...], document['entries'])
            if len(entries) > ReceiptLimits.MAX_RECEIPTS:
                raise ValueError('Index exceeds cap')
            for entry in entries:
                _validate(entry)
            if len({entry.task_id for entry in entries}) != len(entries):
                raise ValueError('Duplicate index rows')
            return ReceiptIndexLoad('ok', entries)
        except Exception:
            return ReceiptIndexLoad('damaged')

    def save_index(self, entries: Sequence[TaskSummary]) -> None:
        try:
            if len(entries) > ReceiptLimits.MAX_RECEIPTS:
                raise ValueError('Index exceeds cap')
            if self.load_index().state == 'unsupported':
                raise ValueError('Cannot replace a newer index schema')
            for entry in entries:
                _validate(entry)
            self._index.save({'schema_version': 1, 'entries': [encode(row) for row in entries]})
        except Exception as exc:
            raise AdapterError('Could not save receipt index', source='receipt_store', cause=exc) from exc

    def stored_task_ids(self) -> tuple[str, ...]:
        try:
            directory = open_directory(self._directory)
            try:
                result = []
                for name in os.listdir(directory):
                    task_id = name[:-4] if name.endswith('.bin') else ''
                    if is_task_id(task_id):
                        info = os.stat(name, dir_fd=directory, follow_symlinks=False)
                        if stat.S_ISREG(info.st_mode) and info.st_uid == os.getuid():
                            result.append(task_id)
                return tuple(sorted(result))
            finally:
                os.close(directory)
        except (OSError, ValueError):
            return ()

    def file_mtime_ms(self, task_id: str) -> int | None:
        if not is_task_id(task_id):
            return None
        try:
            directory = open_directory(self._directory)
            try:
                info = os.stat(task_id + '.bin', dir_fd=directory, follow_symlinks=False)
                return info.st_mtime_ns // 1_000_000 if stat.S_ISREG(info.st_mode) else None
            finally:
                os.close(directory)
        except (OSError, ValueError):
            return None

    def delete(self, task_id: str) -> None:
        try:
            if not is_task_id(task_id):
                raise ValueError('Invalid task id')
            if self.load(task_id).state == 'unsupported':
                raise ValueError('Cannot delete a newer receipt schema')
            directory = open_directory(self._directory)
            try:
                os.unlink(task_id + '.bin', dir_fd=directory)
                os.fsync(directory)
            finally:
                os.close(directory)
        except FileNotFoundError:
            return
        except Exception as exc:
            raise AdapterError('Could not delete receipt', source='receipt_store', cause=exc) from exc

    def delete_all(self) -> int:
        count = 0
        for task_id in self.stored_task_ids():
            if self.load(task_id).state == 'unsupported':
                continue
            self.delete(task_id)
            count += 1
        self.save_index(())
        return count
