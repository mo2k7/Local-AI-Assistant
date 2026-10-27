from __future__ import annotations

from collections.abc import Callable, Sequence
from dataclasses import dataclass
from typing import Literal, Protocol

from agent_host.contracts.types.receipts import UndoFailure, UndoReason, UndoSpec

@dataclass(frozen=True)
class UndoCheck:
    state: Literal["available", "unavailable", "unknown"]
    reason: UndoReason | None = None


@dataclass(frozen=True)
class UndoAttempt:
    outcome: Literal["undone", "cant_undo", "failed"]
    reason: UndoReason | None = None        # with cant_undo
    failure: UndoFailure | None = None      # with failed
    trashed_to: str | None = None           # to_trash actions


class FileUndoPort(Protocol):
    """Undo on the files engine (D-05). Synchronous; call from a worker thread."""

    def quick_check_many(self, specs: Sequence[tuple[str, UndoSpec]], *, now_ms: int,
                         budget_s: float) -> dict[str, UndoCheck]: ...
    def undo(self, spec: UndoSpec, *, now_ms: int, task_id: str, op_id: str) -> UndoAttempt: ...


#: Why an approved plan's op couldn't be undone, beyond ``UndoReason`` / ``UndoFailure``:
#: "restarted" (the backend restarted since the change: tonight's ledger is in memory),
#: "not_this_run" (another task applied that plan).
PlanUndoProblem = Literal["restarted", "not_this_run"]


PlanUndoOutcome = Literal["undone", "cant_undo", "failed"]


@dataclass(frozen=True)
class PlanUndoResult:
    """One op of an approved plan after an owner's undo (a rewind), newest first."""

    name: str  # the item's display name (no folders, no content)
    outcome: PlanUndoOutcome
    reason: str | None = None  # UndoReason, UndoFailure or PlanUndoProblem


@dataclass(frozen=True)
class ExternalUndo:
    """Another engine's change in the same rewind (a VM edit run's landing): undone in its
    turn, newest first together with the files engine's own. ``undo`` does the re-checked
    reversal itself and says how it went (an exception counts as failed)."""

    at_ms: int  # when it landed (epoch ms)
    name: str  # display name (no folders, no content)
    undo: Callable[[], tuple[PlanUndoOutcome, str | None]]


class RewindUndoPort(Protocol):
    """An owner's rewind: undo, newest first by when each landed, the direct changes
    (``tokens``) and the approved plans a task made since ``since_ms`` (each op re-checked,
    FileUndoPort). ``proposed_plans`` are the plans the task proposed since then: one the
    undo side no longer knows is reported ``restarted`` when the backend started after
    ``since_ms``, never silently dropped."""

    def undo_since(self, *, since_ms: int, tokens: Sequence[str], proposed_plans: Sequence[str],
                   request_ids: frozenset[str], now_ms: int,
                   external: Sequence[ExternalUndo] = ()) -> list[PlanUndoResult]: ...
