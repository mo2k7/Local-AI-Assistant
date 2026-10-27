"""Receipts (docs/backend-plan/03 §6.3.5): a new notes tab the task made is on its receipt as
something created; an append to an existing note isn't. The title is the model's text, so it
appears only as the created item's (sanitised) name, never in counts or problems."""

from __future__ import annotations

import asyncio
from types import SimpleNamespace

import pytest

from agent_host.adapters.tools.manage_notes.handler import handle
from agent_host.contracts.ports.receipt_retention import FixedReceiptRetention
from agent_host.contracts.types.task_context import bind_task, reset_task
from agent_host.core.services.task_journal import TaskJournal
from agent_host.memory.store import MemoryStore
from agent_host.memory.types import MemoryMode


class _Clock:
    def wall_ms(self) -> int:
        return 1_793_059_200_000

    def monotonic_ms(self) -> int:
        return 1


def _context(store: MemoryStore, session_id: str) -> SimpleNamespace:
    async def blocking(*, func, args=(), kwargs=None, **_):
        return await asyncio.to_thread(func, *args, **(kwargs or {}))

    async def resolve(_sid, note_id, *_args):
        return note_id

    return SimpleNamespace(memory_manager=store, session_id=session_id, db_timeout_seconds=5,
                           request_id="req-1", method="prompt", run_blocking=blocking,
                           resolve_note_id=resolve, execution_mode="direct", resolved_user_prompt="")


@pytest.fixture
def setup(tmp_path):
    store = MemoryStore(tmp_path / "memory", master_key=b"k" * 32)
    session_id = store.create_session(title="Fixture", memory_mode=MemoryMode.ON).session_id
    journal = TaskJournal(ipc_bridge=None, clock=_Clock(), audit_logger=None, store=None,
                          retention=FixedReceiptRetention())
    ctx = journal.begin(request_id="req-1", session_id=session_id, client=None, prompt="Notes",
                        mode="direct", deep_think=False)
    token = bind_task(ctx)
    yield store, session_id, journal, ctx.task_id
    reset_task(token)


@pytest.mark.asyncio
async def test_a_new_tab_is_recorded_as_a_created_note(setup) -> None:
    store, session_id, journal, task_id = setup
    out = await handle(_context(store, session_id),
                       {"action": "create", "target": "new_tab", "title": "Moved 900 files", "content": "x"})
    assert out["ok"] is True
    record = journal._live[task_id].record
    assert [(c.kind, c.name, c.location, c.detail, c.session_id) for c in record.created] == [
        ("note", "Moved 900 files", "Notes", "New note", session_id)]
    assert record.created[0].note_id
    assert record.counts.notes_created == 1 and record.counts.planned == 0 and record.problems == ()


@pytest.mark.asyncio
async def test_an_append_to_the_session_pad_is_not_recorded(setup) -> None:
    store, session_id, journal, task_id = setup
    out = await handle(_context(store, session_id), {"action": "create", "content": "more"})
    assert out["ok"] is True
    assert journal._live[task_id].record.created == ()
