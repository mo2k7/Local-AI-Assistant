import asyncio
from dataclasses import replace

import pytest

from agent_host.adapters.storage.receipt_store import SealedReceiptStore
from agent_host.contracts.ports.receipt_retention import FixedReceiptRetention
from agent_host.contracts.types.receipts import CommandEntry, FileOpEntry
from agent_host.core.services.task_journal import TaskJournal
from tests.support.clock import ManualClock


class Bridge:
    def __init__(self):
        self.events = []
    async def send_task_event(self, **data):
        self.events.append(data)
        await asyncio.sleep(0)
        return True
    def release_task_events(self, request_id):
        pass


class Audit:
    def __init__(self):
        self.events = []
    def log_event(self, event, data):
        self.events.append((event, data))


def journal(tmp_path, clock=None):
    return TaskJournal(ipc_bridge=Bridge(), clock=clock or ManualClock(), audit_logger=Audit(),
                       store=SealedReceiptStore(tmp_path / 'receipts', bytes(32)),
                       retention=FixedReceiptRetention())


@pytest.mark.asyncio
async def test_events_ordered_private_and_finished_once(tmp_path):
    j = journal(tmp_path)
    await j.start()
    await j.wait_ready()
    c = j.begin(request_id='r', session_id='s', client=object(),
                prompt='secret /Users/owner/private', mode='direct', deep_think=False)
    await j.finish(c.task_id, ending='completed')
    await j.finish(c.task_id, ending='completed')
    events = j._bridge.events
    assert [e['action'] for e in events] == ['started', 'finished']
    assert [e['task_seq'] for e in events] == [1, 2]
    assert 'secret' not in str(events) and '/Users/' not in str(events)
    assert events[-1]['payload']['outcome'] == 'succeeded'
    assert events[-1]['payload']['saved'] is False  # empty tasks intentionally not persisted (M12)
    await j.shutdown()


@pytest.mark.asyncio
async def test_thread_recording_caps_exact_counts_and_persistence(tmp_path):
    j = journal(tmp_path)
    await j.start()
    await j.wait_ready()
    c = j.begin(request_id='r', session_id='s', client=object(), prompt='task',
                mode='direct', deep_think=False)
    op = FileOpEntry('op-a', 0, 'move', '/a', '/b', 'done', 1, 1)
    await asyncio.to_thread(j.record_file_ops, c.task_id,
                            [replace(op, op_id=f'op-{n}') for n in range(10005)])
    await j.finish(c.task_id, ending='completed')
    loaded = j._store.load(c.task_id)
    assert loaded.state == 'ok'
    assert loaded.record.counts.performed == 10005
    assert len(loaded.record.ops) == 10000 and loaded.record.ops_dropped == 5
    assert loaded.record.ops[-1].seq == 10000
    await j.shutdown()


@pytest.mark.asyncio
async def test_cancel_and_disconnect_outcomes(tmp_path):
    j = journal(tmp_path)
    await j.start()
    await j.wait_ready()
    for req, reason, expected in [('a', 'owner', 'stoppedByYou'),
                                  ('b', 'disconnected', 'failed')]:
        c = j.begin(request_id=req, session_id='s', client=None, prompt='x',
                    mode='direct', deep_think=False)
        j.note_stop_requested(req, reason)
        await j.finish(c.task_id, ending=j.stop_reason(c.task_id))
        assert j._bridge.events[-1]['payload']['outcome'] == expected
    await j.shutdown()


@pytest.mark.asyncio
async def test_recovery_running_commands_stopped(tmp_path):
    j = journal(tmp_path)
    await j.start()
    await j.wait_ready()
    c = j.begin(request_id='r', session_id='s', client=None, prompt='task',
                mode='direct', deep_think=False)
    j.record_command(c.task_id, CommandEntry('run', 'echo private', False, '/tmp',
                     'once', 'running', 1, 1))
    await j.flush()
    # Simulate process loss using the persisted running snapshot, before shutdown mutates it.
    other = journal(tmp_path)
    await other.start()
    await other.wait_ready()
    record = (await other.receipt_record(c.task_id)).record
    assert record.ending == 'interrupted' and record.commands[0].status == 'stopped'
    assert record.problems[0].code == 'interrupted'
    await other.shutdown()
    await j.shutdown()


