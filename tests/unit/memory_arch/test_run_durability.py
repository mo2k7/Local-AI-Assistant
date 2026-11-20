"""L2 durable runs: checkpoints survive a restart with exact native history; unknown outcomes
are flagged, never re-run; versions are fenced (spec §11, test matrix §23B/§23G)."""

from __future__ import annotations

import asyncio
from pathlib import Path

import pytest
from google.genai import types

from agent_host.adapters.llm.gemini_continuation import GeminiContinuationCodec
from agent_host.adapters.storage.arch_store import ArchStore
from agent_host.contracts.ports.memory_arch import StaleVersionError
from agent_host.contracts.ports.run_durability import CheckpointMark, RunDurableState
from agent_host.contracts.types.memory_arch import EvidenceKind
from agent_host.core.knowledge.task_state import RunDurability, interruption_note

RUN = "run-" + "1" * 32
SIG = bytes(range(64))


def _history(pending: bool = False) -> list[types.Content]:
    history = [
        types.Content(role="user", parts=[types.Part.from_text(text="Tidy my Downloads")]),
        types.Content(role="model", parts=[types.Part(
            function_call=types.FunctionCall(name="files", args={"action": "find"}),
            thought_signature=SIG)]),
    ]
    if not pending:
        history.append(types.Content(role="user", parts=[types.Part(
            function_response=types.FunctionResponse(name="files", response={"ok": True}))]))
    return history


def _state(step: int, history: list[types.Content], *, attempts: int = 1,
           model: str = "gemini-3.6-flash", run_id: str = RUN) -> RunDurableState:
    marks = tuple(CheckpointMark(f"ckpt-{n:04d}", n, f"Step {n}", 1000 + n, n * 2)
                  for n in range(1, step + 1))
    return RunDurableState(run_id=run_id, spec_json='{"task": "Tidy my Downloads"}', model=model,
                           scope="project:home", step=step, attempts=attempts,
                           session_id="chat-7", intent_revision=2, last_seq=step * 3,
                           checkpoints=marks, history=tuple(history))


@pytest.fixture
def store(tmp_path: Path) -> ArchStore:
    return ArchStore(tmp_path / "mem", key=b"d" * 32)


def test_a_restart_restores_the_exact_native_history_and_attempts(store, tmp_path):
    durable = RunDurability(store, store, GeminiContinuationCodec(), clock_ms=lambda: 5)
    durable.on_checkpoint(_state(1, _history()[:1]))
    durable.on_checkpoint(_state(2, _history(), attempts=3))     # coalesced: newest wins
    assert asyncio.run(durable.flush()) == 1
    # A new process: a fresh store object and service read what the old one wrote.
    reopened = ArchStore(tmp_path / "mem", key=b"d" * 32)
    [restored] = RunDurability(reopened, reopened, GeminiContinuationCodec()).restorable()
    assert restored.run_id == RUN and restored.attempts == 3 and restored.session_id == "chat-7"
    assert restored.intent_revision == 2 and restored.step == 2
    assert [c.model_dump(exclude_none=True) for c in restored.history] == \
        [c.model_dump(exclude_none=True) for c in _history()]
    assert restored.history[1].parts[0].thought_signature == SIG
    assert [(m.checkpoint, m.history_len, m.step, m.created_ms) for m in restored.checkpoints] \
        == [("ckpt-0001", 2, 1, 1001), ("ckpt-0002", 4, 2, 1002)]
    assert restored.pending_calls == () and restored.note == ""


def test_a_tool_call_without_a_result_is_unknown_and_never_rerun(store):
    durable = RunDurability(store, store, GeminiContinuationCodec())
    durable.on_checkpoint(_state(1, _history(pending=True)))
    durable.flush_now()
    [restored] = durable.restorable()
    assert restored.pending_calls == ("files",)
    note = interruption_note(restored.pending_calls)
    assert "outcome is unknown" in note and "before doing any of them again" in note
    assert "files" in note
    assert interruption_note(()) == "(The app closed while you were working.)"


def test_finished_and_restored_runs_are_not_restored_again(store):
    durable = RunDurability(store, store, GeminiContinuationCodec())
    other = "run-" + "2" * 32
    durable.on_checkpoint(_state(1, _history()))
    durable.on_checkpoint(_state(1, _history(), run_id=other))
    durable.flush_now()
    durable.on_finish(other)
    durable.flush_now()
    assert [r.run_id for r in durable.restorable()] == [RUN]
    durable.mark_restored(RUN)
    assert durable.restorable() == []


def test_a_run_that_ends_before_its_checkpoint_is_written_is_not_resurrected(store):
    durable = RunDurability(store, store, GeminiContinuationCodec())
    durable.on_checkpoint(_state(1, _history()))
    durable.on_finish(RUN)
    durable.flush_now()
    assert durable.restorable() == []


def test_a_different_model_never_reuses_the_stored_continuation(store):
    durable = RunDurability(store, store, GeminiContinuationCodec())
    durable.on_checkpoint(_state(1, _history(), model="gemini-3.6-flash"))
    durable.flush_now()
    latest = store.latest(RUN)
    assert latest.continuation_stamp.model == "gemini-3.6-flash"
    data = store.get(latest.continuation.evidence_id, scopes=("project:home",))
    with pytest.raises(ValueError):
        GeminiContinuationCodec().decode(data, model="gemini-3.8-flash")


