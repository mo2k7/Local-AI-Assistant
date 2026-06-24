"""Encrypted LangGraph checkpoint saver backed by AES-256-GCM SQLite storage.

Security model
--------------
Every checkpoint and its metadata are encrypted at rest using AES-256-GCM before
being written to SQLite.  Encryption keys follow the project's existing envelope
encryption pattern:

* Each LangGraph *thread_id* is mapped to a session-specific Data Encryption Key
  (DEK) via the ``session_box_factory`` callback, which resolves to
  ``MemoryStore._session_box``.
* If no session DEK exists for a thread (e.g. the session has not been created in
  MemoryStore yet), the ``master_box`` is used as a fallback so that checkpoint
  data is *never* stored in plaintext.
* The AES-256-GCM nonce is generated per-encryption call (12 random bytes) and
  stored alongside the ciphertext in the project's ``EncryptedBlob`` JSON format.
* Pending writes (intermediate task outputs) are encrypted with the same key.

The SQLite database uses WAL journal mode for concurrent read performance and
enforces POSIX 0600 file permissions to prevent other users from reading the
encrypted data.
"""

from __future__ import annotations

import json
import logging
import sqlite3
import stat
import threading
import time
from collections.abc import Iterator, Sequence
from contextlib import contextmanager
from pathlib import Path
from typing import Any, Callable, Optional

from cryptography.exceptions import InvalidTag
from langchain_core.runnables import RunnableConfig

from langgraph.checkpoint.base import (
    WRITES_IDX_MAP,
    BaseCheckpointSaver,
    ChannelVersions,
    Checkpoint,
    CheckpointMetadata,
    CheckpointTuple,
    get_checkpoint_id,
    get_checkpoint_metadata,
)
from langgraph.checkpoint.serde.jsonplus import JsonPlusSerializer

from agent_host.memory.crypto import CryptoBox

logger = logging.getLogger(__name__)

# ---------------------------------------------------------------------------
# SQLite retry settings – match the project convention from store.py
# ---------------------------------------------------------------------------
_BUSY_RETRIES = 5
_BUSY_RETRY_BASE_DELAY_S = 0.020  # 20 ms


def _is_lock_error(exc: sqlite3.OperationalError) -> bool:
    """Return True if *exc* is a transient LOCKED or BUSY error."""
    detail = str(exc).lower()
    return "locked" in detail or "busy" in detail


def _execute_with_retry(
    conn: sqlite3.Connection,
    sql: str,
    params: tuple[Any, ...] = (),
) -> sqlite3.Cursor:
    """Execute *sql* with automatic retry on LOCKED/BUSY errors."""
    for attempt in range(_BUSY_RETRIES + 1):
        try:
            return conn.execute(sql, params)
        except sqlite3.OperationalError as exc:
            if not _is_lock_error(exc) or attempt >= _BUSY_RETRIES:
                raise
            delay = _BUSY_RETRY_BASE_DELAY_S * (attempt + 1)
            logger.warning(
                "checkpointer_sqlite_retry",
                extra={
                    "component": "checkpointer.sqlite",
                    "attempt": attempt + 1,
                    "delay_s": round(delay, 4),
                    "error": str(exc),
                    "sql_preview": sql[:180],
                },
            )
            time.sleep(delay)
    # Unreachable, but keeps mypy happy.
    raise RuntimeError("retry loop exited without result")  # pragma: no cover


