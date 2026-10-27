"""Durable runs (Session 7, spec §11; ADR-0010): what the run manager hands to L2.

``RunManager(durable=...)`` (Session 1) calls ``on_checkpoint`` from its emit path when a
``CHECKPOINT`` event goes out and ``on_finish`` after ``FINISHED``. Both only enqueue; the
implementation persists from its own async flush, so the run loop never waits on disk.
At startup ``restorable()`` returns the runs that were working when the app quit.
"""

from __future__ import annotations

from dataclasses import dataclass
from typing import Any, Protocol


@dataclass(frozen=True)
class CheckpointMark:
    checkpoint: str
    step: int
    label: str
    created_ms: int
    history_len: int


@dataclass(frozen=True)
class RunDurableState:
    run_id: str
    spec_json: str                 # RunSpec.to_wire() as JSON
    model: str                     # the model the run's continuation belongs to
    scope: str                     # MemoryScope.wire of the run's workspace
    step: int
    attempts: int                  # Session 1: prompt attempts (run_prompt_id)
    session_id: str | None
    intent_revision: int
    last_seq: int
    checkpoints: tuple[CheckpointMark, ...]
    history: tuple[Any, ...]       # a copy of the orchestrator's types.Content list
    background: bool = False
    lead_session: str = ""


@dataclass(frozen=True)
class RestoredRun:
    run_id: str
    spec_json: str
    attempts: int
    session_id: str | None
    step: int
    intent_revision: int
    checkpoints: tuple[CheckpointMark, ...]
    history: list[Any] | None      # None when the stored continuation can't be used
    pending_calls: tuple[str, ...]  # tool calls with no recorded result: outcome unknown
    note: str                      # why history is missing, when it is
    background: bool = False
    lead_session: str = ""


class RunDurabilityPort(Protocol):
    def on_checkpoint(self, state: RunDurableState) -> None: ...

    def on_finish(self, run_id: str) -> None: ...

    def restorable(self) -> list[RestoredRun]: ...

    def mark_restored(self, run_id: str) -> None: ...
