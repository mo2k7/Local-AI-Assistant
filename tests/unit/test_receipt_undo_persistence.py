"""Sealed receipt amendments on the same write lane as flush and purge."""
from dataclasses import replace

import pytest

from agent_host.contracts.ports.file_undo import UndoAttempt
from agent_host.contracts.types.errors import AdapterError
from agent_host.contracts.types.receipts import FileOpEntry, TaskCounts, UndoFingerprint, UndoSpec
from tests.unit.test_receipt_discovery_retention import receipt
from tests.unit.test_task_journal import journal


def seed(j):
    now = j._clock.wall_ms()
    original = receipt(7, now=now, age_days=0)
    fp = UndoFingerprint("file", 0, 123, 1, now, sha256="a" * 64)
    ops = tuple(FileOpEntry(f"op-{i:032x}", i, "copy", "/a", f"/b{i}", "done", now, 1,
                            undo=UndoSpec("to_trash", f"/b{i}", None, fp, now + 1000 * i))
                for i in (1, 2))
    result = replace(original, ops=ops, counts=TaskCounts(performed=2, copied=2))
    j._store.save(result)
    return result


@pytest.mark.asyncio
async def test_uncached_undo_and_refusals_survive_restart(tmp_path):
    j = journal(tmp_path)
    original = seed(j)
    await j.start()
    try:
        at = j._clock.wall_ms()
        first, second = (op.op_id for op in original.ops)
        loaded = await j.apply_undo_results(original.task_id, {
            first: UndoAttempt('undone', trashed_to='/trash/b1'),
            second: UndoAttempt('cant_undo', reason='occupied')}, actor='owner', now_ms=at)
        assert loaded.saved
        assert loaded.record.ops[1].refusal is None and loaded.record.undone_at_ms is None
        await j.apply_undo_results(original.task_id, {
            second: UndoAttempt('cant_undo', reason='changed')}, actor='owner', now_ms=at + 1)
    finally:
        await j.shutdown()
    other = journal(tmp_path)
    await other.start()
    try:
        record = (await other.receipt_record(original.task_id)).record
        assert record.counts.undone == 1
        assert record.ops[0].trashed_to == '/trash/b1' and record.ops[0].undone_by == 'owner'
        assert record.ops[1].refusal.reason == 'changed'
        assert record.undone_at_ms == at + 1
    finally:
        await other.shutdown()


@pytest.mark.asyncio
async def test_save_failure_retains_newest_state_for_retry(tmp_path, monkeypatch):
    j = journal(tmp_path)
    original = seed(j)
    await j.start()
    try:
        await j.wait_ready()
        with monkeypatch.context() as m:
            def full(record):
                raise AdapterError('disk full', source='receipt_store')
            m.setattr(j._store, "save", full)
            loaded = await j.apply_undo_results(original.task_id, {
                original.ops[0].op_id: UndoAttempt('undone')}, actor='owner', now_ms=j._clock.wall_ms())
            assert loaded.saved is False
            assert loaded.record.counts.undone == 1
            assert (await j.receipt_record(original.task_id)).record.ops[0].status == 'undone'
        await j.flush()
        assert j._store.load(original.task_id).record.counts.undone == 1
    finally:
        await j.shutdown()


@pytest.mark.asyncio
async def test_model_token_marks_evicted_origin_idempotently(tmp_path):
    import asyncio
    j = journal(tmp_path)
    original = seed(j)
    await j.start()
    try:
        await j.wait_ready()
        for _ in range(2):
            await asyncio.to_thread(j.mark_undone, original.task_id, original.ops[0].op_id,
                                    by='model', at_ms=j._clock.wall_ms(), trashed_to='/trash/b1')
        await j.flush()
        updated = j._store.load(original.task_id).record
        assert updated.counts.undone == 1
        assert updated.ops[0].undone_by == 'model'
        assert updated.undone_at_ms is None
    finally:
        await j.shutdown()


@pytest.mark.asyncio
async def test_history_recomputes_eligible_counts_across_clock_changes(tmp_path):
    j = journal(tmp_path)
    j._undo_reporting = True
    original = seed(j)
    await j.start()
    async def eligible():
        rows, cursor = await j.list_summaries(session_id=None, before_ms=None, limit=1)
        assert cursor is None
        return rows[0].counts.undo_eligible
    try:
        assert await eligible() == 2
        j._clock.advance(1500)
        assert await eligible() == 1
        j._clock.advance(1000)
        assert await eligible() == 0
        j._clock.set_wall(original.started_at_ms + 1000)
        assert await eligible() == 2
    finally:
        await j.shutdown()


@pytest.mark.asyncio
async def test_active_owner_undo_retains_authenticated_origin_through_save(tmp_path, monkeypatch):
    from agent_host.contracts.ports.receipt_store import ReceiptLoad
    j = journal(tmp_path)
    original = seed(j)
    await j.start()
    try:
        async with j.undo_lock(original.task_id):
            assert (await j.receipt_record(original.task_id)).record == original
            sealed_file = tmp_path / 'receipts' / (original.task_id + '.bin')
            original_bytes = sealed_file.read_bytes()
            with monkeypatch.context() as m:
                m.setattr(j._store, "load", lambda _: ReceiptLoad("damaged"))
                result = await j.apply_undo_results(original.task_id, {
                    original.ops[1].op_id: UndoAttempt('undone')}, actor='owner',
                    now_ms=j._clock.wall_ms())
                assert result.saved is False and result.record.counts.undone == 1
                assert sealed_file.read_bytes() == original_bytes
            await j.flush()
        assert j._store.load(original.task_id).record.ops[1].status == "undone"
    finally:
        await j.shutdown()


@pytest.mark.asyncio
async def test_transient_read_failure_retries_evicted_model_mark(tmp_path, monkeypatch):
    from agent_host.contracts.ports.receipt_store import ReceiptLoad
    j = journal(tmp_path)
    original = seed(j)
    await j.start()
    try:
        await j.wait_ready()
        with monkeypatch.context() as m:
            m.setattr(j._store, "load", lambda _: ReceiptLoad("damaged"))
            j.mark_undone(original.task_id, original.ops[1].op_id, by='model',
                          at_ms=j._clock.wall_ms(), trashed_to='/trash/b2')
            await j.flush()
        j._clock.advance(5000)
        await j.flush()
        assert j._store.load(original.task_id).record.ops[1].undone_by == "model"
    finally:
        await j.shutdown()
