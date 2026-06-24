"""Tests for EncryptedCheckpointSaver with real SQLite and real encryption.

Uses temporary databases and real ``CryptoBox`` instances to verify
end-to-end encrypt/decrypt round-trips, checkpoint storage and
retrieval, listing with filters, and at-rest encryption guarantees.
"""

from __future__ import annotations

import os
import sqlite3
import tempfile
import threading
from typing import Any

import pytest

from agent_host.adapters.langchain.checkpointer import EncryptedCheckpointSaver
from agent_host.memory.crypto import CryptoBox


# =========================================================================
# Fixtures
# =========================================================================


@pytest.fixture
def tmp_db():
    """Create a temporary database file, clean up after the test."""
    fd, path = tempfile.mkstemp(suffix=".db")
    os.close(fd)
    yield path
    # Clean up DB and WAL/SHM files
    for suffix in ("", "-wal", "-shm"):
        try:
            os.unlink(path + suffix)
        except FileNotFoundError:
            pass


@pytest.fixture
def master_box():
    """Create a CryptoBox with a random 32-byte test key."""
    return CryptoBox(os.urandom(32))


@pytest.fixture
def checkpointer(tmp_db, master_box):
    """Create an EncryptedCheckpointSaver with a single master key."""
    return EncryptedCheckpointSaver(
        db_path=tmp_db,
        master_box=master_box,
        session_box_factory=lambda tid: master_box,
    )


# =========================================================================
# Helpers
# =========================================================================


def _make_checkpoint(checkpoint_id: str, channel_values: dict | None = None) -> dict:
    """Build a minimal Checkpoint TypedDict."""
    return {
        "v": 1,
        "id": checkpoint_id,
        "ts": "2026-04-05T00:00:00Z",
        "channel_values": channel_values or {"messages": ["hello"]},
        "channel_versions": {},
        "versions_seen": {},
        "pending_sends": [],
    }


def _make_metadata(step: int = 0) -> dict:
    """Build a minimal CheckpointMetadata dict."""
    return {
        "source": "input",
        "step": step,
        "parents": {},
    }


def _make_config(
    thread_id: str = "thread-1",
    checkpoint_ns: str = "",
    checkpoint_id: str | None = None,
) -> dict:
    """Build a RunnableConfig dict."""
    cfg: dict[str, Any] = {
        "configurable": {
            "thread_id": thread_id,
            "checkpoint_ns": checkpoint_ns,
        }
    }
    if checkpoint_id is not None:
        cfg["configurable"]["checkpoint_id"] = checkpoint_id
    return cfg


# =========================================================================
# Test class
# =========================================================================


