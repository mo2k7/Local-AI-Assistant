"""Startup discovers the entire private store; the capacity is not a scan limit."""
from dataclasses import replace

import pytest

from agent_host.contracts.ports.receipt_retention import FixedReceiptRetention
from agent_host.contracts.types.receipts import ReceiptLimits, ReceiptRecord, TaskCounts
from agent_host.memory.sealed_file import SealedDocument
from tests.unit.test_task_journal import journal


def receipt(number, *, now, age_days, state='finished'):
    at = now - age_days * 86400000
    return ReceiptRecord(1, f'task-{number:032x}', 'prompt', None, (), 'request', 'session',
                         'Task', 'direct', False, state,
                         'completed' if state == 'finished' else 'running', None,
                         at, at if state == 'finished' else None, None, None, None, at,
                         (), 0, 0, (), 0, (), 0, (), 0, (), TaskCounts(), None)


@pytest.mark.asyncio
async def test_startup_discovers_expired_files_beyond_initial_capacity_batch(tmp_path, monkeypatch):
    monkeypatch.setattr(ReceiptLimits, 'MAX_RECEIPTS', 2)
    j = journal(tmp_path)
    now = j._clock.wall_ms()
    expired = [receipt(n, now=now, age_days=40) for n in range(1, 68)]
    for record in expired:
        j._store.save(record)
    newest = receipt(68, now=now, age_days=2)
    j._store.save(newest)
    await j.start()
    await j.wait_ready()
    # A public purge also settles any startup maintenance before checking disk.
    await j.purge()
    assert j._store.stored_task_ids() == (newest.task_id,)
    assert [row.task_id for row in j._store.load_index().entries] == [newest.task_id]
    await j.shutdown()


@pytest.mark.asyncio
async def test_capacity_keeps_newest_but_preserves_open_windows_running_and_future(tmp_path, monkeypatch):
    monkeypatch.setattr(ReceiptLimits, 'MAX_RECEIPTS', 3)
    j = journal(tmp_path)
    j._retention = FixedReceiptRetention('forever')
    now = j._clock.wall_ms()
    # Lexical discovery order deliberately differs from chronological order.
    records = [receipt(1, now=now, age_days=2), receipt(2, now=now, age_days=10),
               receipt(3, now=now, age_days=5), receipt(4, now=now, age_days=0),
               receipt(5, now=now, age_days=0, state='running')]
    for record in records:
        j._store.save(record)
    future_id = 'task-' + 'f' * 32
    future = j._store._directory / (future_id + '.bin')
    SealedDocument(future, bytes(32), ('receipt:v1:' + future_id).encode(), 10000).save(
        {'schema_version': 2})
    before = future.read_bytes()
    await j.start()
    await j.wait_ready()
    await j.purge()
    # Task 5 is recovered, but its current interruption/undo-age boundary keeps it safe.
    assert set(j._store.stored_task_ids()) == {records[0].task_id, records[3].task_id,
                                             records[4].task_id, future_id}
    assert future.read_bytes() == before
    assert j._store.load(future_id).state == 'unsupported'
    assert {row.task_id for row in j._store.load_index().entries} == {
        records[0].task_id, records[3].task_id, records[4].task_id}
    await j.shutdown()


@pytest.mark.asyncio
async def test_capacity_never_deletes_a_late_open_undo_window(tmp_path, monkeypatch):
    from agent_host.contracts.types.receipts import FileOpEntry, UndoSpec
    monkeypatch.setattr(ReceiptLimits, 'MAX_RECEIPTS', 2)
    j = journal(tmp_path)
    j._retention = FixedReceiptRetention('forever')
    now = j._clock.wall_ms()
    oldest = receipt(1, now=now, age_days=10)
    oldest = replace(oldest, ops=(FileOpEntry('op-a', 1, 'copy', '/a', '/b', 'done', now, 1,
                     undo=UndoSpec('to_trash', '/b', None, None, now + 1000)),))
    removable = receipt(2, now=now, age_days=5)
    newest = receipt(3, now=now, age_days=2)
    for record in (oldest, removable, newest):
        j._store.save(record)
    await j.start()
    await j.wait_ready()
    assert set(j._store.stored_task_ids()) == {oldest.task_id, newest.task_id}
    await j.shutdown()


@pytest.mark.asyncio
async def test_protected_capacity_overflow_is_preserved_and_rediscovered(tmp_path, monkeypatch):
    monkeypatch.setattr(ReceiptLimits, 'MAX_RECEIPTS', 2)
    j = journal(tmp_path)
    now = j._clock.wall_ms()
    records = [receipt(n, now=now, age_days=0) for n in range(1, 5)]
    for record in records:
        j._store.save(record)
    await j.start()
    await j.wait_ready()
    assert j.store_state == 'ok'
    assert len(j._store.load_index().entries) == 2
    assert len(j._store.stored_task_ids()) == 4
    assert len((await j.list_summaries(session_id=None, before_ms=None, limit=100))[0]) == 4
    await j.shutdown()
    other = journal(tmp_path)
    await other.start()
    await other.wait_ready()
    assert len((await other.list_summaries(session_id=None, before_ms=None, limit=100))[0]) == 4
    await other.shutdown()
