"""Undo an approved plan's file changes (Phase 2's ``FileUndoPort``, a strict subset of
docs/backend-plan/03 §6.3.2), for an owner's rewind.

Each op an approved plan runs is captured right after it lands (the engine's
after_mutation / after_overwrite_cleanup events): how to reverse it and a fingerprint of
the item as the op left it. Nothing here is ever shown to the model: undoing an approved
plan is an owner action. The ledger lives in memory for tonight (Phase 2's sealed receipt
store persists it later); after a restart a plan's ops report ``restarted``, never
nothing.

An undo re-checks everything at undo time, in a fixed order (§6.3.2): still undoable and in
time; the item where the op left it, inside the folders the agent may change and not
blocked; exactly as the op left it; its old place inside those folders, its folder there,
nothing in its place. Only then does it move, through the engine's one move primitive
(staged, fd-relative, never replacing anything, the item's identity checked right before
the rename); a copy's undo and nothing else goes to the Trash. Nothing is hard-deleted.
"""

from __future__ import annotations

import errno
import os
import threading
import time
from collections.abc import Callable, Mapping, Sequence
from dataclasses import dataclass
from pathlib import Path
from typing import TYPE_CHECKING, Any, Final

from agent_host.adapters.tools._path_security import PathRefused
from agent_host.adapters.tools.files.operation_engine import FileChangedError, _GuardStop, _OpError
from agent_host.adapters.tools.files.undo import (
    HashBudget, capture_undo_fingerprint, quick_matches, verify_full,
)
from agent_host.contracts.ports.file_undo import ExternalUndo, PlanUndoResult, UndoAttempt, UndoCheck
from agent_host.contracts.ports.roots import BLOCKED_REASON
from agent_host.contracts.types.receipts import (
    UNDO_WINDOW_MS, FileOpKind, ReceiptLimits, UndoAction, UndoFailure, UndoReason, UndoSpec, new_op_id,
)

if TYPE_CHECKING:
    from agent_host.adapters.tools.files.changes import FileChanges


@dataclass(frozen=True)
class PlanOp:
    op_id: str
    seq: int
    kind: FileOpKind
    spec: UndoSpec
    at_ms: int


@dataclass
class _Plan:
    request_id: str
    ops: list[PlanOp]


class PlanUndoLedger:
    """The ops of approved plans as they landed, by plan id (in memory, at most
    ``ReceiptLimits.MAX_UNDO_RECORDS`` undoable ops; past that an op records ``cap``)."""

    def __init__(self, *, clock_ms: Callable[[], int] | None = None) -> None:
        self._clock_ms = clock_ms or (lambda: int(time.time() * 1000))
        #: When this backend started keeping the ledger: anything before it was lost.
        self.started_ms = self._clock_ms()
        self._plans: dict[str, _Plan] = {}
        self._undoable = 0
        self._seq = 0
        self._lock = threading.Lock()

    def observer(self, plan_id: str, request_id: str) -> Callable[[Mapping[str, Any]], None]:
        """The engine's ``_op_observer`` while ``plan_id`` runs (one hash budget per call)."""
        with self._lock:
            self._plans.setdefault(plan_id, _Plan(request_id, []))
        budget = HashBudget.per_call()

        def observe(event: Mapping[str, Any]) -> None:
            recorded = _undo_of(event)
            if recorded is None:
                return
            kind, action, path, original = recorded
            at_ms = self._clock_ms()
            with self._lock:
                capped = self._undoable >= ReceiptLimits.MAX_UNDO_RECORDS
            reason: UndoReason | None
            if capped:
                fingerprint, reason = None, "cap"
            else:
                capture = capture_undo_fingerprint(Path(path), budget)
                fingerprint, reason = capture.fingerprint, capture.reason
            spec = UndoSpec(action=action, path=path, original=original, fingerprint=fingerprint,
                            until_ms=at_ms + UNDO_WINDOW_MS, not_undoable=reason)
            with self._lock:
                self._seq += 1
                self._plans[plan_id].ops.append(PlanOp(new_op_id(), self._seq, kind, spec, at_ms))
                if reason is None:
                    self._undoable += 1

        return observe

    def plan(self, plan_id: str) -> tuple[str, list[PlanOp]] | None:
        """(the request that applied it, its ops newest first), or None if never seen."""
        with self._lock:
            entry = self._plans.get(plan_id)
            return None if entry is None else (entry.request_id, sorted(entry.ops, key=lambda op: -op.seq))

    def forget(self, plan_id: str, op_id: str) -> None:
        """An op that was undone can't be undone again."""
        with self._lock:
            entry = self._plans.get(plan_id)
            if entry is None:
                return
            before = len(entry.ops)
            entry.ops = [op for op in entry.ops if op.op_id != op_id]
            if len(entry.ops) < before:
                self._undoable = max(0, self._undoable - 1)