def test_a_lost_continuation_restores_without_history_and_says_why(store):
    durable = RunDurability(store, store, GeminiContinuationCodec())
    durable.on_checkpoint(_state(1, _history()))
    durable.flush_now()
    store.forget(store.latest(RUN).continuation.evidence_id)
    [restored] = durable.restorable()
    assert restored.history is None and "no longer available" in restored.note


def test_a_concurrent_writer_is_fenced_and_the_retry_uses_the_new_version(store):
    durable = RunDurability(store, store, GeminiContinuationCodec())
    durable.on_checkpoint(_state(1, _history()))
    durable.flush_now()
    # Another writer commits version 2 behind this service's back.
    store.commit(store.latest(RUN), expected_version=1)
    durable.on_checkpoint(_state(2, _history()))
    assert durable.flush_now() == 1            # stale version detected, reloaded, retried
    assert store.latest(RUN).identity.state_version == 3 and store.latest(RUN).step == 2
    with pytest.raises(StaleVersionError):
        store.commit(store.latest(RUN), expected_version=1)


def test_the_stored_history_is_encrypted_continuation_evidence(store, tmp_path):
    durable = RunDurability(store, store, GeminiContinuationCodec())
    durable.on_checkpoint(_state(1, _history()))
    durable.flush_now()
    ref = store.latest(RUN).continuation
    assert ref.kind == EvidenceKind.CONTINUATION and ref.scope == "project:home"
    store.checkpoint_wal()
    raw = b"".join(p.read_bytes() for p in (tmp_path / "mem").iterdir() if p.is_file())
    assert b"Tidy my Downloads" not in raw


def _manager_with(tmp_path: Path):
    from agent_host.core.runs.run_manager import RunManager
    from agent_host.core.tool_scheduler import ConcurrencyGovernor
    from tests.unit.test_run_manager import _Clock, _Executor

    store = ArchStore(tmp_path / "mem2", key=b"d" * 32)
    durable = RunDurability(store, store, GeminiContinuationCodec(),
                            default_model=lambda: "gemini-3.6-flash")
    manager = RunManager(executor=_Executor(), governor=ConcurrencyGovernor(), clock=_Clock())
    return manager, durable


def test_a_restored_chat_delegated_background_run_keeps_its_lead_and_inbox(tmp_path):
    """Session 1's review: lead_session is host-set (from_wire refuses it), and a background
    run must not come back as a foreground one."""
    import dataclasses
    import json as _json

    from agent_host.contracts.types.runs import RunSpec
    from agent_host.core.runs.run_manager import RESTORED_REASON

    manager, durable = _manager_with(tmp_path)
    spec = dataclasses.replace(RunSpec(task="Research hugo"), lead_session="chat-lead-1")
    wire = spec.to_wire()
    assert wire.get("lead_session") == "chat-lead-1"           # what to_wire really emits
    durable.on_checkpoint(RunDurableState(
        run_id=RUN, spec_json=_json.dumps(wire, sort_keys=True), model="", scope="general",
        step=1, attempts=2, session_id="chat-9", intent_revision=1, last_seq=3,
        checkpoints=(CheckpointMark("ckpt-0001", 1, "Step 1", 5, 2),),
        history=tuple(_history()), background=True, lead_session="chat-lead-1"))
    durable.flush_now()
    [run_id] = manager.restore(durable.restorable())
    snapshot = manager.get(run_id)
    assert snapshot.spec.lead_session == "chat-lead-1"
    assert snapshot.background is True and snapshot.reason == RESTORED_REASON
    assert snapshot.state.value == "stopped" and manager._runs[run_id].attempts == 2


def test_restored_edit_variant_keeps_its_isolation(tmp_path):
    import json
    from dataclasses import replace

    from agent_host.contracts.types.runs import RunSpec

    manager, durable = _manager_with(tmp_path)
    wire = RunSpec(task="Review this version", held_edits=True).to_wire()
    durable.on_checkpoint(replace(_state(1, _history()), spec_json=json.dumps(wire)))
    durable.flush_now()
    [run_id] = manager.restore(durable.restorable())
    assert manager.get(run_id).spec.held_edits is True
    assert manager.get(run_id).state.value == "stopped"


def test_a_clean_stop_ends_the_pump_and_writes_the_last_checkpoint(store, tmp_path):
    """A checkpoint queued in the last second before the app quits is written by the stop, and
    the flush loop ends (no task left pending on a closed loop)."""
    from types import SimpleNamespace

    from agent_host.composition import MemoryArchServices, _wire_durable_runs

    services = MemoryArchServices(store=store, gemini_client=SimpleNamespace(model_name="m"))
    runs = SimpleNamespace(restore=lambda records: [], set_durability=lambda durable: None)

    async def scenario() -> None:
        _wire_durable_runs(services, store=store, runs=runs, gemini=services._gemini)
        pump = services.durable_pump
        assert pump is not None and not pump.done()
        services.durable.on_checkpoint(_state(2, _history()))      # queued, not yet flushed
        await services.stop()
        assert pump.done()

    asyncio.run(scenario())
    reopened = ArchStore(tmp_path / "mem", key=b"d" * 32)
    [restored] = RunDurability(reopened, reopened, GeminiContinuationCodec()).restorable()
    assert restored.run_id == RUN and restored.step == 2
