"""Receipts on the wire (docs/redesign-protocol.md §15; backend-plan 03 §7.2–§7.5).

Host facts only: counts come from engine results and host events, problem titles and texts
are host templates filled with sanitised names, op notes are host text. Nothing here reads
model text. Undo eligibility depends on the current window and the backend capability.
"""

from __future__ import annotations

from collections.abc import Mapping
from dataclasses import asdict
from pathlib import PurePath
from typing import Any, Final

from agent_host.contracts.ports.file_undo import UndoCheck
from agent_host.contracts.types.receipts import (
    RECEIPT_SCHEMA_VERSION, CreatedEntry, FileOpEntry, ProblemEntry, ProblemKind, ReceiptRecord,
    TaskSummary, UndoWireState,
)
from agent_host.core.services.receipt_rules import (
    compute_outcome, display_name, event_counts, undo_unavailable_reason, wire_op_status,
)

# code -> (kind, title, text for one item, text for more than one or None when it never counts)
PROBLEM_TEMPLATES: Final[Mapping[str, tuple[ProblemKind, str, str, str | None]]] = {
    "interrupted": ("fail", "Task interrupted",
                    "The agent stopped while this task was running.", None),
    "timed_out": ("fail", "Ran out of time", "The task didn't finish within its time limit.", None),
    "disconnected": ("fail", "App disconnected", "The app disconnected, so the task stopped.", None),
    "model_error": ("fail", "Model error",
                    "The model service returned an error, so the task stopped.", None),
    "rate_limited": ("fail", "Model busy",
                     "The model service asked the agent to slow down, so the task stopped.", None),
    "spend_limit": ("fail", "Daily limit reached",
                    "The daily spending limit was reached, so the task stopped.", None),
    "internal": ("fail", "Agent error", "Something went wrong in the agent, so the task stopped.",
                 None),
    "changed_since_plan": ("fail", "Files changed",
                           "Files changed after the plan was made, so none of it was applied.", None),
    "not_found": ("warn", "Not found", "{name} wasn't there any more, so it was skipped.",
                  "{count} items weren't there any more, so they were skipped."),
    "permission": ("warn", "Not allowed", "macOS didn't allow changing {name}, so it was skipped.",
                   "macOS didn't allow changing {count} items, so they were skipped."),
    "conflict": ("warn", "Already there",
                 "Something named {name} was already in {folder}, so both were kept.",
                 "{count} items already had a match at the destination, so both were kept."),
    "trash_failed": ("warn", "Couldn't move to Trash",
                     "{name} couldn't be moved to the Trash, so nothing was deleted.",
                     "{count} items couldn't be moved to the Trash, so nothing was deleted."),
    "disk_full": ("fail", "Disk full", "The disk is full, so {name} wasn't changed.",
                  "The disk is full, so {count} items weren't changed."),
    "lost_access": ("fail", "Lost access", "Lost access to {folder}.", "Lost access to {folder}."),
    "outside_roots": ("warn", "Not allowed",
                      "{name} is outside the folders the agent may change, so it was skipped.",
                      "{count} items are outside the folders the agent may change, so they were "
                      "skipped."),
    "op_failed": ("warn", "Not changed", "{name} couldn't be changed.",
                  "{count} items couldn't be changed."),
    "receipt_not_saved": ("warn", "Receipt not saved",
                          "This receipt couldn't be saved. Undo works until the agent restarts.",
                          None),
    "ops_truncated": ("warn", "Long task", "This task changed more items than a receipt lists. "
                      "The counts include all of them.", None),
}

# A skipped op's note by its problem (None: skipped after an earlier problem stopped the plan).
_SKIPPED_NOTES: Final[Mapping[str | None, str]] = {
    None: "Skipped after an earlier problem",
    "not_found": "Skipped: it wasn't there",
    "trash_failed": "Skipped: couldn't move it to the Trash",
    "disk_full": "Skipped: the disk is full",
    "outside_roots": "Skipped: outside the allowed folders",
}


def problem_wire(entry: ProblemEntry) -> dict[str, Any]:
    kind, title, one, many = PROBLEM_TEMPLATES[entry.code]
    path = entry.path or ""
    template = many if entry.count > 1 and many is not None else one
    text = template.format(
        name=display_name(path) if path else "An item", count=entry.count,
        folder=display_name(str(PurePath(path).parent)) if path else "a folder")
    return {"id": entry.problem_id, "code": entry.code, "kind": kind, "step": entry.step,
            "count": entry.count, "title": title, "text": text, "path": entry.path}


def problem_title(code: str | None) -> str | None:
    template = PROBLEM_TEMPLATES.get(code) if code is not None else None
    return template[1] if template is not None else None


def _op_note(entry: FileOpEntry) -> str | None:
    if entry.status == "locked":
        return "Skipped: macOS didn't allow it"
    if entry.status == "kept":
        return "Kept: the destination already had one"
    if entry.status == "skipped":
        return _SKIPPED_NOTES.get(entry.problem, "Skipped: it couldn't be changed")
    if entry.status == "done" and entry.cause == "overwrite":
        return "Replaced: moved to the Trash"
    return None