def _refusal(refused: PathRefused) -> UndoReason:
    return "blocked" if refused.error.context.get("reason") == BLOCKED_REASON else "outside_roots"


def _undo_of(event: Mapping[str, Any]) -> tuple[FileOpKind, UndoAction, str, str | None] | None:
    """(kind, undo action, where the item is now, where undo puts it) for one change."""
    phase, op = event.get("phase"), event.get("op")
    if phase == "after_overwrite_cleanup" and event.get("trashed_to"):
        return "trash", "put_back", str(event["trashed_to"]), str(event["path"])
    if phase != "after_mutation":
        return None
    if op in ("move", "rename") and event.get("dest"):
        return op, "move_back", str(event["dest"]), str(event["src"])  # type: ignore[return-value]
    if op == "copy" and event.get("dest"):
        return "copy", "to_trash", str(event["dest"]), None
    if op == "delete" and event.get("trashed_to"):
        return "trash", "put_back", str(event["trashed_to"]), str(event["src"])
    return None


class UndoEngine:
    """``FileUndoPort`` on the files engine (D-05). Every act holds ``FileChanges.lock``."""

    def __init__(self, changes: FileChanges) -> None:
        self._changes = changes

    # -- FileUndoPort ---------------------------------------------------------------

    def undo(self, spec: UndoSpec, *, now_ms: int, task_id: str, op_id: str) -> UndoAttempt:
        with self._changes.lock:
            try:
                return self._undo(spec, now_ms=now_ms)
            except PermissionError:
                return UndoAttempt("failed", failure="permission")
            except OSError as exc:
                failure: UndoFailure = "disk_full" if exc.errno in (errno.ENOSPC, errno.EDQUOT) else "io"
                return UndoAttempt("failed", failure=failure)

    def quick_check_many(self, specs: Sequence[tuple[str, UndoSpec]], *, now_ms: int,
                         budget_s: float) -> dict[str, UndoCheck]:
        """Advisory (no lock, no content read): steps 1, 2 and 4 plus ``quick_matches``."""
        deadline = time.monotonic() + budget_s
        checks: dict[str, UndoCheck] = {}
        for key, spec in specs:
            if time.monotonic() > deadline:
                checks[key] = UndoCheck("unknown")
                continue
            try:
                problem = self._precheck(spec, now_ms=now_ms, full=False)
            except PermissionError:
                problem = "blocked"
            checks[key] = UndoCheck("available") if problem is None else UndoCheck("unavailable", problem)
        return checks

    # -- the checks (fixed order: the reported reason is the most useful one) -------

    def _current(self, spec: UndoSpec) -> Path | UndoReason:
        if spec.action == "put_back":
            current = Path(spec.path)
            folders = {Path(os.path.realpath(folder)) for folder in
                       self._changes.engine._trash_directory_candidates(src_path=Path(spec.original or "/"))}
            if Path(os.path.realpath(current.parent)) not in folders or not os.path.lexists(current):
                return "changed"
            return current
        if not os.path.lexists(spec.path):
            return "changed"
        try:
            return self._changes.item_path(spec.path)
        except PathRefused as refused:
            return _refusal(refused)
        except ValueError:
            return "outside_roots"

    def _original(self, spec: UndoSpec) -> Path | UndoReason:
        assert spec.original is not None
        try:
            original = self._changes.path(spec.original, exists=False)
        except PathRefused as refused:
            return _refusal(refused)
        except ValueError:
            return "outside_roots"
        if not original.parent.is_dir() or original.parent.is_symlink():
            return "changed"
        if os.path.lexists(original):
            return "occupied"
        return original

    def _precheck(self, spec: UndoSpec, *, now_ms: int, full: bool) -> UndoReason | None:
        if spec.not_undoable is not None:
            return spec.not_undoable
        if now_ms > spec.until_ms:
            return "expired"
        current = self._current(spec)
        if isinstance(current, str):
            return current
        assert spec.fingerprint is not None
        same = verify_full(current, spec.fingerprint) if full else quick_matches(current, spec.fingerprint)
        if not same:
            return "changed"
        if spec.original is not None:
            original = self._original(spec)
            if isinstance(original, str):
                return original
        return None

    def _undo(self, spec: UndoSpec, *, now_ms: int) -> UndoAttempt:
        problem = self._precheck(spec, now_ms=now_ms, full=True)
        if problem is not None:
            return UndoAttempt("cant_undo", reason=problem)
        current = self._current(spec)
        assert isinstance(current, Path) and spec.fingerprint is not None
        identity = (spec.fingerprint.dev, spec.fingerprint.ino)
        engine = self._changes.engine
        try:
            if spec.action == "to_trash":
                return UndoAttempt("undone", trashed_to=str(engine._move_path_to_trash(current)))
            original = self._original(spec)
            assert isinstance(original, Path)
            if spec.action == "move_back":
                engine._apply_move_rename(
                    op_kind="move", src_path=current, dest_path=original, overwrite_policy_raw="fail",
                    dry_run=False, verify_after=True, operation_index=0, results=[],
                    expect_identity=identity)
            else:
                engine._put_back_from_trash(current, original, expect_identity=identity)
        except FileChangedError:
            return UndoAttempt("cant_undo", reason="changed")
        except FileExistsError:
            return UndoAttempt("cant_undo", reason="occupied")
        except PathRefused:
            return UndoAttempt("cant_undo", reason="blocked")
        except _GuardStop:
            # A protected location (Ruling 81a) or a link: an undo never carries the original
            # card's Touch ID, so it is refused like any other change there.
            return UndoAttempt("cant_undo", reason="blocked")
        except _OpError as stop:
            text = str(stop).lower()
            return UndoAttempt("cant_undo", reason="occupied" if "exist" in text else "changed")
        return UndoAttempt("undone")


