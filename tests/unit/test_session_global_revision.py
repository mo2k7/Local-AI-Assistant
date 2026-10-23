"""Session delta cursors must order changes across the entire SQLite store."""

import concurrent.futures
import sqlite3
from contextlib import closing
import threading

import pytest

from agent_host.memory.store import MemoryStore, MemoryStoreError
from agent_host.memory.types import MemoryMode


@pytest.fixture
def store(tmp_path):
    return MemoryStore(tmp_path / "memory", master_key=b"r" * 32)


def create(store, title):
    return store.create_session(title=title, memory_mode=MemoryMode.ON)


@pytest.mark.parametrize("change", ["create", "rename", "mode", "touch"])
def test_active_session_cursor_does_not_hide_other_session_changes(store, change):
    active, quiet = create(store, "Active"), create(store, "Quiet")
    for n in range(6):
        store.rename_session(active.session_id, title=f"Active {n}")
    cursor = store.max_store_version()
    target = quiet.session_id
    if change == "create":
        target = create(store, "New").session_id
    elif change == "rename":
        store.rename_session(target, title="Renamed")
    elif change == "mode":
        store.set_session_mode(target, MemoryMode.OFF)
    else:
        store.append_message(target, role="user", content="Fixture")
    records, next_cursor = store.list_sessions_since(cursor)
    assert [record.session_id for record in records] == [target]
    assert next_cursor > cursor


def test_small_delta_pages_do_not_drop_sessions_with_tied_local_counters(store):
    expected = {create(store, str(n)).session_id for n in range(7)}
    seen, cursor = set(), 0
    for _ in range(8):
        records, next_cursor = store.list_sessions_since(cursor, limit=1)
        if not records:
            break
        assert next_cursor > cursor
        seen.update(record.session_id for record in records)
        cursor = next_cursor
    assert seen == expected


def test_revision_survives_deleting_every_session_and_reopening(store):
    session = create(store, "Delete")
    for n in range(5):
        store.rename_session(session.session_id, title=str(n))
    cursor = store.max_store_version()
    store.delete_session(session.session_id)
    assert store.max_store_version() == cursor
    reopened = MemoryStore(store.root_dir, master_key=b"r" * 32)
    new = create(reopened, "After deletion")
    records, next_cursor = reopened.list_sessions_since(cursor)
    assert [record.session_id for record in records] == [new.session_id]
    assert next_cursor > cursor


def test_create_returns_its_persisted_revision(store):
    created = create(store, "Created")
    assert created.store_version > 0
    assert created.store_version == store.get_session(created.session_id).store_version


def test_separate_writers_allocate_distinct_revisions(store):
    stores = [MemoryStore(store.root_dir, master_key=b"r" * 32) for _ in range(6)]
    barrier = threading.Barrier(len(stores))

    def write(item):
        index, writer = item
        barrier.wait(timeout=5)
        session = create(writer, f"Writer {index}")
        return writer.get_session(session.session_id)

    with concurrent.futures.ThreadPoolExecutor(max_workers=len(stores)) as pool:
        records = list(pool.map(write, enumerate(stores)))
    versions = [record.store_version for record in records]
    assert len(set(versions)) == len(stores)
    assert min(versions) > 0
    assert max(versions) == store.max_store_version()


def test_migration_reissues_old_local_revisions_above_existing_cursors(store):
    sessions = [create(store, str(n)) for n in range(3)]
    with store._db_connection() as conn:
        conn.execute("DROP TABLE IF EXISTS session_change_clock")
        conn.execute("UPDATE sessions SET store_version = 5")
        conn.execute(
            "UPDATE sessions SET store_version = 42 WHERE session_id = ?", (sessions[0].session_id,)
        )
    migrated = MemoryStore(store.root_dir, master_key=b"r" * 32)
    records, cursor = migrated.list_sessions_since(42, limit=1)
    seen = {record.session_id for record in records}
    for _ in range(len(sessions) + 1):
        if not records:
            break
        records, cursor = migrated.list_sessions_since(cursor, limit=1)
        seen.update(record.session_id for record in records)
    else:
        pytest.fail("Migration cursor never reached the end")
    assert seen == {session.session_id for session in sessions}
    assert cursor > 42
    versions = {record.session_id: record.store_version for record in migrated.list_sessions()}
    reopened = MemoryStore(store.root_dir, master_key=b"r" * 32)
    assert {
        record.session_id: record.store_version for record in reopened.list_sessions()
    } == versions


