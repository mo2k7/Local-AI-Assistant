from __future__ import annotations

from collections.abc import Sequence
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
