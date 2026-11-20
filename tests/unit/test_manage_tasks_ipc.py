"""``task.list`` / ``task.receipt`` (R2, backend-plan 03 §6.2.3, §7.2.1, §7.2.2): the owner's
Task History and receipts. UI-only, local owner only, read-only."""

from __future__ import annotations

import json
from dataclasses import replace
from types import SimpleNamespace
from typing import Any

import pytest

from agent_host.contracts.ports.receipt_retention import FixedReceiptRetention
from agent_host.contracts.ports.receipt_store import ReceiptLoad
from agent_host.contracts.types.receipts import TaskCounts
from agent_host.core.services.receipt_rules import summary
from agent_host.core.services.task_journal import TaskJournal
from agent_host.core.use_cases.manage_tasks import TASK_METHODS, TaskUseCases
from tests.unit.test_receipt_wire import TASK, T0, _record


class _Clock:
    def wall_ms(self) -> int:
        return T0 + 200_000

    def monotonic_ms(self) -> int:
        return 1


class _Client:
    def __init__(self, *, owner: bool = True) -> None:
        self.is_local_owner = owner
        self.sent: list[dict[str, Any]] = []

    async def send(self, payload: bytes) -> None:
        self.sent.append(json.loads(payload))


class _Journal:
    def __init__(self, load: ReceiptLoad | None = None, rows=(), next_before=None,
                 state: str = "ok") -> None:
        self.load, self.rows, self.next_before, self.store_state = load, list(rows), next_before, state
        self.asked: list[dict[str, Any]] = []

    async def list_summaries(self, *, session_id, before_ms, limit):
        self.asked.append({"session_id": session_id, "before_ms": before_ms, "limit": limit})
        return self.rows, self.next_before

    async def receipt_record(self, task_id: str) -> ReceiptLoad:
        return self.load or ReceiptLoad("missing")


async def _call(journal, method: str, *, owner: bool = True, **params) -> dict[str, Any]:
    client = _Client(owner=owner)
    handler = TaskUseCases(journal=journal, retention=FixedReceiptRetention("days90"),
                           clock=_Clock()).handlers()[method]
    await handler(SimpleNamespace(id="r1", method=method, params=params), client)
    [reply] = client.sent
    if reply["type"] == "result":
        return {"ok": True, **json.loads(reply["result"]["content"])}
    return {"ok": False, "reason": reply["error"]["data"]["reason"]}


def test_the_methods_are_task_list_and_task_receipt():
    assert TASK_METHODS == ("task.list", "task.receipt")


@pytest.mark.asyncio
async def test_task_list_pages_newest_first_with_retention_and_store_state():
    row = summary(_record(counts=TaskCounts(planned=1, performed=1, moved=1)), now_ms=T0)
    journal = _Journal(rows=[row], next_before=T0)
    reply = await _call(journal, "task.list", limit=1, session_id="session-1", before_ms=T0 + 5)
    assert reply["ok"] and [t["task_id"] for t in reply["tasks"]] == [TASK]
    assert reply["tasks"][0]["first_problem_title"] is None
    assert (reply["next_before_ms"], reply["retention"], reply["store"]) == (T0, "days90", "ok")
    assert journal.asked == [{"session_id": "session-1", "before_ms": T0 + 5, "limit": 1}]
    await _call(journal, "task.list")
    assert journal.asked[-1] == {"session_id": None, "before_ms": None, "limit": 50}


@pytest.mark.asyncio
@pytest.mark.parametrize("params", [
    {"limit": 0}, {"limit": 101}, {"limit": "5"}, {"limit": True}, {"before_ms": -1},
    {"before_ms": 1.5}, {"session_id": ""}, {"session_id": "s" * 129}, {"session_id": 7},
])
async def test_task_list_refuses_bad_params(params):
    assert await _call(_Journal(), "task.list", **params) == {"ok": False, "reason": "invalid_params"}


@pytest.mark.asyncio
async def test_a_store_still_loading_is_never_reported_ok():
    reply = await _call(_Journal(state="loading"), "task.list")
    assert reply["store"] == "unavailable"


@pytest.mark.asyncio
async def test_task_receipt_returns_the_whole_receipt():
    reply = await _call(_Journal(ReceiptLoad("ok", _record())), "task.receipt", task_id=TASK,
                        check_undo=True)
    assert reply["ok"] and reply["task_id"] == TASK and reply["outcome"] == "succeeded"
    assert reply["saved"] is True and reply["undo_checked_at_ms"] is None  # no undo yet


@pytest.mark.asyncio
@pytest.mark.parametrize("params", [
    {}, {"task_id": "task-xyz"}, {"task_id": TASK.upper()}, {"task_id": 5},
    {"task_id": TASK, "check_undo": "yes"}, {"task_id": TASK, "check_undo": 1},
])
async def test_a_malformed_task_id_or_flag_is_invalid_params(params):
    assert await _call(_Journal(), "task.receipt", **params) == {"ok": False, "reason": "invalid_params"}


@pytest.mark.asyncio
@pytest.mark.parametrize("load,reason", [
    (ReceiptLoad("missing"), "not_found"),
    (ReceiptLoad("damaged"), "store_unavailable"),
    (ReceiptLoad("unsupported"), "store_unavailable"),
])
async def test_a_missing_or_unreadable_receipt_says_why(load, reason):
    assert await _call(_Journal(load), "task.receipt", task_id=TASK) == {"ok": False, "reason": reason}


@pytest.mark.asyncio
@pytest.mark.parametrize("method,params", [("task.list", {}), ("task.receipt", {"task_id": TASK})])
async def test_only_the_macs_own_app_reads_receipts(method, params):
    # Receipts hold paths and commands: a paired device gets neither.
    journal = _Journal(ReceiptLoad("ok", _record()))
    assert await _call(journal, method, owner=False, **params) == {"ok": False, "reason": "not_owner"}
    assert journal.asked == []


@pytest.mark.asyncio
async def test_a_running_task_reads_from_memory_and_says_it_is_not_saved_yet():
    journal = TaskJournal(ipc_bridge=None, clock=_Clock(), audit_logger=None, store=None,
                          retention=FixedReceiptRetention())
    await journal.start()
    try:
        ctx = journal.begin(request_id="req-1", session_id="s-1", client=None, prompt="Tidy Downloads",
                            mode="direct", deep_think=False)
        reply = await _call(journal, "task.receipt", task_id=ctx.task_id)
        assert reply["ok"] and (reply["state"], reply["outcome"], reply["saved"]) == ("running", None, False)
        assert reply["title"] == "Tidy Downloads"
    finally:
        await journal.shutdown()


def test_the_receipt_load_of_a_stored_record_is_saved():
    assert ReceiptLoad("ok", _record()).saved is True
    assert replace(ReceiptLoad("ok", _record()), saved=False).saved is False