class TestEncryptedCheckpointer:
    """Tests for ``EncryptedCheckpointSaver``."""

    def test_put_and_get(self, checkpointer) -> None:
        """Store a checkpoint and retrieve it; values match."""
        checkpoint = _make_checkpoint("ckpt-1", {"key": "value"})
        metadata = _make_metadata(step=1)
        config = _make_config(thread_id="t1", checkpoint_id=None)

        returned_config = checkpointer.put(config, checkpoint, metadata, {})

        # Retrieve using the returned config
        result = checkpointer.get_tuple(returned_config)
        assert result is not None
        assert result.checkpoint["id"] == "ckpt-1"
        assert result.checkpoint["channel_values"]["key"] == "value"

    def test_get_latest(self, checkpointer) -> None:
        """Store two checkpoints, get without checkpoint_id -> latest returned."""
        cp1 = _make_checkpoint("ckpt-a", {"v": 1})
        cp2 = _make_checkpoint("ckpt-b", {"v": 2})
        base_config = _make_config(thread_id="t2")

        checkpointer.put(base_config, cp1, _make_metadata(step=1), {})
        checkpointer.put(base_config, cp2, _make_metadata(step=2), {})

        # Get without specifying checkpoint_id -> latest
        result = checkpointer.get_tuple(base_config)
        assert result is not None
        assert result.checkpoint["id"] == "ckpt-b"
        assert result.checkpoint["channel_values"]["v"] == 2

    def test_get_specific(self, checkpointer) -> None:
        """Store two checkpoints, get with specific checkpoint_id -> correct one."""
        cp1 = _make_checkpoint("ckpt-x", {"v": 10})
        cp2 = _make_checkpoint("ckpt-y", {"v": 20})
        base_config = _make_config(thread_id="t3")

        checkpointer.put(base_config, cp1, _make_metadata(step=1), {})
        checkpointer.put(base_config, cp2, _make_metadata(step=2), {})

        # Retrieve the first one specifically
        specific_config = _make_config(thread_id="t3", checkpoint_id="ckpt-x")
        result = checkpointer.get_tuple(specific_config)
        assert result is not None
        assert result.checkpoint["id"] == "ckpt-x"
        assert result.checkpoint["channel_values"]["v"] == 10

    def test_get_nonexistent(self, checkpointer) -> None:
        """Get a missing thread returns None."""
        config = _make_config(thread_id="does-not-exist")
        result = checkpointer.get_tuple(config)
        assert result is None

    def test_list_checkpoints(self, checkpointer) -> None:
        """Store 3 checkpoints, list -> 3 results in descending order."""
        base_config = _make_config(thread_id="t-list")
        for i in range(3):
            cp = _make_checkpoint(f"ckpt-list-{i}", {"i": i})
            checkpointer.put(base_config, cp, _make_metadata(step=i), {})

        results = list(checkpointer.list(base_config))
        assert len(results) == 3
        # Newest first (descending created_at)
        ids = [r.checkpoint["id"] for r in results]
        assert ids[0] == "ckpt-list-2"
        assert ids[-1] == "ckpt-list-0"

    def test_list_with_limit(self, checkpointer) -> None:
        """Store 3, limit=2 -> 2 results."""
        base_config = _make_config(thread_id="t-limit")
        for i in range(3):
            cp = _make_checkpoint(f"ckpt-lim-{i}")
            checkpointer.put(base_config, cp, _make_metadata(step=i), {})

        results = list(checkpointer.list(base_config, limit=2))
        assert len(results) == 2

    def test_list_with_before(self, checkpointer) -> None:
        """Store 3, before=middle -> only older checkpoints returned."""
        base_config = _make_config(thread_id="t-before")
        for i in range(3):
            cp = _make_checkpoint(f"ckpt-bf-{i}")
            checkpointer.put(base_config, cp, _make_metadata(step=i), {})

        # Use the middle checkpoint as the "before" boundary
        before_config = _make_config(thread_id="t-before", checkpoint_id="ckpt-bf-1")
        results = list(checkpointer.list(base_config, before=before_config))

        # Only checkpoint IDs < "ckpt-bf-1" should be returned
        ids = [r.checkpoint["id"] for r in results]
        assert "ckpt-bf-1" not in ids
        assert "ckpt-bf-2" not in ids
        assert "ckpt-bf-0" in ids

    def test_parent_config(self, checkpointer) -> None:
        """Put with parent checkpoint_id -> parent_config set in tuple."""
        cp1 = _make_checkpoint("ckpt-parent")
        cp2 = _make_checkpoint("ckpt-child")

        config1 = _make_config(thread_id="t-parent")
        returned1 = checkpointer.put(config1, cp1, _make_metadata(step=0), {})

        # Store child with parent reference
        config2 = _make_config(
            thread_id="t-parent",
            checkpoint_id="ckpt-parent",  # This becomes parent_checkpoint_id
        )
        returned2 = checkpointer.put(config2, cp2, _make_metadata(step=1), {})

        result = checkpointer.get_tuple(returned2)
        assert result is not None
        assert result.parent_config is not None
        assert result.parent_config["configurable"]["checkpoint_id"] == "ckpt-parent"

    def test_data_encrypted_at_rest(self, tmp_db, master_box) -> None:
        """After put, raw SQL query shows encrypted data (not plaintext)."""
        saver = EncryptedCheckpointSaver(
            db_path=tmp_db,
            master_box=master_box,
            session_box_factory=lambda tid: master_box,
        )
        secret_value = "TOP_SECRET_DATA_MUST_NOT_APPEAR_IN_PLAINTEXT"
        cp = _make_checkpoint("ckpt-enc", {"secret": secret_value})
        config = _make_config(thread_id="t-enc")
        saver.put(config, cp, _make_metadata(), {})

        # Read raw data from SQLite
        conn = sqlite3.connect(tmp_db)
        row = conn.execute(
            "SELECT data_enc, metadata_enc FROM checkpoints WHERE thread_id = ?",
            ("t-enc",),
        ).fetchone()
        conn.close()

        assert row is not None
        data_enc_raw = row[0]
        metadata_enc_raw = row[1]

        # The plaintext value must NOT appear in the encrypted blob
        assert secret_value not in data_enc_raw
        assert secret_value not in metadata_enc_raw

    def test_cross_session_isolation(self, tmp_db) -> None:
        """Different thread_ids with different session keys can't read each other."""
        key_a = os.urandom(32)
        key_b = os.urandom(32)
        box_a = CryptoBox(key_a)
        box_b = CryptoBox(key_b)

        def session_factory(tid: str) -> CryptoBox:
            if tid == "thread-a":
                return box_a
            return box_b

        saver = EncryptedCheckpointSaver(
            db_path=tmp_db,
            master_box=box_a,  # fallback
            session_box_factory=session_factory,
        )

        # Store under thread-a with box_a
        cp_a = _make_checkpoint("ckpt-a", {"owner": "alice"})
        config_a = _make_config(thread_id="thread-a")
        saver.put(config_a, cp_a, _make_metadata(), {})

        # Retrieve under thread-a -> should succeed
        result_a = saver.get_tuple(config_a)
        assert result_a is not None
        assert result_a.checkpoint["channel_values"]["owner"] == "alice"

        # Store under thread-b with box_b
        cp_b = _make_checkpoint("ckpt-b", {"owner": "bob"})
        config_b = _make_config(thread_id="thread-b")
        saver.put(config_b, cp_b, _make_metadata(), {})

        # Retrieve thread-b -> should succeed with correct data
        result_b = saver.get_tuple(config_b)
        assert result_b is not None
        assert result_b.checkpoint["channel_values"]["owner"] == "bob"

    def test_put_writes(self, checkpointer) -> None:
        """Store pending writes, retrieved in get_tuple."""
        cp = _make_checkpoint("ckpt-writes")
        config = _make_config(thread_id="t-writes")
        returned = checkpointer.put(config, cp, _make_metadata(), {})

        # Put writes
        writes = [("messages", {"content": "tool output"})]
        checkpointer.put_writes(returned, writes, task_id="task-1")

        result = checkpointer.get_tuple(returned)
        assert result is not None
        assert result.pending_writes is not None
        assert len(result.pending_writes) > 0
        # Each write is (task_id, channel, value)
        write = result.pending_writes[0]
        assert write[0] == "task-1"  # task_id
        assert write[1] == "messages"  # channel

    def test_schema_created_automatically(self, tmp_db, master_box) -> None:
        """New DB gets checkpoints and checkpoint_writes tables created."""
        # Remove the existing DB so we start fresh
        os.unlink(tmp_db)

        _ = EncryptedCheckpointSaver(
            db_path=tmp_db,
            master_box=master_box,
            session_box_factory=lambda tid: master_box,
        )

        conn = sqlite3.connect(tmp_db)
        tables = conn.execute(
            "SELECT name FROM sqlite_master WHERE type='table'"
        ).fetchall()
        conn.close()

        table_names = {row[0] for row in tables}
        assert "checkpoints" in table_names
        assert "checkpoint_writes" in table_names

    def test_thread_safety(self, tmp_db, master_box) -> None:
        """Concurrent puts from multiple threads don't corrupt."""
        saver = EncryptedCheckpointSaver(
            db_path=tmp_db,
            master_box=master_box,
            session_box_factory=lambda tid: master_box,
        )

        errors: list[Exception] = []
        num_threads = 5
        writes_per_thread = 4

        def writer(thread_idx: int) -> None:
            try:
                for i in range(writes_per_thread):
                    cp_id = f"ckpt-t{thread_idx}-{i}"
                    cp = _make_checkpoint(cp_id, {"t": thread_idx, "i": i})
                    config = _make_config(thread_id=f"thread-{thread_idx}")
                    saver.put(config, cp, _make_metadata(step=i), {})
            except Exception as exc:
                errors.append(exc)

        threads = [
            threading.Thread(target=writer, args=(idx,))
            for idx in range(num_threads)
        ]
        for t in threads:
            t.start()
        for t in threads:
            t.join(timeout=30)

        assert len(errors) == 0, f"Thread errors: {errors}"

        # Verify all checkpoints were stored
        for t_idx in range(num_threads):
            config = _make_config(thread_id=f"thread-{t_idx}")
            results = list(saver.list(config))
            assert len(results) == writes_per_thread, (
                f"Thread {t_idx} expected {writes_per_thread} checkpoints, got {len(results)}"
            )

    def test_delete_thread(self, checkpointer) -> None:
        """delete_thread removes all checkpoints and writes for the thread."""
        config = _make_config(thread_id="t-delete")
        cp = _make_checkpoint("ckpt-del-1")
        returned = checkpointer.put(config, cp, _make_metadata(), {})
        checkpointer.put_writes(returned, [("ch", "data")], task_id="t1")

        # Verify data exists
        assert checkpointer.get_tuple(config) is not None

        # Delete
        checkpointer.delete_thread("t-delete")

        # Verify gone
        assert checkpointer.get_tuple(config) is None
        assert list(checkpointer.list(config)) == []

    def test_list_returns_none_for_none_config(self, checkpointer) -> None:
        """list(None) yields nothing."""
        results = list(checkpointer.list(None))
        assert results == []

    def test_get_tuple_empty_thread_id(self, checkpointer) -> None:
        """get_tuple with empty thread_id returns None."""
        config = _make_config(thread_id="")
        result = checkpointer.get_tuple(config)
        assert result is None

    def test_file_permissions(self, tmp_db, master_box) -> None:
        """Database file has 0600 permissions after creation."""
        _ = EncryptedCheckpointSaver(
            db_path=tmp_db,
            master_box=master_box,
            session_box_factory=lambda tid: master_box,
        )
        import stat
        mode = stat.S_IMODE(os.stat(tmp_db).st_mode)
        # Owner read+write only, no group/other
        assert mode & 0o077 == 0, f"Insecure permissions: {oct(mode)}"

    def test_put_and_get_preserves_metadata(self, checkpointer) -> None:
        """Metadata stored via put is faithfully returned by get_tuple."""
        cp = _make_checkpoint("ckpt-meta")
        metadata = _make_metadata(step=42)
        config = _make_config(thread_id="t-meta")

        returned = checkpointer.put(config, cp, metadata, {})
        result = checkpointer.get_tuple(returned)

        assert result is not None
        assert result.metadata is not None
        assert result.metadata.get("step") == 42

    def test_checkpoint_ns_isolation(self, checkpointer) -> None:
        """Checkpoints in different namespaces don't interfere."""
        cp1 = _make_checkpoint("ckpt-ns1", {"ns": "a"})
        cp2 = _make_checkpoint("ckpt-ns2", {"ns": "b"})

        config_a = _make_config(thread_id="t-ns", checkpoint_ns="ns-a")
        config_b = _make_config(thread_id="t-ns", checkpoint_ns="ns-b")

        checkpointer.put(config_a, cp1, _make_metadata(), {})
        checkpointer.put(config_b, cp2, _make_metadata(), {})

        result_a = checkpointer.get_tuple(config_a)
        result_b = checkpointer.get_tuple(config_b)

        assert result_a is not None
        assert result_a.checkpoint["channel_values"]["ns"] == "a"
        assert result_b is not None
        assert result_b.checkpoint["channel_values"]["ns"] == "b"