_REVERSE_REFUSALS: Final = (
    ("changed after", "changed"), ("now contains another item", "occupied"),
    ("unknown or expired", "expired"),
)


def _reverse(changes: FileChanges, token: str) -> tuple[str, str | None]:
    """A direct change's undo through the files tool's own ``reverse`` (owner-initiated)."""
    try:
        with changes.lock:
            changes.reverse(token)
        return "undone", None
    except PathRefused as refused:
        return "cant_undo", _refusal(refused)
    except _GuardStop:
        return "cant_undo", "blocked"
    except PermissionError:
        return "failed", "permission"
    except ValueError as refused:
        text = str(refused).lower()
        return "cant_undo", next((reason for marker, reason in _REVERSE_REFUSALS if marker in text), "changed")
    except OSError:
        return "failed", "io"


def _external(step: ExternalUndo) -> PlanUndoResult:
    try:
        outcome, reason = step.undo()
    except PermissionError:
        return PlanUndoResult(step.name, "failed", "permission")
    except Exception:  # never fail the rewind: what it touched is reported kept
        return PlanUndoResult(step.name, "failed", "io")
    return PlanUndoResult(step.name, outcome, reason)


def undo_since(changes: FileChanges, *, since_ms: int, tokens: Sequence[str],
               proposed_plans: Sequence[str], request_ids: frozenset[str],
               now_ms: int, external: Sequence[ExternalUndo] = ()) -> list[PlanUndoResult]:
    """``RewindUndoPort``: everything newest first by when it landed, another engine's
    changes (``external``: a VM run's landings) in their turn."""
    ledger, results = changes.plan_undo, []
    restarted = since_ms < ledger.started_ms
    items: list[tuple[int, int, str, Any]] = []  # (landed ms, order, kind, what)
    for order, token in enumerate(tokens):
        record = changes.undo.records.get(token)
        if record is None:
            results.append(PlanUndoResult("a file change", "cant_undo", "restarted" if restarted else "expired"))
            continue
        items.append((record.created_ms, -order, "token", (token, record.original or record.path)))
    plans = {plan_id: ledger.plan(plan_id) for plan_id in dict.fromkeys(proposed_plans)}
    for plan_id, found in plans.items():
        if found is None:
            if restarted:  # applied before this backend started (or never): say so
                results.append(PlanUndoResult("its approved changes", "cant_undo", "restarted"))
            continue
        request_id, ops = found
        if request_id not in request_ids:
            if ops:
                results.append(PlanUndoResult("its approved changes", "cant_undo", "not_this_run"))
            continue
        items.extend((op.at_ms, op.seq, "op", (plan_id, request_id, op)) for op in ops if op.at_ms >= since_ms)
    items.extend((step.at_ms, -order, "external", step) for order, step in enumerate(external)
                 if step.at_ms >= since_ms)
    for _at, _order, kind, what in sorted(items, key=lambda item: (item[0], item[1]), reverse=True):
        if kind == "external":
            results.append(_external(what))
            continue
        if kind == "token":
            token, place = what
            outcome, reason = _reverse(changes, token)
            results.append(PlanUndoResult(Path(place).name, outcome, reason))  # type: ignore[arg-type]
            continue
        plan_id, request_id, op = what
        attempt = changes.undo_engine.undo(op.spec, now_ms=now_ms, task_id=request_id, op_id=op.op_id)
        name = Path(op.spec.original or op.spec.path).name
        if attempt.outcome == "undone":
            ledger.forget(plan_id, op.op_id)
            results.append(PlanUndoResult(name, "undone"))
        elif attempt.outcome == "cant_undo":
            results.append(PlanUndoResult(name, "cant_undo", attempt.reason))
        else:
            results.append(PlanUndoResult(name, "failed", attempt.failure))
    return results


__all__ = ["PlanOp", "PlanUndoLedger", "UndoEngine", "undo_since"]