@pytest.mark.asyncio
async def test_late_thread_amendment_after_finish(tmp_path):
    j = journal(tmp_path)
    await j.start()
    await j.wait_ready()
    c = j.begin(request_id='r', session_id='s', client=None, prompt='task',
                mode='direct', deep_think=False)
    await j.finish(c.task_id, ending='cancelled')
    await asyncio.to_thread(j.record_file_ops, c.task_id,
                            [FileOpEntry('op-a', 0, 'copy', '/a', '/b', 'done', 1, 1)])
    await j.flush()
    assert j._bridge.events[-1]['action'] == 'updated'
    assert j._bridge.events[-1]['payload']['amended'] is True
    assert j._bridge.events[-1]['require_in_flight'] is False
    assert j._store.load(c.task_id).record.counts.performed == 1
    await j.shutdown()


@pytest.mark.asyncio
async def test_task_sequence_shared_under_concurrent_events(tmp_path):
    j = journal(tmp_path)
    await j.start()
    await j.wait_ready()
    c = j.begin(request_id='r', session_id='s', client=None, prompt='task',
                mode='direct', deep_think=False)
    await j.announce(c.task_id)
    await asyncio.gather(*(j.emit(c.task_id, 'approval', 'resolved', {'decision': 'deny'},
                                 require_in_flight=True) for _ in range(25)))
    await j.finish(c.task_id, ending='completed')
    assert [e['task_seq'] for e in j._bridge.events] == list(range(1, 28))
    await j.shutdown()


@pytest.mark.asyncio
async def test_task_events_reject_arbitrary_text(tmp_path):
    j = journal(tmp_path)
    await j.start()
    await j.wait_ready()
    c = j.begin(request_id='r', session_id='s', client=None, prompt='task',
                mode='direct', deep_think=False)
    assert not await j.emit(c.task_id, 'task', 'updated',
                            {'title': 'private text'}, require_in_flight=True)
    assert j._bridge.events == []
    await j.shutdown()


@pytest.mark.asyncio
async def test_disk_failure_keeps_task_and_host_counts(tmp_path):
    from agent_host.contracts.types.errors import AdapterError
    j = journal(tmp_path)
    await j.start()
    await j.wait_ready()
    c = j.begin(request_id='r', session_id='s', client=None, prompt='task',
                mode='direct', deep_think=False)
    j.record_file_ops(c.task_id, [FileOpEntry('op-a', 0, 'copy', '/a', '/b', 'done', 1, 1)])
    save = j._store.save
    def fail(record):
        raise AdapterError('Disk unavailable', source='receipt_store')
    j._store.save = fail
    await j.finish(c.task_id, ending='completed')
    assert j._bridge.events[-1]['payload']['saved'] is False
    assert (await j.receipt_record(c.task_id)).record.counts.performed == 1
    j._store.save = save
    await j.flush()
    assert j._store.load(c.task_id).state == 'ok'
    await j.shutdown()


@pytest.mark.asyncio
async def test_recovery_reads_offset_deduplicates_and_never_mints_fingerprint(tmp_path):
    j = journal(tmp_path)
    await j.start()
    await j.wait_ready()
    c = j.begin(request_id='r', session_id='s', client=None, prompt='task',
                mode='direct', deep_think=False)
    j.record_file_ops(c.task_id, [FileOpEntry('op-original', 0, 'move', '/a', '/b',
                        'done', 1, 1, plan_id='plan-a', plan_index=0)])
    j._change(c.task_id, lambda r: replace(r, oplog_offset=123))
    await j.flush()
    events = [
        {'task_id': c.task_id, 'phase': 'after_mutation', 'plan_id': 'plan-a', 'index': 0,
         'op': 'move', 'src': '/a', 'dest': '/b'},
        {'task_id': c.task_id, 'phase': 'after_mutation', 'plan_id': 'plan-a', 'index': 1,
         'op': 'delete', 'src': '/c', 'trashed_to': '/trash/c'},
        {'task_id': 'different-task', 'phase': 'after_mutation', 'op': 'move',
         'src': '/outside', 'dest': '/outside2'},
        {'task_id': c.task_id, 'phase': 'after_mutation', 'op': 'undo_move',
         'src': '/b', 'dest': '/a'},
    ]
    reads = []
    def reader(offset, limit):
        reads.append((offset, limit))
        return events
    other = journal(tmp_path)
    other._reader = reader
    await other.start()
    await other.wait_ready()
    record = (await other.receipt_record(c.task_id)).record
    assert reads == [(123, 64 * 1024 * 1024)]
    assert len(record.ops) == 2 and record.counts.performed == 2
    recovered = record.ops[-1]
    assert recovered.kind == 'trash' and recovered.destination == '/trash/c'
    assert recovered.undo.not_undoable == 'interrupted'
    assert recovered.undo.fingerprint is None
    assert record.ended_at_ms == record.last_write_ms
    await other.shutdown()
    await j.shutdown()
