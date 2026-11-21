"""Receipt undo IPC gates, concurrency and cancellation with an in-memory files port."""
import asyncio
import json
import threading
from dataclasses import replace
from types import SimpleNamespace
from unittest.mock import Mock

import pytest

from agent_host.contracts.ports.file_undo import UndoAttempt
from agent_host.contracts.ports.owner_auth import OwnerAuthResult
from agent_host.contracts.ports.receipt_retention import FixedReceiptRetention
from agent_host.contracts.ports.receipt_store import ReceiptLoad
from agent_host.contracts.types.receipts import UndoFingerprint, UndoSpec
from agent_host.core.use_cases.manage_tasks import TaskUseCases
from tests.unit.test_manage_tasks_ipc import _Client, _Clock
from tests.unit.test_receipt_wire import T0, TASK, _op, _record

OP1 = 'op-' + '1' * 32
OP2 = 'op-' + '2' * 32


class Journal:
    def __init__(self):
        self.lock = asyncio.Lock()
        fingerprint = UndoFingerprint('file', 1, 2, 3, 4, sha256='a' * 64)
        spec = UndoSpec('to_trash', '/work/a', None, fingerprint, T0 + 500_000)
        self.record = _record(ops=(replace(_op(1, 'done'), op_id=OP1, undo=spec),
                                   replace(_op(2, 'done'), op_id=OP2, undo=spec)))
        self.attempts = {}
        self.writers = False

    def has_active_writers(self, task_id):
        return self.writers

    def undo_lock(self, task_id):
        return self.lock

    async def receipt_record(self, task_id):
        return ReceiptLoad('ok', self.record)

    async def apply_undo_results(self, task_id, attempts, *, actor, now_ms):
        self.attempts.update(attempts)
        return ReceiptLoad('ok', self.record)


async def call(cases, *, owner=True, **params):
    client = _Client(owner=owner)
    client.address = 'local-mac'
    request = SimpleNamespace(id="rpc", params={"task_id": TASK, "op_ids": [OP1], **params})
    await cases.handlers()["files.undo"](request, client)
    [reply] = client.sent
    if reply["type"] == "error":
        return reply["error"]["data"]["reason"]
    return json.loads(reply["result"]["content"])


@pytest.fixture
def wired():
    journal, undo, audit = Journal(), Mock(), Mock()
    cases = TaskUseCases(journal=journal, undo=undo, audit_logger=audit, clock=_Clock(),
                         retention=FixedReceiptRetention())
    return journal, undo, audit, cases


@pytest.mark.asyncio
@pytest.mark.parametrize("invalid", [None, 3, [], [OP1, OP1], [OP1, {}], [OP1 + '\n'],
                                     ["op-xyz"], [OP1] * 2001])
async def test_rejects_bad_selection_before_audit_or_mutation(wired, invalid):
    _, undo, audit, cases = wired
    assert await call(cases, op_ids=invalid) == "invalid_params"
    audit.log_event.assert_not_called()
    undo.undo.assert_not_called()


@pytest.mark.asyncio
async def test_rejects_remote_client_and_running_task(wired):
    journal, undo, audit, cases = wired
    assert await call(cases, owner=False) == 'not_owner'
    journal.writers = True
    assert await call(cases) == 'busy'
    journal.writers = False
    journal.record = _record(state='running', ending='running')
    assert await call(cases) == 'busy'
    audit.log_event.assert_not_called()
    undo.undo.assert_not_called()


@pytest.mark.asyncio
async def test_audit_failure_keeps_files_intact_and_releases_task_lock(wired):
    journal, undo, audit, cases = wired
    audit.log_event.side_effect = OSError('disk full')
    assert await call(cases) == 'store_unavailable'
    undo.undo.assert_not_called()
    assert not journal.lock.locked()


@pytest.mark.asyncio
async def test_signed_mode_checks_exact_method_params_and_peer_before_acting(wired):
    journal, undo, audit, _ = wired
    verifier = Mock(mode="signed")
    verifier.verify.return_value = OwnerAuthResult("invalid", "signed")
    cases = TaskUseCases(journal=journal, undo=undo, audit_logger=audit, clock=_Clock(),
                         retention=FixedReceiptRetention(), owner_auth=verifier)
    assert await call(cases) == "owner_auth_invalid"
    method, params, claim = verifier.verify.call_args.args
    assert (method, params["op_ids"], claim.connection_id) == ("files.undo", [OP1], "local-mac")
    undo.undo.assert_not_called()
    audit.log_event.assert_not_called()


@pytest.mark.asyncio
async def test_partial_failures_preserve_earlier_outcomes_and_hide_paths_from_audit(wired):
    journal, undo, audit, cases = wired
    undo.undo.side_effect = [UndoAttempt("undone", trashed_to="/private/place"),
                             OSError("device lost")]
    response = await call(cases, op_ids=[OP1, OP2, "op-" + "3" * 32])
    assert [(r["status"], r.get("error")) for r in response["results"]] == [
        ("undone", None), ("failed", "io"), ("not_found", None)]
    assert response["results"][0]["op_id"] == OP2
    assert list(journal.attempts) == [OP2, OP1]
    assert "/private/" not in repr(audit.log_event.call_args_list)


@pytest.mark.asyncio
async def test_repeated_cancellation_keeps_lock_until_worker_result_is_journalled(wired):
    journal, undo, _, cases = wired
    started, release = threading.Event(), threading.Event()

    def operation(*args, **kwargs):
        started.set()
        assert release.wait(5)
        return UndoAttempt("undone")

    undo.undo.side_effect = operation
    pending = asyncio.create_task(call(cases, op_ids="all"))
    try:
        assert await asyncio.to_thread(started.wait, 5)
        assert await call(cases) == "busy"
        pending.cancel()
        await asyncio.sleep(0)
        pending.cancel()
        await asyncio.sleep(0)
        assert await call(cases) == "busy"
    finally:
        release.set()
    with pytest.raises(asyncio.CancelledError):
        await pending
    assert list(journal.attempts) == [OP2]
    assert not journal.lock.locked()
