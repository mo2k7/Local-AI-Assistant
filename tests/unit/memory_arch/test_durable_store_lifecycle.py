"""arch.db durable-runs lifecycle (Session 1's store audit, 2026-10-27; the class of the outbox
bug: state that wedges or grows across restarts). Every record startup reads is released; a
run that works again is crash-safe again; checkpoint writes land in order, last event wins;
superseded and finished runs' data doesn't accumulate forever."""

from __future__ import annotations

import asyncio
import threading
import time
from pathlib import Path
from types import SimpleNamespace

import pytest
from google.genai import types

from agent_host.adapters.llm.gemini_continuation import GeminiContinuationCodec
from agent_host.adapters.storage.arch_store import ArchStore
from agent_host.contracts.ports.run_durability import CheckpointMark, RunDurableState
from agent_host.contracts.types.memory_arch import EvidenceKind
from agent_host.core.knowledge import task_state
from agent_host.core.knowledge.task_state import RunDurability

RUN, OTHER = "run-" + "1" * 32, "run-" + "2" * 32
DAY_MS = 86_400_000


def _history(n: int = 1) -> list[types.Content]:
    return [types.Content(role="user", parts=[types.Part.from_text(text=f"Step {i}")])
            for i in range(n)]


def _state(step: int, run_id: str = RUN) -> RunDurableState:
    marks = tuple(CheckpointMark(f"ckpt-{n:04d}", n, f"Step {n}", 1000 + n, n)
                  for n in range(1, step + 1))
    return RunDurableState(run_id=run_id, spec_json='{"task": "t"}', model="gemini-3.6-flash",
                           scope="general", step=step, attempts=1, session_id="chat-1",
                           intent_revision=0, last_seq=step, checkpoints=marks,
                           history=tuple(_history(step)))


@pytest.fixture
def store(tmp_path: Path) -> ArchStore:
    return ArchStore(tmp_path / "mem", key=b"l" * 32)


def _continuations(store: ArchStore) -> int:
    return int(store._read("SELECT COUNT(*) AS n FROM evidence WHERE kind=?",
                           (EvidenceKind.CONTINUATION.value,))[0]["n"])


def _status(store: ArchStore, run_id: str) -> str | None:
    rows = store._read("SELECT status FROM task_runs WHERE run_id=?", (run_id,))
    return rows[0]["status"] if rows else None


# -- 1. startup releases every record it reads ------------------------------------------


def test_a_record_that_cant_come_back_is_released_not_reread_every_start(store):
    from agent_host.composition import MemoryArchServices, _wire_durable_runs

    durable = RunDurability(store, store, GeminiContinuationCodec())
    durable.on_checkpoint(_state(1, RUN))
    durable.on_checkpoint(_state(2, OTHER))           # a different conversation from RUN's
    durable.flush_now()
    with store._write() as conn:                      # RUN's saved conversation is gone
        latest = store.latest(RUN)
        conn.execute("DELETE FROM evidence WHERE evidence_id=?",
                     (latest.continuation.evidence_id,))

    class Runs:
        def restore(self, records):                   # RunManager skips a record without history
            return [r.run_id for r in records if r.history is not None]

        def set_durability(self, _durable):
            pass

    services = MemoryArchServices(store=None, gemini_client=None)
    _wire_durable_runs(services, store=store, runs=Runs(), gemini=SimpleNamespace(model_name="m"))
    assert store.runs_with_status("working") == []
    assert _status(store, OTHER) == "restored" and _status(store, RUN) == "lost"
    assert RunDurability(store, store, GeminiContinuationCodec()).restorable() == []


# -- 2. a run that works again is crash-safe again ----------------------------------------


@pytest.mark.parametrize("left_as", ["finished", "restored"])
def test_a_resumed_or_rewound_run_is_working_again(store, left_as):
    durable = RunDurability(store, store, GeminiContinuationCodec())
    durable.on_checkpoint(_state(1))
    durable.flush_now()
    store.set_status(RUN, left_as)
    durable.on_checkpoint(_state(2))                  # resumed, or rewound and going again
    durable.flush_now()
    assert store.runs_with_status("working") == [RUN]


# -- 3. ordered writes, last event wins ---------------------------------------------------


def test_a_checkpoint_then_its_finish_ends_finished(store):
    durable = RunDurability(store, store, GeminiContinuationCodec())
    durable.on_checkpoint(_state(1))
    durable.flush_now()
    durable.on_checkpoint(_state(2))
    durable.on_finish(RUN)                            # the finish is the newer event
    durable.flush_now()
    assert _status(store, RUN) == "finished"


def test_a_finish_then_a_new_checkpoint_is_a_reopen(store):
    durable = RunDurability(store, store, GeminiContinuationCodec())
    durable.on_checkpoint(_state(1))
    durable.on_finish(RUN)
    durable.on_checkpoint(_state(2))                  # rewound after it ended: working again
    durable.flush_now()
    assert _status(store, RUN) == "working" and store.latest(RUN).step == 2


