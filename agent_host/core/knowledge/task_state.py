"""L2 Durable Task State for agent runs (Session 7, spec §5 L2, §11; ADR-0010).

Extends Session 1's in-memory checkpoints: every checkpoint becomes a versioned, encrypted
``TaskCheckpoint`` (compare-and-swap on ``state_version``) whose native conversation (complete
Gemini Contents with thought signatures) sits in L4 as ``CONTINUATION`` evidence. After a crash
or restart, runs that were working come back resumable with exactly that history; a tool call
whose result was never recorded is reported as outcome unknown, never re-run automatically.

Nothing here carries access: grants, Full Access, host tickets and approvals reset as today.
Rewinding a run never erases bills, audit events or effects that already happened elsewhere.
"""

from __future__ import annotations

import asyncio
import hashlib
import logging
import threading
import time
from collections.abc import Callable
from typing import Any, Final, Protocol

from agent_host.contracts.ports.memory_arch import (
    EvidenceArchivePort, StaleVersionError, TaskCheckpointStorePort,
)
from agent_host.contracts.ports.run_durability import (
    CheckpointMark, RestoredRun, RunDurableState,
)
from agent_host.contracts.types.memory_arch import (
    ContinuationStamp, EvidenceKind, RunIdentity, TaskCheckpoint,
)

logger = logging.getLogger(__name__)
OWNER_ID: Final = "owner"


class ContinuationCodec(Protocol):
    @property
    def format(self) -> str: ...

    def encode(self, history: list[Any], *, model: str) -> bytes: ...

    def decode(self, data: bytes, *, model: str) -> list[Any]: ...

    def pending_calls(self, history: list[Any]) -> list[str]: ...