# ---------------------------------------------------------------------------
# Schema DDL
# ---------------------------------------------------------------------------
_SCHEMA_SQL = """
CREATE TABLE IF NOT EXISTS checkpoints (
    thread_id       TEXT NOT NULL,
    checkpoint_ns   TEXT NOT NULL DEFAULT '',
    checkpoint_id   TEXT NOT NULL,
    parent_checkpoint_id TEXT,
    data_enc        TEXT NOT NULL,
    metadata_enc    TEXT NOT NULL,
    created_at      REAL NOT NULL,
    PRIMARY KEY (thread_id, checkpoint_ns, checkpoint_id)
);

CREATE INDEX IF NOT EXISTS idx_checkpoints_thread
    ON checkpoints (thread_id, checkpoint_ns, created_at DESC);

CREATE TABLE IF NOT EXISTS checkpoint_writes (
    thread_id       TEXT NOT NULL,
    checkpoint_ns   TEXT NOT NULL DEFAULT '',
    checkpoint_id   TEXT NOT NULL,
    task_id         TEXT NOT NULL,
    idx             INTEGER NOT NULL,
    channel         TEXT NOT NULL,
    type            TEXT,
    value_enc       TEXT,
    task_path       TEXT NOT NULL DEFAULT '',
    PRIMARY KEY (thread_id, checkpoint_ns, checkpoint_id, task_id, idx)
);
"""


