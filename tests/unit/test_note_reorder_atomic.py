"""Reorder must persist the actual display order as one SQLite transaction."""

import asyncio
import sqlite3
from contextlib import closing
from types import SimpleNamespace

import pytest

from agent_host.adapters.tools.manage_notes.handler import handle
from agent_host.memory.store import MemoryStore
from agent_host.memory.types import MemoryMode


@pytest.fixture
def notes(tmp_path):
    store = MemoryStore(tmp_path / "memory", master_key=b"o" * 32)
    sid = store.create_session(title="Fixture", memory_mode=MemoryMode.ON).session_id
    pad = store.get_or_create_session_pad(sid)["note_id"]
    ids = [store.create_note(sid, content=name, title=name)["note_id"] for name in "ABC"]
    return store, sid, pad, ids


def context(store, sid):
    async def blocking(*, func, args=(), kwargs=None, **_):
        return await asyncio.to_thread(func, *args, **(kwargs or {}))

    async def resolve(_sid, nid, *_args, **_kwargs):
        return nid

    return SimpleNamespace(
        memory_manager=store,
        session_id=sid,
        db_timeout_seconds=5,
        request_id="fixture",
        method="fixture",
        run_blocking=blocking,
        resolve_note_id=resolve,
    )


def order(store, sid):
    return [note["note_id"] for note in store.list_notes(sid)]


def snapshot(store):
    with closing(sqlite3.connect(store.db_path)) as conn, conn:
        return (
            conn.execute("SELECT * FROM notes ORDER BY note_id").fetchall(),
            conn.execute("SELECT * FROM note_versions ORDER BY version_id").fetchall(),
            conn.execute("SELECT * FROM sessions ORDER BY session_id").fetchall(),
        )


@pytest.mark.asyncio
async def test_handler_reorders_the_displayed_tabs(notes):
    store, sid, pad, ids = notes
    desired = ids[::-1]
    result = await handle(context(store, sid), {"action": "reorder", "note_ids_in_order": desired})
    assert result["ok"] is True
    assert order(store, sid) == [pad, *desired]
    reopened = MemoryStore(store.root_dir, master_key=b"o" * 32)
    assert order(reopened, sid) == [pad, *desired]


def test_subset_moves_to_front_without_reordering_unlisted_tabs(notes):
    store, sid, pad, ids = notes
    assert store.reorder_notes(sid, [ids[2]])
    assert order(store, sid) == [pad, ids[2], ids[0], ids[1]]


@pytest.mark.parametrize("invalid", ["duplicate", "missing", "deleted", "empty"])
def test_invalid_request_has_no_partial_effect(notes, invalid):
    store, sid, _pad, ids = notes
    if invalid == "deleted":
        store.delete_note(sid, ids[0])
    requests = {
        "duplicate": [ids[2], ids[2]],
        "missing": [ids[2], "absent"],
        "deleted": [ids[2], ids[0]],
        "empty": [],
    }
    before = snapshot(store)
    assert store.reorder_notes(sid, requests[invalid]) is False
    assert snapshot(store) == before


@pytest.mark.parametrize("violation", ["pad", "pin"])
def test_request_cannot_override_pad_or_pin_priority(notes, violation):
    store, sid, pad, ids = notes
    store.update_note(sid, ids[1], is_pinned=True)
    before = snapshot(store)
    invalid = [ids[0], pad] if violation == "pad" else [ids[0], ids[1]]
    assert store.reorder_notes(sid, invalid) is False
    assert snapshot(store) == before


def test_valid_reorder_preserves_pinning_content_metadata_and_history(notes):
    store, sid, pad, ids = notes
    store.update_note(sid, ids[1], is_pinned=True, content="Updated B")
    before = {
        n["note_id"]: {k: v for k, v in n.items() if k != "tab_order"}
        for n in store.list_notes(sid)
    }
    versions = store.list_note_versions(sid, ids[1])
    assert store.reorder_notes(sid, [pad, ids[1], ids[2], ids[0]])
    assert order(store, sid) == [pad, ids[1], ids[2], ids[0]]
    assert {
        n["note_id"]: {k: v for k, v in n.items() if k != "tab_order"}
        for n in store.list_notes(sid)
    } == before
    assert store.list_note_versions(sid, ids[1]) == versions


