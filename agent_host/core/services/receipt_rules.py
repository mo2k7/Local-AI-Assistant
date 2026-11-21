"""Pure host-fact receipt rules. Never accepts a model's claimed operation counts."""
from __future__ import annotations

import unicodedata
from dataclasses import asdict, replace
from pathlib import PurePath
from typing import Iterable

from agent_host.contracts.types.receipts import (
    FileOpEntry, ReceiptRecord, TaskCounts, TaskOutcome, TaskSummary, UndoReason, WireOpStatus,
)


def sanitize_display(text: str, *, max_chars: int) -> str:
    parts = []
    for char in text:
        category = unicodedata.category(char)
        parts.append(('\\u%04x' % ord(char)) if category == 'Cf'
                     else '\ufffd' if category == 'Cc' else char)
    cleaned = ''.join(parts)
    if len(cleaned) <= max_chars:
        return cleaned
    end = max(0, max_chars - 1)
    while end and end < len(cleaned) and unicodedata.combining(cleaned[end]):
        end -= 1
    return cleaned[:end] + ('…' if max_chars else '')


def title_from_prompt(prompt: str) -> str:
    return sanitize_display(next((line.strip() for line in prompt.splitlines()
                                  if line.strip()), 'Untitled task'), max_chars=80)


def display_name(path: str) -> str:
    return sanitize_display(PurePath(path).name or path, max_chars=120)


def apply_op_to_counts(counts: TaskCounts, entry: FileOpEntry, *, new: bool) -> TaskCounts:
    if not new:
        return replace(counts, undone=counts.undone + (entry.status == 'undone'))
    changes = {}
    if entry.status in ('done', 'undone'):
        changes['performed'] = counts.performed + 1
        field = {'move': 'moved', 'rename': 'renamed', 'copy': 'copied',
                 'trash': 'trashed', 'create': 'created'}[entry.kind]
        changes[field] = getattr(counts, field) + 1
    elif entry.status in ('skipped', 'locked', 'kept'):
        changes[entry.status] = getattr(counts, entry.status) + 1
    return replace(counts, **changes)


def undo_unavailable_reason(entry: FileOpEntry, *, now_ms: int) -> UndoReason | None:
    """The recorded or expired reason (§7.4), independent of any advisory disk check."""
    spec = entry.undo
    if spec is None:
        return None
    if spec.not_undoable is not None:
        return spec.not_undoable
    fingerprint = spec.fingerprint
    if fingerprint is None or (fingerprint.kind == "dir" and not fingerprint.tree_sha256):
        # Older receipts may lack the identity or recursive digest needed to undo safely.
        return "interrupted"
    if now_ms > spec.until_ms:
        return "expired"
    return entry.refusal.reason if entry.refusal else None


def wire_op_status(entry: FileOpEntry, *, now_ms: int) -> WireOpStatus:
    if entry.status == "done" and undo_unavailable_reason(entry, now_ms=now_ms) is not None:
        return "cantUndo"
    return entry.status


def undo_eligible_count(ops: Iterable[FileOpEntry], *, now_ms: int) -> int:
    return sum(op.undo is not None and wire_op_status(op, now_ms=now_ms) == "done"
               for op in ops)

def event_counts(counts: TaskCounts, *, ops: Iterable[FileOpEntry], now_ms: int,
                 include_undo: bool) -> dict[str, int]:
    return {**asdict(counts), 'undo_eligible': undo_eligible_count(ops, now_ms=now_ms)
            if include_undo else 0}


def summary(record: ReceiptRecord, *, now_ms: int, include_undo: bool = False) -> TaskSummary:
    eligible = undo_eligible_count(record.ops, now_ms=now_ms) if include_undo else 0
    return TaskSummary(record.task_id, record.origin, record.parent_task_id, record.session_id,
                       record.title, record.mode, record.state,
                       compute_outcome(record, now_ms=now_ms), record.started_at_ms,
                       record.ended_at_ms, record.undone_at_ms, record.stopped_at_step,
                       record.problems[0].code if record.problems else None,
                       replace(record.counts, undo_eligible=eligible))


def compute_outcome(record: ReceiptRecord, *, now_ms: int) -> TaskOutcome | None:
    if record.undone_at_ms is not None:
        return "undone"                      # latched by an undo call (§6.2.3 U9)
    if record.state == "running":
        return None
    if record.ending == "cancelled":
        return "stoppedByYou"
    if record.ending in ("timed_out", "disconnected", "interrupted") or record.terminal_error:
        return "failed"
    c = record.counts
    if record.origin == "shell_rerun":       # P6 (requested by P6): the re-run's one command
        ok = c.commands > 0 and c.commands_failed == 0 and all(
            cmd.status == "ok" for cmd in record.commands)
        return "succeeded" if ok else "failed"   # denied / notRun / fail / stopped all fail
    attempted_failures = c.skipped + c.locked + c.kept + c.failed_calls
    if c.performed == 0 and attempted_failures > 0:
        return "failed"
    if c.performed > 0 and attempted_failures > 0:
        return "partlySucceeded"
    return "succeeded"
