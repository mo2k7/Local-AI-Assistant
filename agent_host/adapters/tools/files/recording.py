"""Receipts (docs/backend-plan/03 §6.3.2): the files tool's changes on the running task's
receipt, as host facts. Only what the engine reports it did or refused is recorded, never the
model's words; outside a task nothing is recorded. Undo specs come with persisted undo (R3)."""

from __future__ import annotations

import uuid
from collections.abc import Mapping, Sequence
from pathlib import Path
from typing import Any

from agent_host.contracts.types.receipts import (
    CreatedEntry, FileOpEntry, FileOpKind, FileOpStatus, OpCause, ProblemCode,
)
from agent_host.contracts.types.task_context import current_task

_KIND: dict[str, FileOpKind] = {"move": "move", "rename": "rename", "copy": "copy", "delete": "trash"}
_DIRECT_KIND: dict[str, FileOpKind] = {"create_folder": "create", "rename": "rename", "copy": "copy"}
_CANCELLED = "File operation was cancelled"  # the owner's Stop: not a problem of the plan


def _recorder() -> tuple[str, Any] | None:
    ctx = current_task()
    recorder = getattr(ctx, "recorder", None) if ctx is not None else None
    return (ctx.task_id, recorder) if ctx is not None and recorder is not None else None


def _op(recorder: Any, task_id: str, *, kind: FileOpKind, source: str, destination: str,
        status: FileOpStatus, now_ms: int, cause: OpCause = "op", plan_id: str | None = None,
        plan_index: int | None = None, direct_action: str | None = None,
        problem: ProblemCode | None = None) -> FileOpEntry:
    return FileOpEntry(op_id="op-" + uuid.uuid4().hex, seq=0, kind=kind, source=source,
                       destination=destination, status=status, at_ms=now_ms,
                       step=recorder.current_step(task_id), cause=cause, plan_id=plan_id,
                       plan_index=plan_index, direct_action=direct_action, problem=problem)


def classify(entry: Mapping[str, Any]) -> ProblemCode:
    """A failed op's problem, from the engine's own error type and text (never a guess
    beyond them)."""
    if entry.get("error_type") == "permission":
        return "permission"
    text = str(entry.get("error") or "").lower()
    if "does not exist" in text or "no such file" in text:
        return "not_found"
    if "already exists" in text or "destination exists" in text:
        return "conflict"
    if "no space" in text or "disk is full" in text:
        return "disk_full"
    if "trash" in text and "fail" in text:
        return "trash_failed"
    return "op_failed"


def record_planned(count: int) -> None:
    if (found := _recorder()) is not None:
        found[1].count_planned(found[0], count)


def record_changed_since_plan(path: str | None = None) -> None:
    if (found := _recorder()) is not None:
        task_id, recorder = found
        recorder.record_problem(task_id, "changed_since_plan", path=path)
        recorder.count_failed_call(task_id)


def record_failed_call() -> None:
    if (found := _recorder()) is not None:
        found[1].count_failed_call(found[0])


def record_plan_results(results: Sequence[Mapping[str, Any]], *, plan_id: str,
                        plan_ops: Sequence[Mapping[str, Any]], now_ms: int) -> None:
    """Every op the engine ran or refused for this plan, in its order."""
    if (found := _recorder()) is None:
        return
    task_id, recorder = found
    entries: list[FileOpEntry] = []
    for result in results:
        if not isinstance(result, Mapping) or result.get("dry_run"):
            continue
        index = result.get("index")
        planned = plan_ops[index] if isinstance(index, int) and 0 <= index < len(plan_ops) else {}
        source = str(result.get("src") or planned.get("src") or planned.get("from") or "")
        destination = str(result.get("dest") or planned.get("dest") or planned.get("to") or "")
        kind = _KIND.get(str(result.get("op") or planned.get("op") or ""), "move")
        common = dict(plan_id=plan_id, plan_index=index if isinstance(index, int) else None, now_ms=now_ms)
        if result.get("skipped"):
            entries.append(_op(recorder, task_id, kind=kind, source=source, destination=destination,
                               status="skipped", **common))  # type: ignore[arg-type]
            continue
        if result.get("ok") is False:
            if str(result.get("error") or "") == _CANCELLED:
                continue
            code = classify(result)
            status: FileOpStatus = "locked" if code == "permission" else "kept" if code == "conflict" else "skipped"
            recorder.record_problem(task_id, code, path=source or None)
            entries.append(_op(recorder, task_id, kind=kind, source=source, destination=destination,
                               status=status, problem=code, **common))  # type: ignore[arg-type]
            continue
        if result.get("overwritten_destination_trashed_to"):
            entries.append(_op(recorder, task_id, kind="trash", cause="overwrite",
                               source=str(result.get("overwritten_destination") or destination),
                               destination=str(result["overwritten_destination_trashed_to"]),
                               status="done", **common))  # type: ignore[arg-type]
        if kind == "trash":
            destination = str(result.get("trash_path") or destination)
        entries.append(_op(recorder, task_id, kind=kind, source=source, destination=destination,
                           status="done", **common))  # type: ignore[arg-type]
    if entries:
        recorder.record_file_ops(task_id, entries)


def record_direct(*, action: str, source: Path, destination: Path, now_ms: int) -> None:
    """A direct create_folder / rename / copy that succeeded (one planned op each)."""
    if (found := _recorder()) is None or action not in _DIRECT_KIND:
        return
    task_id, recorder = found
    recorder.count_planned(task_id, 1)
    entry = _op(recorder, task_id, kind=_DIRECT_KIND[action], source=str(source),
                destination=str(destination), status="done", now_ms=now_ms, direct_action=action)
    recorder.record_file_ops(task_id, [entry])
    if action == "create_folder":
        recorder.record_created(task_id, CreatedEntry(
            kind="folder", name=destination.name, location=str(destination.parent),
            detail="New folder", at_ms=now_ms, step=entry.step, op_id=entry.op_id,
            path=str(destination)))