def test_two_flushes_never_overlap_so_a_stale_checkpoint_cant_land_after_the_finish(store):
    durable = RunDurability(store, store, GeminiContinuationCodec())
    durable.on_checkpoint(_state(1))
    durable.flush_now()
    real_commit = store.commit
    entered = threading.Event()

    def slow_commit(checkpoint, *, expected_version):
        entered.set()
        time.sleep(0.3)                               # the pump's write still running…
        return real_commit(checkpoint, expected_version=expected_version)

    store.commit = slow_commit                        # type: ignore[method-assign]

    async def scenario():
        durable.on_checkpoint(_state(2))
        first = asyncio.create_task(durable.flush())  # the pump takes the checkpoint
        await asyncio.to_thread(entered.wait, 2)
        durable.on_finish(RUN)                        # …stop() flushes the finish meanwhile
        await asyncio.gather(first, durable.flush())

    asyncio.run(scenario())
    assert _status(store, RUN) == "finished"


# -- 4. retention -------------------------------------------------------------------------


def test_superseded_checkpoints_take_their_saved_conversations_with_them(store):
    durable = RunDurability(store, store, GeminiContinuationCodec())
    for step in range(1, 26):
        durable.on_checkpoint(_state(step))
        durable.flush_now()
    assert _continuations(store) <= task_state.KEEP_CONTINUATIONS
    [restored] = RunDurability(store, store, GeminiContinuationCodec()).restorable()
    assert restored.step == 25 and len(restored.history) == 25      # the newest still restores


def test_a_finished_run_is_purged_after_its_retention_and_not_before(store):
    now = {"ms": 1_000 * DAY_MS}
    durable = RunDurability(store, store, GeminiContinuationCodec(), clock_ms=lambda: now["ms"])
    durable.on_checkpoint(_state(3))
    durable.on_checkpoint(_state(2, OTHER))
    durable.flush_now()
    store.record_event(RUN, 1, "step", now["ms"], "d")
    durable.on_finish(RUN)
    durable.flush_now()
    now["ms"] += task_state.FINISHED_RETENTION_MS - DAY_MS
    durable.flush_now()
    assert store.latest(RUN) is not None                       # within retention: kept
    now["ms"] += 2 * DAY_MS
    durable.on_checkpoint(_state(3, OTHER))                     # any later write sweeps
    durable.flush_now()
    assert store.latest(RUN) is None and _status(store, RUN) is None
    assert store.last_event_seq(RUN) == 0
    assert store.latest(OTHER) is not None and _status(store, OTHER) == "working"
    assert _continuations(store) <= task_state.KEEP_CONTINUATIONS   # only OTHER's remain


def test_a_checkpoint_that_cant_be_committed_leaves_no_orphan_conversation(store):
    from agent_host.contracts.ports.memory_arch import StaleVersionError

    durable = RunDurability(store, store, GeminiContinuationCodec())

    def always_stale(checkpoint, *, expected_version):
        raise StaleVersionError("moved")

    store.commit = always_stale                                 # type: ignore[method-assign]
    durable.on_checkpoint(_state(1))
    durable.flush_now()
    assert durable.failures == 1 and _continuations(store) == 0


def test_a_conversation_two_checkpoints_share_is_kept_while_either_needs_it(store):
    """Saved conversations are content-addressed: two runs that start the same task (Best-of-N
    variants) share one; pruning or purging one run never takes the other's."""
    now = {"ms": 1_000 * DAY_MS}
    durable = RunDurability(store, store, GeminiContinuationCodec(), clock_ms=lambda: now["ms"])
    durable.on_checkpoint(_state(1, RUN))
    durable.on_checkpoint(_state(1, OTHER))           # the same history: one shared row
    durable.flush_now()
    assert store.latest(RUN).continuation.evidence_id == \
        store.latest(OTHER).continuation.evidence_id
    for step in range(2, 6):                          # RUN moves on: its old versions pruned
        durable.on_checkpoint(_state(step, RUN))
        durable.flush_now()
    durable.on_finish(RUN)
    durable.flush_now()
    now["ms"] += task_state.FINISHED_RETENTION_MS + DAY_MS
    durable.on_checkpoint(_state(1, OTHER))           # a write that sweeps RUN away
    durable.flush_now()
    assert store.latest(RUN) is None
    [restored] = RunDurability(store, store, GeminiContinuationCodec()).restorable()
    assert restored.run_id == OTHER and restored.history is not None and restored.note == ""


def test_an_older_store_is_migrated_and_its_shared_conversations_are_protected(tmp_path):
    """A v1 file (no continuation column) gets the column filled from its checkpoints."""
    import sqlite3

    first = ArchStore(tmp_path / "mem", key=b"l" * 32)
    durable = RunDurability(first, first, GeminiContinuationCodec())
    durable.on_checkpoint(_state(1, RUN))
    durable.flush_now()
    evidence_id = first.latest(RUN).continuation.evidence_id
    first._conn.close()
    conn = sqlite3.connect(tmp_path / "mem" / "arch.db")      # make it look like a v1 file
    conn.execute("UPDATE task_checkpoints SET continuation_id=NULL")
    conn.execute("UPDATE arch_schema SET version=1")
    conn.commit()
    conn.close()
    again = ArchStore(tmp_path / "mem", key=b"l" * 32)
    assert again.schema_version() == again.SCHEMA_VERSION == 2
    assert again._read("SELECT continuation_id FROM task_checkpoints WHERE run_id=?",
                       (RUN,))[0]["continuation_id"] == evidence_id