# ---------------------------------------------------------------------------
# EncryptedCheckpointSaver
# ---------------------------------------------------------------------------
class EncryptedCheckpointSaver(BaseCheckpointSaver[int]):
    """LangGraph ``BaseCheckpointSaver`` that encrypts all data at rest.

    Checkpoint payloads and metadata are serialized with
    ``JsonPlusSerializer``, then encrypted via the project's ``CryptoBox``
    (AES-256-GCM) before being stored in an SQLite database.  On read the
    process is reversed: decrypt then deserialize.

    Thread-safety is guaranteed by a ``threading.Lock`` around all write
    operations (``put`` and ``put_writes``).  Reads are lock-free because
    SQLite WAL mode allows concurrent readers.

    Parameters
    ----------
    db_path:
        Filesystem path to the SQLite database.  May be the same file used
        by ``MemoryStore``.
    master_box:
        A ``CryptoBox`` initialised with the master encryption key.  Used as
        a fallback when no session-specific key exists for a thread.
    session_box_factory:
        A callable that accepts a *thread_id* (``str``) and returns a
        ``CryptoBox`` bound to the session DEK for that thread.  Typically
        ``MemoryStore._session_box``.
    """

    serde: JsonPlusSerializer

    def __init__(
        self,
        db_path: str,
        master_box: CryptoBox,
        session_box_factory: Callable[[str], CryptoBox],
    ) -> None:
        super().__init__(serde=JsonPlusSerializer())
        self._db_path = Path(db_path)
        self._master_box = master_box
        self._session_box_factory = session_box_factory
        self._write_lock = threading.Lock()
        self._ensure_schema()

    # ------------------------------------------------------------------
    # private helpers
    # ------------------------------------------------------------------
    @contextmanager
    def _connect(self) -> Iterator[sqlite3.Connection]:
        """Yield a WAL-mode SQLite connection with a 10 s busy timeout."""
        conn = sqlite3.connect(str(self._db_path), timeout=10.0)
        try:
            conn.row_factory = sqlite3.Row
            conn.execute("PRAGMA journal_mode=WAL;")
            conn.execute("PRAGMA foreign_keys=ON;")
            conn.execute("PRAGMA synchronous=NORMAL;")
            with conn:
                yield conn
        finally:
            conn.close()

    def _ensure_schema(self) -> None:
        """Create checkpoint tables if they do not already exist."""
        self._db_path.parent.mkdir(parents=True, exist_ok=True)
        with self._connect() as conn:
            conn.executescript(_SCHEMA_SQL)
        # Enforce restrictive file permissions (owner-only rw).
        self._enforce_permissions(self._db_path)

    @staticmethod
    def _enforce_permissions(path: Path) -> None:
        """Set file to 0600 and verify no group/other bits leak."""
        try:
            path.chmod(0o600)
        except PermissionError:
            logger.warning(
                "checkpointer_permission_error",
                extra={"path": str(path)},
            )
            return
        actual = stat.S_IMODE(path.stat().st_mode)
        if actual & 0o077:
            logger.error(
                "checkpointer_insecure_permissions",
                extra={"path": str(path), "mode": oct(actual)},
            )

    def _box_for_thread(self, thread_id: str) -> CryptoBox:
        """Return the best available ``CryptoBox`` for *thread_id*.

        Tries the session-specific DEK first; falls back to the master box
        so that checkpoint data is *never* written in plaintext.
        """
        try:
            return self._session_box_factory(thread_id)
        except Exception:
            logger.debug(
                "checkpointer_session_box_fallback",
                extra={"thread_id": thread_id},
            )
            return self._master_box

    # ------------------------------------------------------------------
    # Encryption helpers
    # ------------------------------------------------------------------
    def _encrypt(self, box: CryptoBox, data: bytes, aad: bytes = b"") -> str:
        """Encrypt raw bytes, returning EncryptedBlob JSON."""
        return box.encrypt_bytes(data, aad=aad)

    def _decrypt_bytes(self, box: CryptoBox, payload: str, aad: bytes = b"") -> Optional[bytes]:
        """Decrypt an EncryptedBlob JSON payload; return None on tamper/corruption."""
        try:
            return box.decrypt_bytes(payload, aad=aad)
        except (InvalidTag, Exception) as exc:
            logger.warning(
                "checkpointer_decrypt_failure",
                extra={"error_type": type(exc).__name__, "error": str(exc)},
            )
            return None

    def _encrypt_text(self, box: CryptoBox, text: str, aad: bytes = b"") -> str:
        """Encrypt a text string, returning EncryptedBlob JSON."""
        return box.encrypt_text(text, aad=aad)

    def _decrypt_text(self, box: CryptoBox, payload: str, aad: bytes = b"") -> Optional[str]:
        """Decrypt an EncryptedBlob JSON text payload; return None on tamper."""
        try:
            return box.decrypt_text(payload, aad=aad)
        except (InvalidTag, Exception) as exc:
            logger.warning(
                "checkpointer_decrypt_text_failure",
                extra={"error_type": type(exc).__name__, "error": str(exc)},
            )
            return None

    # ------------------------------------------------------------------
    # Serialization helpers
    # ------------------------------------------------------------------
    def _serialize_and_encrypt(
        self,
        box: CryptoBox,
        obj: Any,
        aad: bytes = b"",
    ) -> str:
        """Serialize *obj* with serde, then encrypt the resulting bytes."""
        type_tag, raw_bytes = self.serde.dumps_typed(obj)
        # Store type_tag + raw_bytes together so we can reconstruct the
        # (type_tag, bytes) tuple needed by loads_typed on the other side.
        envelope = json.dumps({"t": type_tag, "d": raw_bytes.hex()})
        return self._encrypt_text(box, envelope, aad=aad)

    def _decrypt_and_deserialize(
        self,
        box: CryptoBox,
        payload: str,
        aad: bytes = b"",
    ) -> Any:
        """Decrypt *payload* and deserialize back to a Python object.

        Returns ``None`` if decryption or deserialization fails.
        """
        plaintext = self._decrypt_text(box, payload, aad=aad)
        if plaintext is None:
            return None
        try:
            envelope = json.loads(plaintext)
            type_tag: str = envelope["t"]
            raw_bytes: bytes = bytes.fromhex(envelope["d"])
            return self.serde.loads_typed((type_tag, raw_bytes))
        except Exception as exc:
            logger.warning(
                "checkpointer_deserialize_failure",
                extra={"error_type": type(exc).__name__, "error": str(exc)},
            )
            return None

    # ------------------------------------------------------------------
    # pending writes helpers
    # ------------------------------------------------------------------
    def _load_pending_writes(
        self,
        conn: sqlite3.Connection,
        thread_id: str,
        checkpoint_ns: str,
        checkpoint_id: str,
        box: CryptoBox,
    ) -> list[tuple[str, str, Any]]:
        """Load and decrypt pending writes for a checkpoint."""
        rows = _execute_with_retry(
            conn,
            "SELECT task_id, idx, channel, type, value_enc "
            "FROM checkpoint_writes "
            "WHERE thread_id = ? AND checkpoint_ns = ? AND checkpoint_id = ? "
            "ORDER BY idx",
            (thread_id, checkpoint_ns, checkpoint_id),
        ).fetchall()

        writes: list[tuple[str, str, Any]] = []
        for row in rows:
            value_enc = row["value_enc"]
            if value_enc:
                value = self._decrypt_and_deserialize(
                    box, value_enc, aad=checkpoint_id.encode("utf-8")
                )
            else:
                value = None
            writes.append((row["task_id"], row["channel"], value))
        return writes

    def _build_parent_config(
        self,
        thread_id: str,
        checkpoint_ns: str,
        parent_checkpoint_id: Optional[str],
    ) -> Optional[RunnableConfig]:
        if not parent_checkpoint_id:
            return None
        return {
            "configurable": {
                "thread_id": thread_id,
                "checkpoint_ns": checkpoint_ns,
                "checkpoint_id": parent_checkpoint_id,
            }
        }

    # ------------------------------------------------------------------
    # BaseCheckpointSaver interface
    # ------------------------------------------------------------------
    def get_tuple(self, config: RunnableConfig) -> Optional[CheckpointTuple]:
        """Fetch a single checkpoint, decrypting data and metadata.

        If ``config["configurable"]`` contains a ``checkpoint_id`` the exact
        row is fetched.  Otherwise the latest checkpoint for the thread is
        returned.
        """
        thread_id: str = config["configurable"]["thread_id"]
        if not thread_id:
            return None
        checkpoint_ns: str = config["configurable"].get("checkpoint_ns", "")
        checkpoint_id = get_checkpoint_id(config)
        box = self._box_for_thread(thread_id)

        with self._connect() as conn:
            if checkpoint_id:
                row = _execute_with_retry(
                    conn,
                    "SELECT checkpoint_id, parent_checkpoint_id, data_enc, "
                    "metadata_enc, created_at "
                    "FROM checkpoints "
                    "WHERE thread_id = ? AND checkpoint_ns = ? AND checkpoint_id = ?",
                    (thread_id, checkpoint_ns, checkpoint_id),
                ).fetchone()
            else:
                row = _execute_with_retry(
                    conn,
                    "SELECT checkpoint_id, parent_checkpoint_id, data_enc, "
                    "metadata_enc, created_at "
                    "FROM checkpoints "
                    "WHERE thread_id = ? AND checkpoint_ns = ? "
                    "ORDER BY created_at DESC LIMIT 1",
                    (thread_id, checkpoint_ns),
                ).fetchone()

            if row is None:
                return None

            found_checkpoint_id: str = row["checkpoint_id"]
            aad = found_checkpoint_id.encode("utf-8")

            checkpoint_data = self._decrypt_and_deserialize(box, row["data_enc"], aad=aad)
            if checkpoint_data is None:
                logger.warning(
                    "checkpointer_corrupt_checkpoint",
                    extra={"thread_id": thread_id, "checkpoint_id": found_checkpoint_id},
                )
                return None

            metadata = self._decrypt_and_deserialize(box, row["metadata_enc"], aad=aad)
            if metadata is None:
                metadata = {}

            pending_writes = self._load_pending_writes(
                conn, thread_id, checkpoint_ns, found_checkpoint_id, box,
            )

            result_config: RunnableConfig = {
                "configurable": {
                    "thread_id": thread_id,
                    "checkpoint_ns": checkpoint_ns,
                    "checkpoint_id": found_checkpoint_id,
                }
            }

            return CheckpointTuple(
                config=result_config,
                checkpoint=checkpoint_data,
                metadata=metadata,
                parent_config=self._build_parent_config(
                    thread_id, checkpoint_ns, row["parent_checkpoint_id"],
                ),
                pending_writes=pending_writes,
            )

    def list(
        self,
        config: Optional[RunnableConfig],
        *,
        filter: Optional[dict[str, Any]] = None,
        before: Optional[RunnableConfig] = None,
        limit: Optional[int] = None,
    ) -> Iterator[CheckpointTuple]:
        """Yield checkpoint tuples matching the given criteria, newest first.

        Checkpoints are decrypted on the fly.  Rows that fail decryption are
        silently skipped (logged at WARNING level).
        """
        if config is None:
            return

        thread_id: str = config["configurable"]["thread_id"]
        if not thread_id:
            return
        checkpoint_ns: str = config["configurable"].get("checkpoint_ns", "")
        box = self._box_for_thread(thread_id)

        query = (
            "SELECT checkpoint_id, parent_checkpoint_id, data_enc, "
            "metadata_enc, created_at "
            "FROM checkpoints "
            "WHERE thread_id = ? AND checkpoint_ns = ?"
        )
        params: list[Any] = [thread_id, checkpoint_ns]

        if before is not None:
            before_checkpoint_id = get_checkpoint_id(before)
            if before_checkpoint_id:
                # Retrieve the created_at of the 'before' checkpoint to use
                # as a filter boundary.  Checkpoint IDs are UUIDs / ISO
                # timestamps that sort lexicographically, so we compare on
                # checkpoint_id directly for a correct monotonic ordering.
                query += " AND checkpoint_id < ?"
                params.append(before_checkpoint_id)

        query += " ORDER BY created_at DESC"

        if limit is not None and limit > 0:
            query += " LIMIT ?"
            params.append(limit)

        with self._connect() as conn:
            rows = _execute_with_retry(conn, query, tuple(params)).fetchall()

        for row in rows:
            found_id: str = row["checkpoint_id"]
            aad = found_id.encode("utf-8")

            checkpoint_data = self._decrypt_and_deserialize(box, row["data_enc"], aad=aad)
            if checkpoint_data is None:
                continue

            metadata = self._decrypt_and_deserialize(box, row["metadata_enc"], aad=aad)
            if metadata is None:
                metadata = {}

            # Apply metadata filter if provided.
            if filter and not all(
                metadata.get(k) == v for k, v in filter.items()
            ):
                continue

            with self._connect() as conn2:
                pending_writes = self._load_pending_writes(
                    conn2, thread_id, checkpoint_ns, found_id, box,
                )

            yield CheckpointTuple(
                config={
                    "configurable": {
                        "thread_id": thread_id,
                        "checkpoint_ns": checkpoint_ns,
                        "checkpoint_id": found_id,
                    }
                },
                checkpoint=checkpoint_data,
                metadata=metadata,
                parent_config=self._build_parent_config(
                    thread_id, checkpoint_ns, row["parent_checkpoint_id"],
                ),
                pending_writes=pending_writes,
            )

    def put(
        self,
        config: RunnableConfig,
        checkpoint: Checkpoint,
        metadata: CheckpointMetadata,
        new_versions: ChannelVersions,
    ) -> RunnableConfig:
        """Encrypt and persist a checkpoint.

        The full checkpoint dict (including ``channel_values``) is serialized,
        encrypted, and stored as a single ciphertext blob.  Metadata is
        encrypted separately so it can be filtered without decrypting the
        (potentially large) checkpoint payload in the future.

        Returns the new ``RunnableConfig`` pointing at the stored checkpoint.
        """
        thread_id: str = config["configurable"]["thread_id"]
        checkpoint_ns: str = config["configurable"].get("checkpoint_ns", "")
        checkpoint_id: str = checkpoint["id"]
        parent_checkpoint_id: Optional[str] = config["configurable"].get("checkpoint_id")
        box = self._box_for_thread(thread_id)
        aad = checkpoint_id.encode("utf-8")
        now = time.time()

        enriched_metadata = get_checkpoint_metadata(config, metadata)

        data_enc = self._serialize_and_encrypt(box, checkpoint, aad=aad)
        metadata_enc = self._serialize_and_encrypt(box, enriched_metadata, aad=aad)

        with self._write_lock:
            with self._connect() as conn:
                _execute_with_retry(
                    conn,
                    "INSERT OR REPLACE INTO checkpoints "
                    "(thread_id, checkpoint_ns, checkpoint_id, "
                    "parent_checkpoint_id, data_enc, metadata_enc, created_at) "
                    "VALUES (?, ?, ?, ?, ?, ?, ?)",
                    (
                        thread_id,
                        checkpoint_ns,
                        checkpoint_id,
                        parent_checkpoint_id,
                        data_enc,
                        metadata_enc,
                        now,
                    ),
                )

        return {
            "configurable": {
                "thread_id": thread_id,
                "checkpoint_ns": checkpoint_ns,
                "checkpoint_id": checkpoint_id,
            }
        }

    def put_writes(
        self,
        config: RunnableConfig,
        writes: Sequence[tuple[str, Any]],
        task_id: str,
        task_path: str = "",
    ) -> None:
        """Encrypt and persist intermediate writes for a checkpoint.

        Each ``(channel, value)`` pair is individually serialized, encrypted,
        and stored.  Special channels (``__error__``, ``__interrupt__``, etc.)
        receive deterministic index values via ``WRITES_IDX_MAP`` so that
        LangGraph can locate them reliably.
        """
        thread_id: str = config["configurable"]["thread_id"]
        checkpoint_ns: str = config["configurable"].get("checkpoint_ns", "")
        checkpoint_id: str = config["configurable"]["checkpoint_id"]
        box = self._box_for_thread(thread_id)
        aad = checkpoint_id.encode("utf-8")

        with self._write_lock:
            with self._connect() as conn:
                # Pre-fetch existing writes to skip duplicates for
                # non-negative indexes (mirrors InMemorySaver behaviour).
                existing_keys: set[tuple[str, int]] = set()
                existing_rows = _execute_with_retry(
                    conn,
                    "SELECT task_id, idx FROM checkpoint_writes "
                    "WHERE thread_id = ? AND checkpoint_ns = ? AND checkpoint_id = ?",
                    (thread_id, checkpoint_ns, checkpoint_id),
                ).fetchall()
                for erow in existing_rows:
                    existing_keys.add((erow["task_id"], erow["idx"]))

                for idx, (channel, value) in enumerate(writes):
                    mapped_idx = WRITES_IDX_MAP.get(channel, idx)
                    inner_key = (task_id, mapped_idx)

                    # Skip duplicates for non-negative indexes.
                    if mapped_idx >= 0 and inner_key in existing_keys:
                        continue

                    type_tag, raw_bytes = self.serde.dumps_typed(value)
                    envelope = json.dumps({"t": type_tag, "d": raw_bytes.hex()})
                    value_enc = self._encrypt_text(box, envelope, aad=aad)

                    _execute_with_retry(
                        conn,
                        "INSERT OR REPLACE INTO checkpoint_writes "
                        "(thread_id, checkpoint_ns, checkpoint_id, "
                        "task_id, idx, channel, type, value_enc, task_path) "
                        "VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)",
                        (
                            thread_id,
                            checkpoint_ns,
                            checkpoint_id,
                            task_id,
                            mapped_idx,
                            channel,
                            type_tag,
                            value_enc,
                            task_path,
                        ),
                    )
                    existing_keys.add(inner_key)

    def delete_thread(self, thread_id: str) -> None:
        """Delete all checkpoints and writes for *thread_id*."""
        with self._write_lock:
            with self._connect() as conn:
                _execute_with_retry(
                    conn,
                    "DELETE FROM checkpoint_writes WHERE thread_id = ?",
                    (thread_id,),
                )
                _execute_with_retry(
                    conn,
                    "DELETE FROM checkpoints WHERE thread_id = ?",
                    (thread_id,),
                )
