"""An asyncio cancellation must never abandon a live receipt-store mutation."""
import asyncio
import threading
from dataclasses import replace

import pytest

from agent_host.contracts.types.receipts import FileOpEntry
from tests.unit.test_task_journal import journal


@pytest.mark.asyncio
@pytest.mark.parametrize('next_write', ['new_undo_state', 'purge'])
@pytest.mark.parametrize('blocked_phase', ['save', 'index'])
async def test_cancelled_save_keeps_lane_until_worker_and_transaction_settle(
        tmp_path, next_write, blocked_phase):
    j = journal(tmp_path)
    await j.start()
    await j.wait_ready()
    # This test controls all flushes explicitly; production uses the same write lane.
    for background in j._jobs[1:]:
        background.cancel()
    await asyncio.gather(*j._jobs[1:], return_exceptions=True)
    c = j.begin(request_id='r', session_id='s', client=None, prompt='task',
                mode='direct', deep_think=False)
    j.record_file_ops(c.task_id, [FileOpEntry('op-a', 0, 'copy', '/a', '/b', 'done', 1, 1)])
    old = j._clock.wall_ms() - 40 * 86400000
    j._change(c.task_id, lambda r: replace(r, state='finished', ending='completed',
                                          ended_at_ms=j._clock.wall_ms(), started_at_ms=old))
    await j.flush()
    started, release = threading.Event(), threading.Event()
    original_save = j._store.save
    original_index = j._store.save_index
    saves = []
    def block():
        if not started.is_set():
            started.set()
            assert release.wait(5), 'test did not release blocked writer'
    def blocked_save(record):
        if blocked_phase == 'save':
            block()
        original_save(record)
        saves.append(record.ops[0].status)
    def blocked_index(entries):
        if blocked_phase == 'index':
            block()
        original_index(entries)
    j._store.save = blocked_save
    j._store.save_index = blocked_index
    j._change(c.task_id, lambda r: replace(r, ended_at_ms=old))
    j.count_planned(c.task_id, 1)
    first = asyncio.create_task(j.flush())
    second = None
    try:
        assert await asyncio.to_thread(started.wait, 2)
        first.cancel()
        await asyncio.sleep(0)
        first.cancel()
        if next_write == 'new_undo_state':
            j.mark_undone(c.task_id, 'op-a', by='owner', at_ms=j._clock.wall_ms(),
                          trashed_to='/trash/b')
            second = asyncio.create_task(j.flush())
        else:
            second = asyncio.create_task(j.purge())
        await asyncio.sleep(0.03)
        assert not first.done(), 'caller cancellation abandoned its live writer'
        assert not second.done(), 'a newer mutation overtook the live old write'
    finally:
        release.set()
        await asyncio.gather(first, *( [second] if second else []), return_exceptions=True)
        j._store.save = original_save
        j._store.save_index = original_index
    if next_write == 'new_undo_state':
        assert j._store.load(c.task_id).record.ops[0].status == 'undone'
        assert saves == ['done', 'undone']
    else:
        assert j._store.load(c.task_id).state == 'missing'
        assert c.task_id not in j._store.stored_task_ids()
        assert c.task_id not in {row.task_id for row in j._store.load_index().entries}
    await j.shutdown()


@pytest.mark.asyncio
async def test_cancelled_delete_settles_before_queued_flush_can_recreate_receipt(tmp_path):
    j = journal(tmp_path)
    await j.start()
    await j.wait_ready()
    for background in j._jobs[1:]:
        background.cancel()
    await asyncio.gather(*j._jobs[1:], return_exceptions=True)
    c = j.begin(request_id='r', session_id='s', client=None, prompt='task',
                mode='direct', deep_think=False)
    j.record_file_ops(c.task_id, [FileOpEntry('op-a', 0, 'copy', '/a', '/b', 'done', 1, 1)])
    old = j._clock.wall_ms() - 40 * 86400000
    j._change(c.task_id, lambda r: replace(r, state='finished', ending='completed',
                                          started_at_ms=old, ended_at_ms=old))
    # Keep the live object long enough to queue a stale flush during the delete.
    j._live[c.task_id].finishing = True
    await j.flush()
    j._live[c.task_id].finishing = False
    started, release = threading.Event(), threading.Event()
    original_delete = j._store.delete
    def blocked_delete(task_id):
        started.set()
        assert release.wait(5)
        original_delete(task_id)
    j._store.delete = blocked_delete
    deletion = asyncio.create_task(j.purge())
    update = None
    try:
        assert await asyncio.to_thread(started.wait, 2)
        deletion.cancel()
        await asyncio.sleep(0)
        deletion.cancel()
        j.count_planned(c.task_id, 1)
        update = asyncio.create_task(j.flush())
        await asyncio.sleep(0.03)
        assert not deletion.done() and not update.done()
    finally:
        release.set()
        await asyncio.gather(deletion, *([update] if update else []), return_exceptions=True)
        j._store.delete = original_delete
    assert j._store.load(c.task_id).state == 'missing'
    assert j._store.load_index().entries == ()
    await j.shutdown()


@pytest.mark.asyncio
async def test_flush_timeout_keeps_actual_worker_ownership(tmp_path):
    """Exercise the same wait_for(flush) cancellation used by shutdown's drain budget."""
    j = journal(tmp_path)
    await j.start()
    await j.wait_ready()
    for background in j._jobs[1:]:
        background.cancel()
    await asyncio.gather(*j._jobs[1:], return_exceptions=True)
    c = j.begin(request_id='r', session_id='s', client=None, prompt='task',
                mode='direct', deep_think=False)
    j.record_file_ops(c.task_id, [FileOpEntry('op-a', 0, 'copy', '/a', '/b', 'done', 1, 1)])
    started, release = threading.Event(), threading.Event()
    original = j._store.save
    def blocked(record):
        if not started.is_set():
            started.set()
            assert release.wait(5)
        original(record)
    j._store.save = blocked
    timed = asyncio.create_task(asyncio.wait_for(j.flush(), timeout=0.01))
    newer = None
    try:
        assert await asyncio.to_thread(started.wait, 2)
        j.count_planned(c.task_id, 2)
        newer = asyncio.create_task(j.flush())
        await asyncio.sleep(0.03)
        assert not timed.done() and not newer.done()
    finally:
        release.set()
        outcomes = await asyncio.gather(timed, *([newer] if newer else []), return_exceptions=True)
        j._store.save = original
    assert isinstance(outcomes[0], TimeoutError)
    assert j._store.load(c.task_id).record.counts.planned == 2
    await j.shutdown()