def test_failed_session_update_rolls_back_revision_allocation(store, monkeypatch):
    session = create(store, "Unchanged")
    cursor = store.max_store_version()

    def fail(**_):
        raise RuntimeError("fixture hmac failure")

    monkeypatch.setattr(store, "_compute_session_hmac", fail)
    with pytest.raises(RuntimeError, match="fixture hmac failure"):
        store.rename_session(session.session_id, title="Not persisted")
    assert store.max_store_version() == cursor
    assert store.get_session(session.session_id).title == "Unchanged"


@pytest.mark.parametrize("damage", ["missing-row", "wrong-type"])
def test_invalid_revision_metadata_fails_without_replacing_the_database(store, damage):
    session = create(store, "Protected fixture")
    with closing(sqlite3.connect(store.db_path)) as conn, conn:
        conn.execute("DROP TABLE IF EXISTS session_change_clock")
        conn.execute("CREATE TABLE session_change_clock (id INTEGER PRIMARY KEY, value)")
        if damage == "wrong-type":
            conn.execute("INSERT INTO session_change_clock VALUES (1, 'broken')")
    with pytest.raises(MemoryStoreError, match="revision clock"):
        MemoryStore(store.root_dir, master_key=b"r" * 32)
    with closing(sqlite3.connect(store.db_path)) as conn, conn:
        assert (
            conn.execute(
                "SELECT title FROM sessions WHERE session_id = ?", (session.session_id,)
            ).fetchone()[0]
            == "Protected fixture"
        )
    assert list(store.root_dir.glob("memory.db.corrupt-*")) == []


def test_concurrent_initializers_migrate_legacy_rows_only_once(store):
    sessions = [create(store, str(n)) for n in range(4)]
    with closing(sqlite3.connect(store.db_path)) as conn, conn:
        conn.execute("DROP TABLE session_change_clock")
        conn.execute("UPDATE sessions SET store_version = 42")
    barrier = threading.Barrier(4)

    def reopen(_):
        barrier.wait(timeout=5)
        return MemoryStore(store.root_dir, master_key=b"r" * 32).max_store_version()

    with concurrent.futures.ThreadPoolExecutor(max_workers=4) as pool:
        revisions = list(pool.map(reopen, range(4)))
    assert revisions == [42 + len(sessions)] * 4
    assert len({row.store_version for row in store.list_sessions()}) == len(sessions)


def test_migration_overflow_rolls_back_without_discarding_legacy_sessions(store):
    session = create(store, "Protected from failed migration")
    with closing(sqlite3.connect(store.db_path)) as conn, conn:
        conn.execute("DROP TABLE session_change_clock")
        conn.execute("UPDATE sessions SET store_version = ?", (2**63 - 1,))
    with pytest.raises(MemoryStoreError, match="revision clock"):
        MemoryStore(store.root_dir, master_key=b"r" * 32)
    with closing(sqlite3.connect(store.db_path)) as conn, conn:
        assert conn.execute(
            "SELECT title, store_version FROM sessions WHERE session_id = ?", (session.session_id,)
        ).fetchone() == ("Protected from failed migration", 2**63 - 1)
        assert (
            conn.execute(
                "SELECT name FROM sqlite_master WHERE name = 'session_change_clock'"
            ).fetchone()
            is None
        )
    assert list(store.root_dir.glob("memory.db.corrupt-*")) == []