class RunDurability:
    """Implements ``RunDurabilityPort``."""

    def __init__(self, store: TaskCheckpointStorePort, archive: EvidenceArchivePort,
                 codec: ContinuationCodec, *,
                 clock_ms: Callable[[], int] = lambda: time.time_ns() // 1_000_000,
                 default_model: Callable[[], str] = lambda: "") -> None:
        self._store, self._archive, self._codec = store, archive, codec
        self._clock, self._default_model = clock_ms, default_model
        self._lock = threading.Lock()
        self._pending: dict[str, RunDurableState] = {}     # newest state per run (coalesced)
        self._finished: list[str] = []
        self._versions: dict[str, int] = {}
        self.failures = 0

    # -- intake (the run loop; memory only) ----------------------------------------

    def on_checkpoint(self, state: RunDurableState) -> None:
        with self._lock:
            self._pending[state.run_id] = state

    def on_finish(self, run_id: str) -> None:
        with self._lock:
            self._finished.append(run_id)

    # -- persistence (worker thread) ----------------------------------------------------

    async def flush(self) -> int:
        with self._lock:
            pending, self._pending = list(self._pending.values()), {}
            finished, self._finished = self._finished, []
        if not pending and not finished:
            return 0
        return await asyncio.to_thread(self._write, pending, finished)

    def flush_now(self) -> int:
        with self._lock:
            pending, self._pending = list(self._pending.values()), {}
            finished, self._finished = self._finished, []
        return self._write(pending, finished)

    def _write(self, pending: list[RunDurableState], finished: list[str]) -> int:
        written = 0
        for state in pending:
            if state.run_id in finished:
                continue          # it finished before its last checkpoint was written
            try:
                self._commit(state)
                written += 1
            except Exception as exc:
                self.failures += 1
                logger.warning("run checkpoint not stored: %s", type(exc).__name__)
        for run_id in finished:
            try:
                self._store.set_status(run_id, "finished")
            except Exception as exc:
                logger.warning("run end not stored: %s", type(exc).__name__)
        return written

    def _commit(self, state: RunDurableState) -> None:
        history = list(state.history)
        model = state.model or self._default_model()
        if not model:
            raise ValueError("a continuation needs the model it belongs to")
        data = self._codec.encode(history, model=model)
        ref = self._archive.put(scope=state.scope, kind=EvidenceKind.CONTINUATION, data=data,
                                media_type="application/json")
        for _attempt in range(2):
            expected = self._versions.get(state.run_id)
            if expected is None:
                latest = self._store.latest(state.run_id)
                expected = latest.identity.state_version if latest is not None else 0
            checkpoint = TaskCheckpoint(
                identity=RunIdentity(OWNER_ID, _workspace_of(state.scope), state.run_id,
                                     intent_revision=state.intent_revision,
                                     state_version=expected),
                scope=state.scope,
                label=state.checkpoints[-1].label if state.checkpoints else "Started",
                step=state.step, created_ms=self._clock(), last_event_seq=state.last_seq,
                steering_revision=state.intent_revision, continuation=ref,
                continuation_stamp=ContinuationStamp("gemini", model, self._codec.format, "1"),
                history_len=len(history), attempts=state.attempts,
                session_id=state.session_id or "", spec_json=state.spec_json,
                checkpoint_ids=tuple(m.checkpoint for m in state.checkpoints),
                checkpoint_history_lens=tuple(m.history_len for m in state.checkpoints),
                background=state.background, lead_session=state.lead_session,
                completed_nodes=tuple(f"{m.checkpoint}:{m.step}:{m.created_ms}:"
                                      f"{_label_digest(m.label)}" for m in state.checkpoints))
            try:
                self._versions[state.run_id] = self._store.commit(checkpoint,
                                                                  expected_version=expected)
                return
            except StaleVersionError:
                self._versions.pop(state.run_id, None)   # reload and retry once
        raise StaleVersionError("run checkpoint version kept moving")

    # -- restore (startup) ---------------------------------------------------------------

    def restorable(self) -> list[RestoredRun]:
        out: list[RestoredRun] = []
        for run_id in self._store.runs_with_status("working"):
            checkpoint = self._store.latest(run_id)
            if checkpoint is None:
                continue
            history: list[Any] | None = None
            note = ""
            pending: tuple[str, ...] = ()
            stamp = checkpoint.continuation_stamp
            if checkpoint.continuation is None or stamp is None:
                note = "no saved conversation"
            else:
                data = self._archive.get(checkpoint.continuation.evidence_id,
                                         scopes=(checkpoint.scope,))
                if data is None:
                    note = "the saved conversation is no longer available"
                else:
                    try:
                        history = self._codec.decode(data, model=stamp.model)
                        pending = tuple(self._codec.pending_calls(history))
                    except Exception as exc:
                        note = f"the saved conversation couldn't be used ({type(exc).__name__})"
            marks = tuple(
                CheckpointMark(checkpoint=cid, step=_mark_field(done, 1),
                               label="", created_ms=_mark_field(done, 2), history_len=length)
                for cid, length, done in zip(checkpoint.checkpoint_ids,
                                             checkpoint.checkpoint_history_lens,
                                             checkpoint.completed_nodes))
            out.append(RestoredRun(run_id=run_id, spec_json=checkpoint.spec_json,
                                   attempts=checkpoint.attempts,
                                   session_id=checkpoint.session_id or None,
                                   step=checkpoint.step,
                                   intent_revision=checkpoint.identity.intent_revision,
                                   checkpoints=marks, history=history, pending_calls=pending,
                                   note=note, background=checkpoint.background,
                                   lead_session=checkpoint.lead_session))
        return out

    def mark_restored(self, run_id: str) -> None:
        self._store.set_status(run_id, "restored")


def _workspace_of(scope: str) -> str:
    return scope.split(":", 1)[1] if scope.startswith("project:") else "general"


def _label_digest(label: str) -> str:
    return hashlib.sha256(label.encode("utf-8")).hexdigest()[:8]


def _mark_field(done: str, index: int) -> int:
    parts = done.split(":")
    try:
        return int(parts[index])
    except (IndexError, ValueError):
        return 0


def interruption_note(pending: tuple[str, ...]) -> str:
    """What a restored run is told after Session 1's resume note (plain words)."""
    base = "(The app closed while you were working.)"
    if not pending:
        return base
    names = ", ".join(dict.fromkeys(pending))
    return (f"(The app closed while you were working. These steps had started but their "
            f"results were never recorded: {names}. Their outcome is unknown: check what "
            "actually happened, for example by reading the files or listing what exists, "
            "before doing any of them again.)")