def test_database_failure_rolls_back_all_prior_order_updates(notes):
    store, sid, _pad, ids = notes
    with closing(sqlite3.connect(store.db_path)) as conn, conn:
        conn.execute("""CREATE TRIGGER fail_late_reorder BEFORE UPDATE OF tab_order ON notes
                        WHEN OLD.tab_order = 1 AND NEW.tab_order != OLD.tab_order
                        BEGIN SELECT RAISE(ABORT, 'fixture write failure'); END""")
    before = snapshot(store)
    cursor = store.max_store_version()
    with pytest.raises(sqlite3.IntegrityError, match="fixture write failure"):
        store.reorder_notes(sid, ids[::-1])
    assert snapshot(store) == before
    assert store.max_store_version() == cursor


@pytest.mark.asyncio
async def test_deleted_target_after_resolution_does_not_claim_reorder(notes):
    store, sid, _pad, ids = notes
    ctx = context(store, sid)
    blocking = ctx.run_blocking

    async def remove(**kwargs):
        result = await blocking(**kwargs)
        if kwargs["label"] == "notes.list_for_reorder_resolve":
            store.delete_note(sid, ids[0])
        return result

    ctx.run_blocking = remove
    result = await handle(ctx, {"action": "reorder", "note_ids_in_order": ids[::-1]})
    assert result["ok"] is False
    assert order(store, sid)[1:] == ids[1:]


def test_manager_enforces_session_and_note_ownership(notes, monkeypatch):
    from agent_host.memory import manager as module

    store, sid, pad, ids = notes
    monkeypatch.setattr(module, "get_or_create_master_key", lambda: SimpleNamespace(raw=b"o" * 32))
    manager = module.MemoryManager(store.root_dir)
    assert manager.reorder_notes(sid, ids[::-1])
    assert order(store, sid) == [pad, *ids[::-1]]
    other = manager.create_session(title="Other").session_id
    assert manager.reorder_notes(other, ids) is False
    with pytest.raises(ValueError, match="Unknown session"):
        manager.reorder_notes("missing", ids)


def test_success_emits_one_session_revision_and_keeps_its_integrity(notes):
    store, sid, _pad, ids = notes
    before = store.max_store_version()
    assert store.reorder_notes(sid, ids[::-1])
    assert store.max_store_version() == before + 1
    session = store.get_session(sid)
    assert session is not None and session.store_version == before + 1
    assert session.memory_mode == MemoryMode.ON


def test_session_metadata_failure_rolls_back_order_and_revision(notes):
    store, sid, _pad, ids = notes
    with closing(sqlite3.connect(store.db_path)) as conn, conn:
        conn.execute("""CREATE TRIGGER fail_reorder_session BEFORE UPDATE ON sessions
                        BEGIN SELECT RAISE(ABORT, 'fixture session write failure'); END""")
    before = snapshot(store)
    cursor = store.max_store_version()
    with pytest.raises(sqlite3.IntegrityError, match="fixture session write failure"):
        store.reorder_notes(sid, ids[::-1])
    assert snapshot(store) == before
    assert store.max_store_version() == cursor


def test_reorder_before_first_pad_creation_keeps_unique_tab_positions(tmp_path):
    store = MemoryStore(tmp_path / "memory", master_key=b"o" * 32)
    sid = store.create_session(title="Fixture", memory_mode=MemoryMode.ON).session_id
    ids = [store.create_note(sid, content=name, title=name)["note_id"] for name in "ABC"]
    requested = [ids[0], ids[2], ids[1]]
    assert store.reorder_notes(sid, requested)
    assert order(store, sid)[1:] == requested
    positions = [note["tab_order"] for note in store.list_notes(sid)]
    assert len(positions) == len(set(positions))
