"""Receipts (docs/backend-plan/03 §6.3.2): the files tool's changes on the running task's
receipt, as host facts. Only what the engine reports it did or refused is recorded, never the
model's words; outside a task nothing is recorded. Persisted reversals bind the identity of the item that actually landed."""

from __future__ import annotations

import uuid
from collections.abc import Mapping, Sequence
from dataclasses import replace
from pathlib import Path
from typing import TYPE_CHECKING, Any

from agent_host.adapters.tools.files.undo import Capture, HashBudget, capture_undo_fingerprint
from agent_host.contracts.ports.access import current_workspace
from agent_host.contracts.types.receipts import (
    UNDO_WINDOW_MS, UndoSpec,
    CreatedEntry, FileOpEntry, FileOpKind, FileOpStatus, OpCause, ProblemCode,
)
from agent_host.contracts.types.task_context import current_task

if TYPE_CHECKING:
    from agent_host.adapters.tools.files.plan_undo import PlanOp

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
                        plan_ops: Sequence[Mapping[str, Any]], now_ms: int,
                        observed: set[tuple[int, str]] | None = None) -> None:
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
        if result.get("overwritten_destination_trashed_to") and (index, "overwrite") not in (observed or ()):
            entries.append(_op(recorder, task_id, kind="trash", cause="overwrite",
                               source=str(result.get("overwritten_destination") or destination),
                               destination=str(result["overwritten_destination_trashed_to"]),
                               status="done", **common))  # type: ignore[arg-type]
        if (index, "op") in (observed or ()):
            continue
        if kind == "trash":
            destination = str(result.get("trash_path") or destination)
        entries.append(_op(recorder, task_id, kind=kind, source=source, destination=destination,
                           status="done", **common))  # type: ignore[arg-type]
    if entries:
        recorder.record_file_ops(task_id, entries)


def record_landed(plan_id: str, event: Mapping[str, Any], op: PlanOp) -> None:
    found = _recorder()
    if found is None:
        return
    task_id, recorder = found
    overwrite = event.get("phase") == "after_overwrite_cleanup"
    spec = op.spec
    if not recorder.reserve_undo_slot(task_id):
        spec = replace(spec, fingerprint=None, not_undoable="cap")
    source = event.get("path") if overwrite else event.get("src")
    entry = _op(recorder, task_id, kind=op.kind, source=str(source), destination=spec.path,
                status="done", now_ms=op.at_ms, cause="overwrite" if overwrite else "op",
                plan_id=plan_id, plan_index=event.get("index"))
    recorder.record_file_ops(task_id, [replace(entry, op_id=op.op_id, undo=spec)])


def _capture_landing(recorder: Any, task_id: str, destination: Path,
                     expected_identity: tuple[int, int] | None) -> Capture:
    if not recorder.reserve_undo_slot(task_id):
        return Capture(None, "cap")
    if expected_identity is None:
        return Capture(None, "interrupted")
    return capture_undo_fingerprint(destination, HashBudget.per_call(),
                                    expected_identity=expected_identity)


def record_direct(*, action: str, source: Path, destination: Path, now_ms: int,
                  expected_identity: tuple[int, int] | None) -> FileOpEntry | None:
    """A direct create_folder / rename / copy that succeeded (one planned op each)."""
    if (found := _recorder()) is None or action not in _DIRECT_KIND:
        return None
    task_id, recorder = found
    recorder.count_planned(task_id, 1)
    entry = _op(recorder, task_id, kind=_DIRECT_KIND[action], source=str(source),
                destination=str(destination), status="done", now_ms=now_ms, direct_action=action)
    capture = _capture_landing(recorder, task_id, destination, expected_identity)
    spec = UndoSpec("move_back" if action == "rename" else "to_trash", str(destination),
                    str(source) if action == "rename" else None,
                    capture.fingerprint, now_ms + UNDO_WINDOW_MS, capture.reason, current_workspace())
    entry = replace(entry, undo=spec)
    recorder.record_file_ops(task_id, [entry])
    if action == "create_folder":
        recorder.record_created(task_id, CreatedEntry(
            kind="folder", name=destination.name, location=str(destination.parent),
            detail="New folder", at_ms=now_ms, step=entry.step, op_id=entry.op_id,
            path=str(destination)))
    return entry


def record_model_undo(origin: UndoSpec, *, trashed_to: str | None, now_ms: int) -> None:
    """A token's reversal is a new host-observed change on the task that requested it."""
    found = _recorder()
    if found is None:
        return
    task_id, recorder = found
    destination = trashed_to if origin.action == "to_trash" else origin.original
    if destination is None:
        return
    fp = origin.fingerprint
    identity = (fp.dev, fp.ino) if fp is not None else None
    capture = _capture_landing(recorder, task_id, Path(destination), identity)
    spec = UndoSpec("put_back" if trashed_to is not None else "move_back", destination,
                    origin.path, capture.fingerprint, now_ms + UNDO_WINDOW_MS,
                    capture.reason, current_workspace())
    entry = _op(recorder, task_id, kind="trash" if trashed_to is not None else "rename",
                source=origin.path, destination=destination, status="done", now_ms=now_ms,
                cause="model_undo", direct_action="undo")
    recorder.count_planned(task_id, 1)
    recorder.record_file_ops(task_id, [replace(entry, undo=spec)])