def _undo_wire(entry: FileOpEntry, *, now_ms: int, check: UndoCheck | None,
               checked_at_ms: int | None, running: bool) -> dict[str, Any] | None:
    if entry.status not in ("done", "undone") or (entry.undo is None and entry.status == "done"):
        return None
    reason = None
    state: UndoWireState
    if entry.status == "undone":
        state = "undone"
    elif running:
        state = "unknown"
    elif (reason := undo_unavailable_reason(entry, now_ms=now_ms)) is not None:
        state = "unavailable"
    elif checked_at_ms is None:
        state = "available"
    elif check is None:
        state = "unknown"
    else:
        state, reason = check.state, check.reason
    return {"state": state, "reason": reason, "until_ms": entry.undo.until_ms if entry.undo else None,
            "checked_at_ms": checked_at_ms if check is not None and state != "unknown" else None}


def _op_wire(entry: FileOpEntry, *, now_ms: int, include_undo: bool, check: UndoCheck | None,
             checked_at_ms: int | None, running: bool) -> dict[str, Any]:
    status = wire_op_status(entry, now_ms=now_ms) if include_undo else entry.status
    undo = _undo_wire(entry, now_ms=now_ms, check=check, checked_at_ms=checked_at_ms,
                      running=running) if include_undo else None
    return {"op_id": entry.op_id, "kind": entry.kind, "source": entry.source,
            "destination": entry.destination, "status": status,
            "note": None if status == "cantUndo" else _op_note(entry),
            "step": entry.step, "plan_id": entry.plan_id, "cause": entry.cause,
            "at_ms": entry.at_ms, "undo": undo}

def _created_wire(entry: CreatedEntry) -> dict[str, Any]:
    ref = ({"note_id": entry.note_id, "session_id": entry.session_id} if entry.kind == "note"
           else {"op_id": entry.op_id, "path": entry.path})
    return {"kind": entry.kind, "name": entry.name, "location": entry.location,
            "detail": entry.detail, "at_ms": entry.at_ms, "step": entry.step, "ref": ref}


def receipt_wire(record: ReceiptRecord, *, now_ms: int, saved: bool, include_undo: bool = False,
                 checks: Mapping[str, UndoCheck] | None = None,
                 checked_at_ms: int | None = None) -> dict[str, Any]:
    """``task.receipt``'s result (§7.2.2)."""
    running = record.state == "running"
    checked_at_ms = checked_at_ms if include_undo and not running else None
    checks = checks or {}
    wire: dict[str, Any] = {
        "schema": RECEIPT_SCHEMA_VERSION, "task_id": record.task_id,
        "parent_task_id": record.parent_task_id, "plan_ids": list(record.plan_ids),
        "session_id": record.session_id, "request_id": record.request_id, "origin": record.origin,
        "title": record.title, "mode": record.mode, "deep_think": record.deep_think,
        "state": record.state, "outcome": compute_outcome(record, now_ms=now_ms),
        "ending": record.ending, "started_at_ms": record.started_at_ms,
        "ended_at_ms": record.ended_at_ms, "undone_at_ms": record.undone_at_ms,
        "stopped_at_step": record.stopped_at_step,
        "counts": event_counts(record.counts, ops=record.ops, now_ms=now_ms, include_undo=include_undo),
        "problems": [problem_wire(problem) for problem in record.problems],
        "operations": [_op_wire(op, now_ms=now_ms, include_undo=include_undo,
                                check=checks.get(op.op_id), checked_at_ms=checked_at_ms,
                                running=running) for op in record.ops],
        "operations_dropped": record.ops_dropped,
        "commands": [{"run_id": c.run_id, "command": c.command,
                      "command_truncated": c.command_truncated, "cwd": c.cwd,
                      "exit_code": c.exit_code, "duration_ms": c.duration_ms, "status": c.status,
                      "note": c.note, "decision": c.decision, "step": c.step,
                      "background": c.background, "started_at_ms": c.started_at_ms}
                     for c in record.commands],
        "commands_dropped": record.commands_dropped,
        "approvals": [asdict(a) for a in record.approvals],
        "approvals_dropped": record.approvals_dropped,
        "created": [_created_wire(item) for item in record.created],
        "created_dropped": record.created_dropped,
        "saved": saved, "undo_checked_at_ms": checked_at_ms,
    }
    if record.usage is not None:
        wire["usage"] = dict(record.usage)
    return wire


def summary_wire(row: TaskSummary) -> dict[str, Any]:
    """One ``task.list`` row (§7.2.1)."""
    return {"task_id": row.task_id, "origin": row.origin, "parent_task_id": row.parent_task_id,
            "session_id": row.session_id, "title": row.title, "mode": row.mode,
            "state": row.state, "outcome": row.outcome, "started_at_ms": row.started_at_ms,
            "ended_at_ms": row.ended_at_ms, "undone_at_ms": row.undone_at_ms,
            "stopped_at_step": row.stopped_at_step, "first_problem": row.first_problem,
            "first_problem_title": problem_title(row.first_problem),
            "counts": asdict(row.counts)}
