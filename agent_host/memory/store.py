"""Encrypted SQLite persistence for session and semantic memory."""

from __future__ import annotations

import json
import logging
import os
import re
import sqlite3
import stat
import threading
import time
import uuid
from contextlib import AbstractContextManager, contextmanager, nullcontext
from pathlib import Path
from typing import Any, Callable, TypeVar, TYPE_CHECKING, cast

from cryptography.exceptions import InvalidTag
from agent_host.contracts.types.errors import MemoryStoreError  # noqa: F401
from agent_host.contracts.types.projects import MemoryScope, is_project_id

from .crypto import CryptoBox, compute_hmac, verify_hmac
from .purpose_keys import KeyPurpose as KeyPurpose, derive_purpose_key
from .retriever import encode_text_semantic
if TYPE_CHECKING:
    from .embeddings import EmbeddingService
from .types import MemoryKind, MemoryMode, MemoryRecord, SessionMessage, SessionRecord

logger = logging.getLogger(__name__)

def _safe_int(raw: str, default: int) -> int:
    """Parse *raw* as an integer, returning *default* on failure."""
    try:
        return int(raw)
    except (ValueError, TypeError):
        return default


def _safe_float(raw: str, default: float) -> float:
    """Parse *raw* as a float, returning *default* on failure."""
    try:
        return float(raw)
    except (ValueError, TypeError):
        return default


T = TypeVar("T")


class _DBMetricsCollector:
    """Thread-safe SQLite contention + latency metrics collector."""

    def __init__(self) -> None:
        self._lock = threading.Lock()
        self._buckets_ms = (1, 5, 10, 25, 50, 100, 250, 500, 1000)
        self._histogram: dict[str, int] = {self._bucket_name(limit): 0 for limit in self._buckets_ms}
        self._histogram["gt_1000ms"] = 0
        self._total_queries = 0
        self._total_locked = 0
        self._total_busy = 0
        self._total_retries = 0
        self._total_failures = 0

    @staticmethod
    def _bucket_name(limit: int) -> str:
        return f"le_{limit}ms"

    def record(
        self,
        *,
        latency_ms: float,
        retries: int,
        locked: bool,
        busy: bool,
        failed: bool,
    ) -> None:
        with self._lock:
            self._total_queries += 1
            self._total_retries += max(0, retries)
            if locked:
                self._total_locked += 1
            if busy:
                self._total_busy += 1
            if failed:
                self._total_failures += 1

            bucket_key = "gt_1000ms"
            for limit in self._buckets_ms:
                if latency_ms <= limit:
                    bucket_key = self._bucket_name(limit)
                    break
            self._histogram[bucket_key] += 1

    def snapshot(self) -> dict[str, Any]:
        with self._lock:
            return {
                "queries_total": self._total_queries,
                "retries_total": self._total_retries,
                "locked_events": self._total_locked,
                "busy_events": self._total_busy,
                "failures_total": self._total_failures,
                "latency_histogram": dict(self._histogram),
            }


_DB_METRICS = _DBMetricsCollector()


def get_db_metrics_snapshot() -> dict[str, Any]:
    return _DB_METRICS.snapshot()


class _InstrumentedConnection(sqlite3.Connection):
    """sqlite3 connection with busy/locked retries and latency tracking."""

    _retry_attempts = max(0, _safe_int(os.environ.get("AI_AGENT_SQLITE_BUSY_RETRIES", "5"), 5))
    _retry_delay_seconds = max(
        0.0,
        _safe_float(os.environ.get("AI_AGENT_SQLITE_BUSY_RETRY_DELAY_MS", "20"), 20.0) / 1000.0,
    )

    @staticmethod
    def _is_lock_error(exc: sqlite3.OperationalError) -> tuple[bool, bool]:
        detail = str(exc).lower()
        return ("locked" in detail, "busy" in detail)

    def execute(self, sql: str, parameters: Any = (), /) -> sqlite3.Cursor:
        super_execute = super().execute
        return self._run_with_retry("execute", sql, lambda: super_execute(sql, parameters))

    def executemany(self, sql: str, seq_of_parameters: Any, /) -> sqlite3.Cursor:
        super_executemany = super().executemany
        return self._run_with_retry(
            "executemany",
            sql,
            lambda: super_executemany(sql, seq_of_parameters),
        )

    def executescript(self, sql_script: str, /) -> sqlite3.Cursor:
        super_executescript = super().executescript
        return self._run_with_retry("executescript", sql_script, lambda: super_executescript(sql_script))

    def _run_with_retry(self, operation: str, sql: str, call: Callable[[], sqlite3.Cursor]) -> sqlite3.Cursor:
        started = time.perf_counter()
        retries = 0
        saw_locked = False
        saw_busy = False
        failed = False
        while True:
            try:
                cursor = call()
                latency_ms = (time.perf_counter() - started) * 1000.0
                _DB_METRICS.record(
                    latency_ms=latency_ms,
                    retries=retries,
                    locked=saw_locked,
                    busy=saw_busy,
                    failed=failed,
                )
                return cursor
            except sqlite3.OperationalError as exc:
                is_locked, is_busy = self._is_lock_error(exc)
                if not is_locked and not is_busy:
                    failed = True
                    latency_ms = (time.perf_counter() - started) * 1000.0
                    _DB_METRICS.record(
                        latency_ms=latency_ms,
                        retries=retries,
                        locked=saw_locked,
                        busy=saw_busy,
                        failed=failed,
                    )
                    raise
                saw_locked = saw_locked or is_locked
                saw_busy = saw_busy or is_busy
                if retries >= self._retry_attempts:
                    failed = True
                    latency_ms = (time.perf_counter() - started) * 1000.0
                    _DB_METRICS.record(
                        latency_ms=latency_ms,
                        retries=retries,
                        locked=saw_locked,
                        busy=saw_busy,
                        failed=failed,
                    )
                    logger.warning(
                        "sqlite_retry_exhausted",
                        extra={
                            "component": "db.sqlite",
                            "method": operation,
                            "duration_ms": round(latency_ms, 3),
                            "error_type": type(exc).__name__,
                            "error_message": str(exc),
                            "sql_preview": sql[:180],
                            "retry_count": retries,
                        },
                    )
                    raise
                retries += 1
                logger.warning(
                    "sqlite_locked_or_busy_retry",
                    extra={
                        "component": "db.sqlite",
                        "method": operation,
                        "error_type": type(exc).__name__,
                        "error_message": str(exc),
                        "sql_preview": sql[:180],
                        "retry_count": retries,
                    },
                )
                delay = min(self._retry_delay_seconds * (2 ** (retries - 1)), 0.5)
                time.sleep(delay)


def _sqlite_connect(path: Path) -> sqlite3.Connection:
    timeout_seconds = _safe_float(os.environ.get("AI_AGENT_SQLITE_TIMEOUT_SECONDS", "5"), 5.0)
    return sqlite3.connect(path, timeout=timeout_seconds, factory=_InstrumentedConnection)


class MemoryStore:
    """Per-session encrypted store plus global cross-session index."""

    _SCHEMA_SQL = """
        CREATE TABLE IF NOT EXISTS sessions (
            session_id TEXT PRIMARY KEY,
            title TEXT NOT NULL,
            memory_mode TEXT NOT NULL,
            created_at REAL NOT NULL,
            updated_at REAL NOT NULL,
            last_activity REAL NOT NULL,
            status TEXT NOT NULL DEFAULT 'active',
            wrapped_dek TEXT NOT NULL,
            wrap_nonce TEXT NOT NULL,
            row_hmac TEXT NOT NULL DEFAULT '',
            store_version INTEGER NOT NULL DEFAULT 0,
            project_id TEXT
        );

        CREATE INDEX IF NOT EXISTS idx_sessions_last_activity
        ON sessions(last_activity DESC);

        CREATE TABLE IF NOT EXISTS semantic_index (
            memory_id TEXT PRIMARY KEY,
            session_id TEXT NOT NULL,
            kind TEXT NOT NULL,
            fact_key TEXT NOT NULL,
            vector_json TEXT NOT NULL,
            embedding_model TEXT NOT NULL DEFAULT 'text-embedding-004',
            token_set_json TEXT NOT NULL,
            confidence REAL NOT NULL,
            updated_at REAL NOT NULL,
            FOREIGN KEY (session_id) REFERENCES sessions(session_id) ON DELETE CASCADE
        );

        CREATE INDEX IF NOT EXISTS idx_semantic_session_updated
        ON semantic_index(session_id, updated_at DESC);

        CREATE INDEX IF NOT EXISTS idx_semantic_fact_key
        ON semantic_index(fact_key);

        CREATE TABLE IF NOT EXISTS conversation_progress (
            event_key TEXT PRIMARY KEY,
            session_id TEXT NOT NULL,
            request_id TEXT NOT NULL,
            event_id TEXT NOT NULL,
            content_enc TEXT NOT NULL,
            created_at REAL NOT NULL,
            FOREIGN KEY (session_id) REFERENCES sessions(session_id) ON DELETE CASCADE
        );
        CREATE INDEX IF NOT EXISTS idx_progress_session_time
        ON conversation_progress(session_id, created_at);

        CREATE TABLE IF NOT EXISTS messages (
            message_id TEXT PRIMARY KEY,
            session_id TEXT NOT NULL,
            turn_index INTEGER NOT NULL,
            role TEXT NOT NULL,
            content_enc TEXT NOT NULL,
            created_at REAL NOT NULL,
            token_estimate INTEGER NOT NULL DEFAULT 0,
            meta_json TEXT NOT NULL DEFAULT '{}',
            FOREIGN KEY (session_id) REFERENCES sessions(session_id) ON DELETE CASCADE
        );

        CREATE INDEX IF NOT EXISTS idx_messages_session_turn
        ON messages(session_id, turn_index);

        CREATE TABLE IF NOT EXISTS summaries (
            summary_id TEXT PRIMARY KEY,
            session_id TEXT NOT NULL,
            turn_start INTEGER NOT NULL,
            turn_end INTEGER NOT NULL,
            summary_enc TEXT NOT NULL,
            created_at REAL NOT NULL,
            FOREIGN KEY (session_id) REFERENCES sessions(session_id) ON DELETE CASCADE
        );

        CREATE INDEX IF NOT EXISTS idx_summaries_session
        ON summaries(session_id, turn_end DESC, created_at DESC);

        CREATE TABLE IF NOT EXISTS semantic_memories (
            memory_id TEXT PRIMARY KEY,
            session_id TEXT NOT NULL,
            kind TEXT NOT NULL,
            fact_key TEXT NOT NULL,
            content_enc TEXT NOT NULL,
            confidence REAL NOT NULL,
            source_message_id TEXT NOT NULL,
            trust_flags_json TEXT NOT NULL,
            policy_flags_json TEXT NOT NULL,
            created_at REAL NOT NULL,
            updated_at REAL NOT NULL,
            is_deleted INTEGER NOT NULL DEFAULT 0,
            hmac TEXT NOT NULL,
            FOREIGN KEY (session_id) REFERENCES sessions(session_id) ON DELETE CASCADE
        );

        CREATE INDEX IF NOT EXISTS idx_semantic_memories_session_fact_deleted
        ON semantic_memories(session_id, fact_key, is_deleted, updated_at DESC);

        CREATE TABLE IF NOT EXISTS notes (
            note_id TEXT PRIMARY KEY,
            session_id TEXT NOT NULL,
            content_enc TEXT NOT NULL,
            title TEXT NOT NULL DEFAULT '',
            workspace_kind TEXT NOT NULL DEFAULT 'tab',
            is_default_tab INTEGER NOT NULL DEFAULT 0,
            tab_order INTEGER NOT NULL DEFAULT 0,
            is_pinned INTEGER NOT NULL DEFAULT 0,
            created_at REAL NOT NULL,
            updated_at REAL NOT NULL,
            is_deleted INTEGER NOT NULL DEFAULT 0,
            source TEXT NOT NULL DEFAULT 'user',
            FOREIGN KEY (session_id) REFERENCES sessions(session_id) ON DELETE CASCADE
        );

        CREATE INDEX IF NOT EXISTS idx_notes_session_deleted_updated
        ON notes(session_id, is_deleted, is_default_tab DESC, is_pinned DESC, tab_order ASC, updated_at DESC);

        CREATE TABLE IF NOT EXISTS note_images (
            image_id TEXT PRIMARY KEY,
            session_id TEXT NOT NULL,
            note_id TEXT NOT NULL,
            image_enc TEXT NOT NULL,
            mime_type TEXT NOT NULL DEFAULT 'image/png',
            width INTEGER NOT NULL DEFAULT 0,
            height INTEGER NOT NULL DEFAULT 0,
            alt_text TEXT NOT NULL DEFAULT '',
            created_at REAL NOT NULL,
            is_deleted INTEGER NOT NULL DEFAULT 0,
            FOREIGN KEY (session_id) REFERENCES sessions(session_id) ON DELETE CASCADE,
            FOREIGN KEY (note_id) REFERENCES notes(note_id) ON DELETE CASCADE
        );

        CREATE INDEX IF NOT EXISTS idx_note_images_session_note_deleted
        ON note_images(session_id, note_id, is_deleted);

        CREATE TABLE IF NOT EXISTS note_versions (
            version_id TEXT PRIMARY KEY,
            session_id TEXT NOT NULL,
            note_id TEXT NOT NULL,
            content_enc TEXT NOT NULL,
            created_at REAL NOT NULL,
            FOREIGN KEY (session_id) REFERENCES sessions(session_id) ON DELETE CASCADE,
            FOREIGN KEY (note_id) REFERENCES notes(note_id) ON DELETE CASCADE
        );

        CREATE INDEX IF NOT EXISTS idx_note_versions_session_note_created
        ON note_versions(session_id, note_id, created_at DESC);
    """

    _REQUIRED_COLUMNS: dict[str, dict[str, str]] = {
        "sessions": {
            "session_id": "TEXT",
            "title": "TEXT NOT NULL DEFAULT ''",
            "memory_mode": "TEXT NOT NULL DEFAULT 'on'",
            "created_at": "REAL NOT NULL DEFAULT 0",
            "updated_at": "REAL NOT NULL DEFAULT 0",
            "last_activity": "REAL NOT NULL DEFAULT 0",
            "status": "TEXT NOT NULL DEFAULT 'active'",
            "wrapped_dek": "TEXT NOT NULL DEFAULT ''",
            "wrap_nonce": "TEXT NOT NULL DEFAULT ''",
            "row_hmac": "TEXT NOT NULL DEFAULT ''",
            "store_version": "INTEGER NOT NULL DEFAULT 0",
            # Session 4 Projects: the project a chat belongs to (NULL = a normal chat). Signed
            # with the row (the HMAC covers it when set), so a move can't be forged.
            "project_id": "TEXT",
        },
        "semantic_index": {
            "memory_id": "TEXT",
            "session_id": "TEXT NOT NULL DEFAULT ''",
            "kind": "TEXT NOT NULL DEFAULT 'profile_fact'",
            "fact_key": "TEXT NOT NULL DEFAULT ''",
            "vector_json": "TEXT NOT NULL DEFAULT '[]'",
            "embedding_model": "TEXT NOT NULL DEFAULT 'text-embedding-004'",
            "token_set_json": "TEXT NOT NULL DEFAULT '[]'",
            "confidence": "REAL NOT NULL DEFAULT 0",
            "updated_at": "REAL NOT NULL DEFAULT 0",
        },
        "messages": {
            "message_id": "TEXT",
            "session_id": "TEXT NOT NULL DEFAULT ''",
            "turn_index": "INTEGER NOT NULL DEFAULT 0",
            "role": "TEXT NOT NULL DEFAULT 'user'",
            "content_enc": "TEXT NOT NULL DEFAULT ''",
            "created_at": "REAL NOT NULL DEFAULT 0",
            "token_estimate": "INTEGER NOT NULL DEFAULT 0",
            "meta_json": "TEXT NOT NULL DEFAULT '{}'",
        },
        "summaries": {
            "summary_id": "TEXT",
            "session_id": "TEXT NOT NULL DEFAULT ''",
            "turn_start": "INTEGER NOT NULL DEFAULT 0",
            "turn_end": "INTEGER NOT NULL DEFAULT 0",
            "summary_enc": "TEXT NOT NULL DEFAULT ''",
            "created_at": "REAL NOT NULL DEFAULT 0",
        },
        "semantic_memories": {
            "memory_id": "TEXT",
            "session_id": "TEXT NOT NULL DEFAULT ''",
            "kind": "TEXT NOT NULL DEFAULT 'profile_fact'",
            "fact_key": "TEXT NOT NULL DEFAULT ''",
            "content_enc": "TEXT NOT NULL DEFAULT ''",
            "confidence": "REAL NOT NULL DEFAULT 0",
            "source_message_id": "TEXT NOT NULL DEFAULT ''",
            "trust_flags_json": "TEXT NOT NULL DEFAULT '[]'",
            "policy_flags_json": "TEXT NOT NULL DEFAULT '[]'",
            "created_at": "REAL NOT NULL DEFAULT 0",
            "updated_at": "REAL NOT NULL DEFAULT 0",
            "is_deleted": "INTEGER NOT NULL DEFAULT 0",
            "hmac": "TEXT NOT NULL DEFAULT ''",
        },
        "notes": {
            "note_id": "TEXT",
            "session_id": "TEXT NOT NULL DEFAULT ''",
            "content_enc": "TEXT NOT NULL DEFAULT ''",
            "title": "TEXT NOT NULL DEFAULT ''",
            "workspace_kind": "TEXT NOT NULL DEFAULT 'tab'",
            "is_default_tab": "INTEGER NOT NULL DEFAULT 0",
            "tab_order": "INTEGER NOT NULL DEFAULT 0",
            "is_pinned": "INTEGER NOT NULL DEFAULT 0",
            "created_at": "REAL NOT NULL DEFAULT 0",
            "updated_at": "REAL NOT NULL DEFAULT 0",
            "is_deleted": "INTEGER NOT NULL DEFAULT 0",
            "source": "TEXT NOT NULL DEFAULT 'user'",
        },
        "note_images": {
            "image_id": "TEXT",
            "session_id": "TEXT NOT NULL DEFAULT ''",
            "note_id": "TEXT NOT NULL DEFAULT ''",
            "image_enc": "TEXT NOT NULL DEFAULT ''",
            "mime_type": "TEXT NOT NULL DEFAULT 'image/png'",
            "width": "INTEGER NOT NULL DEFAULT 0",
            "height": "INTEGER NOT NULL DEFAULT 0",
            "alt_text": "TEXT NOT NULL DEFAULT ''",
            "created_at": "REAL NOT NULL DEFAULT 0",
            "is_deleted": "INTEGER NOT NULL DEFAULT 0",
        },
        "note_versions": {
            "version_id": "TEXT",
            "session_id": "TEXT NOT NULL DEFAULT ''",
            "note_id": "TEXT NOT NULL DEFAULT ''",
            "content_enc": "TEXT NOT NULL DEFAULT ''",
            "created_at": "REAL NOT NULL DEFAULT 0",
        },
    }
    _SEMANTIC_HMAC_VERSION = "v2"
    _SEMANTIC_HMAC_PREFIX = f"{_SEMANTIC_HMAC_VERSION}:"
    _NOTE_WORKSPACE_TAB = "tab"
    _NOTE_WORKSPACE_SESSION_PAD = "session_pad"
    _DEFAULT_SESSION_PAD_TITLE = "Session Notes"

    _SESSION_INFO_SELECT_COLUMNS = (
        "session_id, title, memory_mode, created_at, updated_at, "
        "last_activity, status, wrapped_dek, wrap_nonce"
    )

    # Well-known deterministic keys used by test fixtures (conftest.py).
    # These must NEVER encrypt production data — if the keychain module
    # is accidentally patched in a non-test process, sessions become
    # permanently undecryptable once the real key is restored.
    _TEST_KEYS: frozenset[bytes] = frozenset({b"k" * 32, b"m" * 32})

    def __init__(self, root_dir: Path, *, master_key: bytes):
        if master_key in self._TEST_KEYS and os.environ.get("AI_AGENT_ENV") != "test":
            raise MemoryStoreError(
                "Refusing to initialize MemoryStore with a well-known test key "
                "outside test environment (AI_AGENT_ENV != 'test'). "
                "This would encrypt production sessions with a deterministic key."
            )
        self.root_dir = root_dir
        self.db_path = root_dir / "memory.db"
        self._master_box = CryptoBox(master_key)
        self._master_key = master_key
        self._dek_cache: dict[str, bytes] = {}
        self._dek_cache_lock = threading.Lock()

        self._ensure_directories()
        self._init_db()
        self._validate_session_deks()

    def purpose_key(self, purpose: KeyPurpose) -> bytes:
        """Derive a purpose-bound key; never expose or substitute the master key."""
        return derive_purpose_key(self._master_key, purpose)

    def computer_checkpoint_cipher(self) -> CryptoBox:
        """Separate purpose key for owner-approved progress, never expose the master key."""
        return CryptoBox(self.purpose_key("computer-checkpoint"))

    def shell_allow_key(self) -> bytes:
        """Separate purpose key for the shell's exact-command allow list (S2/S4a)."""
        return self.purpose_key("shell-allow")

    # ------------------------------------------------------------------
    # setup
    # ------------------------------------------------------------------
    def _ensure_directories(self) -> None:
        self.root_dir.mkdir(parents=True, exist_ok=True)
        self._enforce_permissions(self.root_dir, is_dir=True)

    def _canonical_session_id(self, session_id: str) -> str:
        cleaned = re.sub(r"[^a-zA-Z0-9._-]+", "-", session_id.strip()).strip("-.")
        if not cleaned:
            raise MemoryStoreError("Session id cannot be empty")
        return cleaned[:96]

    def _enforce_permissions(self, path: Path, *, is_dir: bool) -> None:
        mode = 0o700 if is_dir else 0o600
        try:
            path.chmod(mode)
        except PermissionError as exc:
            raise MemoryStoreError(f"Unable to enforce permissions on {path}") from exc

        actual_mode = stat.S_IMODE(path.stat().st_mode)
        if actual_mode & 0o077:
            raise MemoryStoreError(f"Insecure permissions on {path}: {oct(actual_mode)}")

    @staticmethod
    def _is_recoverable_db_error(exc: BaseException) -> bool:
        if not isinstance(exc, sqlite3.DatabaseError):
            return False
        lower = str(exc).lower()
        return any(
            marker in lower
            for marker in (
                "no such table",
                "malformed",
                "not a database",
                "disk image is malformed",
                "database schema is malformed",
                "file is not a database",
                "integrity check failed",
                "no such column",
                "has no column named",
            )
        )

    def _quarantine_db_family(self, db_path: Path) -> None:
        stamp = int(time.time() * 1000)
        for suffix in ("", "-wal", "-shm"):
            path = db_path if suffix == "" else Path(f"{db_path}{suffix}")
            if not path.exists():
                continue
            target = path.with_name(f"{path.name}.corrupt-{stamp}")
            counter = 0
            while target.exists():
                counter += 1
                target = path.with_name(f"{path.name}.corrupt-{stamp}-{counter}")
            path.replace(target)

    def _table_columns(self, conn: sqlite3.Connection, table_name: str) -> set[str]:
        rows = conn.execute(f"PRAGMA table_info([{table_name}])").fetchall()
        return {str(row["name"] if isinstance(row, sqlite3.Row) else row[1]) for row in rows}

    def _ensure_required_columns(
        self,
        conn: sqlite3.Connection,
        required_by_table: dict[str, dict[str, str]],
    ) -> None:
        for table_name, required_columns in required_by_table.items():
            existing_columns = self._table_columns(conn, table_name)
            for column_name, column_sql in required_columns.items():
                if column_name in existing_columns:
                    continue
                conn.execute(f"ALTER TABLE [{table_name}] ADD COLUMN [{column_name}] {column_sql}")

    def _with_repair(
        self,
        *,
        operation: Callable[[], T],
        is_recoverable: Callable[[BaseException], bool],
        repair: Callable[[], None],
    ) -> T:
        try:
            return operation()
        except Exception as exc:
            if not is_recoverable(exc):
                raise
            repair()
            return operation()

    def _rebuild_db(self) -> None:
        self._quarantine_db_family(self.db_path)
        conn = _sqlite_connect(self.db_path)
        try:
            conn.row_factory = sqlite3.Row
            conn.execute("PRAGMA journal_mode=WAL;")
            conn.execute("PRAGMA foreign_keys=ON;")
            conn.execute("PRAGMA synchronous=NORMAL;")
            self._ensure_schema(conn)
        finally:
            conn.close()
        if self.db_path.exists():
            self._enforce_permissions(self.db_path, is_dir=False)

    def _connect_db(self, *, ensure_schema: bool = True) -> sqlite3.Connection:
        def _open() -> sqlite3.Connection:
            conn = _sqlite_connect(self.db_path)
            try:
                conn.row_factory = sqlite3.Row
                conn.execute("PRAGMA journal_mode=WAL;")
                conn.execute("PRAGMA foreign_keys=ON;")
                conn.execute("PRAGMA synchronous=NORMAL;")
                if ensure_schema:
                    self._ensure_schema(conn)
                    if self.db_path.exists():
                        self._enforce_permissions(self.db_path, is_dir=False)
                return conn
            except Exception:
                conn.close()
                raise

        if not ensure_schema:
            return _open()

        return self._with_repair(
            operation=_open,
            is_recoverable=self._is_recoverable_db_error,
            repair=self._rebuild_db,
        )

    @contextmanager
    def _db_connection(self, *, ensure_schema: bool = True):
        conn = self._connect_db(ensure_schema=ensure_schema)
        try:
            with conn:
                yield conn
        finally:
            conn.close()

    def _ensure_schema(self, conn: sqlite3.Connection) -> None:
        rows = conn.execute(
            "SELECT name FROM sqlite_master WHERE type='table'"
        ).fetchall()
        existing = {str(row["name"]) for row in rows}
        required = {"sessions", "semantic_index", "messages", "notes", "conversation_progress"}
        if not required.issubset(existing):
            conn.executescript(self._SCHEMA_SQL)

        # Add missing columns BEFORE creating indexes that depend on them.
        self._ensure_required_columns(conn, self._REQUIRED_COLUMNS)

        conn.executescript(
            """
            CREATE INDEX IF NOT EXISTS idx_sessions_last_activity ON sessions(last_activity DESC);
            CREATE INDEX IF NOT EXISTS idx_semantic_session_updated ON semantic_index(session_id, updated_at DESC);
            CREATE INDEX IF NOT EXISTS idx_semantic_fact_key ON semantic_index(fact_key);
            CREATE INDEX IF NOT EXISTS idx_messages_session_turn ON messages(session_id, turn_index);
            CREATE INDEX IF NOT EXISTS idx_summaries_session ON summaries(session_id, turn_end DESC, created_at DESC);
            CREATE INDEX IF NOT EXISTS idx_semantic_memories_session_fact_deleted ON semantic_memories(session_id, fact_key, is_deleted, updated_at DESC);
            CREATE INDEX IF NOT EXISTS idx_notes_session_deleted_updated ON notes(session_id, is_deleted, is_default_tab DESC, is_pinned DESC, tab_order ASC, updated_at DESC);
            CREATE INDEX IF NOT EXISTS idx_note_images_session_note_deleted ON note_images(session_id, note_id, is_deleted);
            CREATE INDEX IF NOT EXISTS idx_note_versions_session_note_created ON note_versions(session_id, note_id, created_at DESC);
            """
        )
        conn.commit()

        verify_rows = conn.execute(
            "SELECT name FROM sqlite_master WHERE type='table'"
        ).fetchall()
        verify_existing = {str(row["name"]) for row in verify_rows}
        has_required_tables = required.issubset(verify_existing)
        has_required_columns = all(
            set(columns.keys()).issubset(self._table_columns(conn, table_name))
            for table_name, columns in self._REQUIRED_COLUMNS.items()
        )
        if not has_required_tables or not has_required_columns:
            raise MemoryStoreError("Failed to initialize memory database schema")
        self._ensure_session_change_clock(conn, exists="session_change_clock" in verify_existing)

    def _ensure_session_change_clock(self, conn: sqlite3.Connection, *, exists: bool) -> None:
        """Migrate local counters once, without invalidating an existing client cursor."""
        try:
            if exists:
                self._read_session_revision(conn)
                return
            with conn:
                conn.execute("BEGIN IMMEDIATE")
                # Another store may have migrated while this connection waited.
                if conn.execute(
                    "SELECT 1 FROM sqlite_master WHERE type = 'table' "
                    "AND name = 'session_change_clock'"
                ).fetchone() is not None:
                    self._read_session_revision(conn)
                    return
                conn.execute(
                    "CREATE TABLE session_change_clock ("
                    "id INTEGER PRIMARY KEY CHECK (id = 1), "
                    "value INTEGER NOT NULL CHECK (typeof(value) = 'integer' AND value >= 0))"
                )
                prior = int(
                    conn.execute("SELECT COALESCE(MAX(store_version), 0) FROM sessions").fetchone()[0]
                )
                rows = conn.execute(
                    "SELECT session_id FROM sessions ORDER BY created_at, session_id"
                ).fetchall()
                # Every legacy row must be visible above every legacy cursor,
                # including tied counters split across a small page boundary.
                for offset, row in enumerate(rows, start=1):
                    conn.execute(
                        "UPDATE sessions SET store_version = ? WHERE session_id = ?",
                        (prior + offset, row["session_id"]),
                    )
                conn.execute(
                    "INSERT INTO session_change_clock (id, value) VALUES (1, ?)",
                    (prior + len(rows),),
                )
        except (sqlite3.DatabaseError, TypeError, ValueError, OverflowError) as exc:
            # Clock damage must never enter the generic database-rebuild path.
            raise MemoryStoreError("Cannot initialize session revision clock") from exc

    @staticmethod
    def _session_revision_value(row: sqlite3.Row | None) -> int:
        value = row["value"] if row is not None else None
        if not isinstance(value, int) or value < 0:
            raise MemoryStoreError("Invalid session revision clock")
        return value

    def _read_session_revision(self, conn: sqlite3.Connection) -> int:
        row = conn.execute("SELECT value FROM session_change_clock WHERE id = 1").fetchone()
        return self._session_revision_value(row)

    def _next_session_revision(self, conn: sqlite3.Connection) -> int:
        # This write takes the SQLite transaction lock before callers read the
        # session fields used to calculate its HMAC and update its metadata.
        row = conn.execute(
            "UPDATE session_change_clock SET value = value + 1 WHERE id = 1 RETURNING value"
        ).fetchone()
        return self._session_revision_value(row)

    def _init_db(self) -> None:
        self._with_repair(
            operation=lambda: self._connect_db(ensure_schema=True).close(),
            is_recoverable=self._is_recoverable_db_error,
            repair=self._rebuild_db,
        )

        if not self.db_path.exists():
            raise MemoryStoreError("Failed to initialize memory database")
        self._enforce_permissions(self.db_path, is_dir=False)

    def _validate_session_deks(self) -> None:
        """Verify all session DEKs can be unwrapped with the current master key."""
        with self._db_connection() as conn:
            rows = conn.execute(
                "SELECT session_id, wrapped_dek, wrap_nonce FROM sessions"
            ).fetchall()

        invalid_sessions: list[str] = []
        for row in rows:
            session_id = str(row["session_id"])
            try:
                self._master_box.unwrap_key(row["wrapped_dek"], row["wrap_nonce"])
            except (InvalidTag, Exception):
                invalid_sessions.append(session_id)

        if not invalid_sessions:
            return

        for session_id in invalid_sessions:
            message_count = 0
            try:
                with self._db_connection() as conn:
                    count_row = conn.execute(
                        "SELECT COUNT(*) FROM messages WHERE session_id = ?",
                        (session_id,)
                    ).fetchone()
                    message_count = int(count_row[0]) if count_row else 0
            except sqlite3.DatabaseError:
                message_count = 0

            if message_count == 0:
                logger.warning(
                    "Removing session %s: DEK cannot be unwrapped with current "
                    "master key and session has 0 messages",
                    session_id,
                )
                self.delete_session(session_id)
            else:
                logger.critical(
                    "Session %s has %d messages but its DEK cannot be unwrapped "
                    "with the current master key — session data is inaccessible.",
                    session_id,
                    message_count,
                )
                with self._db_connection() as conn:
                    conn.execute("DELETE FROM sessions WHERE session_id = ?", (session_id,))
                    conn.execute("DELETE FROM semantic_index WHERE session_id = ?", (session_id,))

    def _safe_memory_mode(self, raw_mode: object, *, session_id: str | None = None) -> MemoryMode:
        """Parse persisted memory mode and self-heal invalid values."""
        if isinstance(raw_mode, str):
            normalized = raw_mode.strip().lower()
            for mode in MemoryMode:
                if mode.value == normalized:
                    return mode

        fallback = MemoryMode.ON
        if session_id:
            try:
                with self._db_connection() as conn:
                    revision = self._next_session_revision(conn)
                    now = time.time()
                    title_row = conn.execute(
                        "SELECT title, project_id FROM sessions WHERE session_id = ?",
                        (session_id,),
                    ).fetchone()
                    title = title_row["title"] if title_row else ""
                    row_hmac = self._compute_session_hmac(
                        session_id=session_id,
                        title=title,
                        memory_mode=fallback.value,
                        updated_at=now,
                        project_id=title_row["project_id"] if title_row else None,
                    )
                    conn.execute(
                        """
                        UPDATE sessions
                        SET memory_mode = ?, updated_at = ?, last_activity = ?,
                            row_hmac = ?, store_version = ?
                        WHERE session_id = ?
                        """,
                        (fallback.value, now, now, row_hmac, revision, session_id),
                    )

            except sqlite3.Error as exc:
                raise MemoryStoreError(
                    f"Failed to repair invalid memory_mode for session {session_id}"
                ) from exc
        return fallback

    @staticmethod
    def _safe_json_object(payload: object, *, default: dict[str, Any] | None = None) -> dict[str, Any]:
        """Best-effort JSON object parse for stored metadata."""
        fallback = default or {}
        if not isinstance(payload, str):
            return fallback
        try:
            decoded = json.loads(payload)
        except Exception:
            return fallback
        return decoded if isinstance(decoded, dict) else fallback

    @staticmethod
    def _safe_json_array(payload: object) -> list[str]:
        """Best-effort JSON array parse for trust/policy flag fields."""
        if not isinstance(payload, str):
            return []
        try:
            decoded = json.loads(payload)
        except (json.JSONDecodeError, TypeError, ValueError) as exc:
            logger.warning("Malformed JSON array in store: %s", exc)
            return []
        if not isinstance(decoded, list):
            return []
        return [str(item) for item in decoded]

    def _compute_session_hmac(
        self,
        *,
        session_id: str,
        title: str,
        memory_mode: str,
        updated_at: float,
        project_id: str | None = None,
    ) -> str:
        """Compute HMAC-SHA256 over session identity fields (and its project, when it has one;
        rows without a project keep the original payload, so they verify unchanged)."""
        payload = f"{session_id}|{title}|{memory_mode}|{updated_at}"
        if project_id:
            payload += f"|project:{project_id}"
        return compute_hmac(self._master_key, payload)

    def _verify_session_hmac(self, row: sqlite3.Row) -> bool:
        """Verify HMAC on a session row.

        Returns True if valid or if the HMAC is empty (pre-migration row).
        """
        keys = row.keys()
        hmac_value = row["row_hmac"] if "row_hmac" in keys else ""
        if not hmac_value:
            return True
        expected_payload = (
            f"{row['session_id']}|{row['title']}|"
            f"{row['memory_mode']}|{row['updated_at']}"
        )
        project_id = row["project_id"] if "project_id" in keys else None
        if project_id:
            expected_payload += f"|project:{project_id}"
        return verify_hmac(self._master_key, expected_payload, hmac_value)

    def _row_to_session_record(self, row: sqlite3.Row) -> SessionRecord:
        if not self._verify_session_hmac(row):
            raise MemoryStoreError(
                f"Session HMAC verification failed for session_id={row['session_id']}"
            )
        # store_version may be absent in pre-migration rows.
        try:
            sv = int(row["store_version"])
        except (KeyError, IndexError, TypeError, ValueError):
            sv = 0
        return SessionRecord(
            session_id=row["session_id"],
            title=row["title"],
            memory_mode=self._safe_memory_mode(
                row["memory_mode"],
                session_id=row["session_id"],
            ),
            created_at=float(row["created_at"]),
            updated_at=float(row["updated_at"]),
            last_activity=float(row["last_activity"]),
            status=row["status"],
            store_version=sv,
            project_id=row["project_id"] if "project_id" in row.keys() else None,
        )

    def _fetch_session_row(self, session_id: str) -> sqlite3.Row | None:
        with self._db_connection() as conn:
            return conn.execute(
                """
                SELECT session_id, title, memory_mode, created_at, updated_at,
                       last_activity, status, row_hmac, store_version, project_id
                FROM sessions
                WHERE session_id = ?
                """,
                (session_id,),
            ).fetchone()

    def _upsert_session(
        self,
        *,
        session_id: str,
        title: str,
        memory_mode: str,
        created_at: float,
        updated_at: float,
        last_activity: float,
        status: str,
        wrapped_dek: str,
        wrap_nonce: str,
        row_hmac: str = "",
        project_id: str | None = None,
    ) -> int:
        session_id = self._canonical_session_id(session_id)
        with self._db_connection() as conn:
            revision = self._next_session_revision(conn)
            conn.execute(
                """
                INSERT INTO sessions (
                    session_id, title, memory_mode, created_at, updated_at, last_activity,
                    status, wrapped_dek, wrap_nonce, row_hmac, store_version, project_id
                ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                ON CONFLICT(session_id) DO UPDATE SET
                    title=excluded.title,
                    memory_mode=excluded.memory_mode,
                    created_at=excluded.created_at,
                    updated_at=excluded.updated_at,
                    last_activity=excluded.last_activity,
                    status=excluded.status,
                    wrapped_dek=excluded.wrapped_dek,
                    wrap_nonce=excluded.wrap_nonce,
                    row_hmac=excluded.row_hmac,
                    store_version=excluded.store_version,
                    project_id=excluded.project_id
                """,
                (
                    session_id,
                    title,
                    memory_mode,
                    created_at,
                    updated_at,
                    last_activity,
                    status,
                    wrapped_dek,
                    wrap_nonce,
                    row_hmac,
                    revision,
                    project_id,
                ),
            )
        return revision

    # ------------------------------------------------------------------
    # session lifecycle
    # ------------------------------------------------------------------
    def create_session(self, *, title: str, memory_mode: MemoryMode,
                       project_id: str | None = None) -> SessionRecord:
        if project_id is not None and not is_project_id(project_id):
            raise ValueError(f"not a project id: {project_id!r}")
        session_id = str(uuid.uuid4())
        now = time.time()
        data_key = os.urandom(32)
        wrapped_dek, wrap_nonce = self._master_box.wrap_key(data_key)
        row_hmac = self._compute_session_hmac(
            session_id=session_id,
            title=title,
            memory_mode=memory_mode.value,
            updated_at=now,
            project_id=project_id,
        )
        revision = self._upsert_session(
            session_id=session_id,
            title=title,
            memory_mode=memory_mode.value,
            created_at=now,
            updated_at=now,
            last_activity=now,
            status="active",
            wrapped_dek=wrapped_dek,
            wrap_nonce=wrap_nonce,
            row_hmac=row_hmac,
            project_id=project_id,
        )
        return SessionRecord(
            session_id=session_id,
            title=title,
            memory_mode=memory_mode,
            created_at=now,
            updated_at=now,
            last_activity=now,
            status="active",
            store_version=revision,
            project_id=project_id,
        )

    _RE_SESSION_SEQ = re.compile(r"^session_(\d+)_")

    def next_session_sequence(self) -> int:
        """Return the next monotonically-increasing session number.

        Scans existing session titles for the ``session_{N}_{date}`` pattern
        and returns ``max(N) + 1``.  This guarantees uniqueness even after
        deletions (unlike the previous ``COUNT(*)`` approach which could
        collide with surviving higher-numbered sessions).
        """
        with self._db_connection() as conn:
            rows = conn.execute(
                "SELECT title FROM sessions WHERE status != 'deleted'"
            ).fetchall()
        max_seq = 0
        for row in rows:
            m = self._RE_SESSION_SEQ.match(str(row["title"]))
            if m:
                max_seq = max(max_seq, int(m.group(1)))
        return max_seq + 1

    def ensure_session(self, session_id: str, *, memory_mode: MemoryMode) -> SessionRecord:
        session_id = self._canonical_session_id(session_id)
        existing = self.get_session(session_id)
        if existing:
            if existing.memory_mode != memory_mode:
                self.set_session_mode(session_id, memory_mode)
                refreshed = self.get_session(session_id)
                if refreshed:
                    return refreshed
            return existing
        raise MemoryStoreError(f"Unknown session: {session_id}")

    def get_session(self, session_id: str) -> SessionRecord | None:
        session_id = self._canonical_session_id(session_id)
        row = self._fetch_session_row(session_id)
        if row is None:
            return None
        return self._row_to_session_record(row)

    def list_sessions(self, *, limit: int | None = 50) -> list[SessionRecord]:
        query = """
            SELECT session_id, title, memory_mode, created_at, updated_at,
                   last_activity, status, row_hmac, store_version, project_id
            FROM sessions
            WHERE status != 'deleted'
            ORDER BY last_activity DESC
        """
        params: tuple[object, ...] = ()
        try:
            parsed_limit = int(limit) if limit is not None else 0
        except (TypeError, ValueError):
            parsed_limit = 50
        if parsed_limit > 0:
            query += "\nLIMIT ?"
            params = (min(parsed_limit, 5000),)
        with self._db_connection() as conn:
            rows = conn.execute(query, params).fetchall()

        records = [self._row_to_session_record(row) for row in rows]
        return records

    def list_sessions_since(
        self, since_version: int, *, limit: int = 200
    ) -> tuple[list[SessionRecord], int]:
        """Return sessions changed since *since_version*.

        Returns ``(records, max_version)`` where *max_version* is the
        highest ``store_version`` in the returned set (or *since_version*
        if nothing changed).
        """
        bounded_limit = max(1, min(int(limit), 5000))
        with self._db_connection() as conn:
            rows = conn.execute(
                """
                SELECT session_id, title, memory_mode, created_at, updated_at,
                       last_activity, status, row_hmac, store_version, project_id
                FROM sessions
                WHERE store_version > ? AND status != 'deleted'
                ORDER BY store_version ASC
                LIMIT ?
                """,
                (since_version, bounded_limit),
            ).fetchall()
        records = [self._row_to_session_record(row) for row in rows]
        max_ver = max((r.store_version for r in records), default=since_version)
        return records, max_ver

    def max_store_version(self) -> int:
        """Return the last allocated revision, including after sessions are deleted."""
        with self._db_connection() as conn:
            return self._read_session_revision(conn)

    def set_session_mode(self, session_id: str, mode: MemoryMode) -> None:
        session_id = self._canonical_session_id(session_id)
        with self._db_connection() as conn:
            revision = self._next_session_revision(conn)
            now = time.time()
            current = conn.execute(
                "SELECT title, project_id FROM sessions WHERE session_id = ?",
                (session_id,),
            ).fetchone()
            if current is None:
                raise MemoryStoreError(f"Unknown session: {session_id}")
            row_hmac = self._compute_session_hmac(
                session_id=session_id,
                title=current["title"],
                memory_mode=mode.value,
                updated_at=now,
                project_id=current["project_id"],
            )
            result = conn.execute(
                """
                UPDATE sessions
                SET memory_mode = ?, updated_at = ?, last_activity = ?, row_hmac = ?,
                    store_version = ?
                WHERE session_id = ?
                """,
                (mode.value, now, now, row_hmac, revision, session_id),
            )
            affected = result.rowcount
        if affected <= 0:
            raise MemoryStoreError(f"Unknown session: {session_id}")

    def set_session_project(self, session_id: str, project_id: str | None) -> SessionRecord:
        """Move a chat into a project (or out to the normal chats, None), re-signing its row."""
        if project_id is not None and not is_project_id(project_id):
            raise ValueError(f"not a project id: {project_id!r}")
        session_id = self._canonical_session_id(session_id)
        with self._db_connection() as conn:
            current = conn.execute(
                "SELECT title, memory_mode FROM sessions WHERE session_id = ?",
                (session_id,),
            ).fetchone()
            if current is None:
                raise MemoryStoreError(f"Unknown session: {session_id}")
            revision = self._next_session_revision(conn)
            now = time.time()
            row_hmac = self._compute_session_hmac(
                session_id=session_id, title=current["title"], memory_mode=current["memory_mode"],
                updated_at=now, project_id=project_id,
            )
            conn.execute(
                """
                UPDATE sessions
                SET project_id = ?, updated_at = ?, row_hmac = ?, store_version = ?
                WHERE session_id = ?
                """,
                (project_id, now, row_hmac, revision, session_id),
            )
        record = self.get_session(session_id)
        if record is None:
            raise MemoryStoreError(f"Unknown session: {session_id}")
        return record

    def rename_session(self, session_id: str, *, title: str) -> SessionRecord:
        session_id = self._canonical_session_id(session_id)
        normalized = title.strip()
        if not normalized:
            raise MemoryStoreError("Session title cannot be empty")

        with self._db_connection() as conn:
            revision = self._next_session_revision(conn)
            now = time.time()
            current = conn.execute(
                "SELECT memory_mode, project_id FROM sessions WHERE session_id = ?",
                (session_id,),
            ).fetchone()
            if current is None:
                raise MemoryStoreError(f"Unknown session: {session_id}")
            row_hmac = self._compute_session_hmac(
                session_id=session_id,
                title=normalized,
                project_id=current["project_id"],
                memory_mode=current["memory_mode"],
                updated_at=now,
            )
            result = conn.execute(
                """
                UPDATE sessions
                SET title = ?, updated_at = ?, last_activity = ?, row_hmac = ?,
                    store_version = ?
                WHERE session_id = ?
                """,
                (normalized, now, now, row_hmac, revision, session_id),
            )
            affected = result.rowcount
        if affected <= 0:
            raise MemoryStoreError(f"Unknown session: {session_id}")

        updated = self.get_session(session_id)
        if updated is None:
            raise MemoryStoreError(f"Unknown session: {session_id}")
        return updated

    def delete_session(self, session_id: str) -> None:
        session_id = self._canonical_session_id(session_id)
        with self._dek_cache_lock:
            self._dek_cache.pop(session_id, None)
        with self._db_connection() as conn:
            conn.execute("DELETE FROM sessions WHERE session_id = ?", (session_id,))

    def _get_session_dek(self, session_id: str) -> bytes:
        session_id = self._canonical_session_id(session_id)
        with self._dek_cache_lock:
            cached = self._dek_cache.get(session_id)
        if cached is not None:
            return cached

        with self._db_connection() as conn:
            row = conn.execute(
                "SELECT wrapped_dek, wrap_nonce FROM sessions WHERE session_id = ?",
                (session_id,),
            ).fetchone()
        if row is None:
            raise MemoryStoreError(f"Unknown session: {session_id}")

        try:
            dek = self._master_box.unwrap_key(row["wrapped_dek"], row["wrap_nonce"])
        except InvalidTag:
            raise MemoryStoreError(
                f"Cannot decrypt session key for {session_id} — master key may have changed"
            )
        with self._dek_cache_lock:
            self._dek_cache[session_id] = dek
        return dek

    def _session_row_exists(self, session_id: str) -> bool:
        with self._db_connection() as conn:
            return conn.execute("SELECT 1 FROM sessions WHERE session_id = ?",
                                (session_id,)).fetchone() is not None

    def _session_box(self, session_id: str) -> CryptoBox:
        return CryptoBox(self._get_session_dek(session_id))

    # ------------------------------------------------------------------
    # messages and summaries
    # ------------------------------------------------------------------
    @staticmethod
    def _progress_event_key(session_id: str, request_id: str, event_id: str) -> str:
        return str(uuid.uuid5(uuid.NAMESPACE_URL, json.dumps(
            [session_id, request_id, event_id], separators=(",", ":"),
        )))

    def _decode_progress(
        self, row: sqlite3.Row, *, session_id: str, box: CryptoBox,
    ) -> dict[str, str]:
        """Bind plaintext identity fields to the encrypted checkpoint's AAD."""
        expected_key = self._progress_event_key(session_id, row["request_id"], row["event_id"])
        if row["session_id"] != session_id or row["event_key"] != expected_key:
            raise MemoryStoreError("Conversation checkpoint identity authentication failed")
        try:
            content = box.decrypt_text(row["content_enc"], aad=expected_key.encode())
        except Exception as exc:
            raise MemoryStoreError("Conversation checkpoint authentication failed") from exc
        return {"request_id": row["request_id"], "event_id": row["event_id"], "content": content}

    def append_progress(
        self, session_id: str, *, request_id: str, event_id: str, content: str,
        touch_session: bool = True,
    ) -> None:
        """Idempotent encrypted checkpoint, independent of the final reply."""
        session_id = self._canonical_session_id(session_id)
        event_key = self._progress_event_key(session_id, request_id, event_id)
        box = self._session_box(session_id)
        with self._db_connection() as conn:
            conn.execute("BEGIN IMMEDIATE")
            existing = conn.execute(
                "SELECT * FROM conversation_progress WHERE event_key = ?", (event_key,),
            ).fetchone()
            if existing is not None:
                original = self._decode_progress(existing, session_id=session_id, box=box)
                if original["content"] != content:
                    raise MemoryStoreError("A conversation event ID was reused with different content")
                return
            encrypted = box.encrypt_text(content, aad=event_key.encode())
            conn.execute(
                "INSERT INTO conversation_progress "
                "(event_key, session_id, request_id, event_id, content_enc, created_at) "
                "VALUES (?, ?, ?, ?, ?, ?)",
                (event_key, session_id, request_id, event_id, encrypted, time.time()),
            )
        if touch_session:
            self._touch_session(session_id)

    def record_recovery_processed(self, session_id: str, user_message_id: str) -> None:
        """Advance recovery without making historical sessions look newly active."""
        self.append_progress(
            session_id, request_id=user_message_id, event_id="memory_recovery",
            content="Conversation pair processed for memory recovery.", touch_session=False,
        )

    def list_progress(self, session_id: str, *, limit: int = 80) -> list[dict[str, str]]:
        session_id = self._canonical_session_id(session_id)
        with self._db_connection() as conn:
            rows = conn.execute(
                "SELECT * FROM conversation_progress WHERE session_id = ? "
                "AND event_id != 'memory_recovery' "
                "ORDER BY created_at DESC, rowid DESC LIMIT ?", (session_id, min(500, max(1, limit))),
            ).fetchall()
        box = self._session_box(session_id)
        return [
            self._decode_progress(row, session_id=session_id, box=box)
            for row in reversed(rows)
        ]

    def list_progress_request_anchors(
        self, session_id: str, *, request_ids: list[str],
    ) -> list[dict[str, str]]:
        """Load up to four unfinished instructions independently of the action window.

        Primary-key lookup bounds the read even for large histories. Both request
        and completion identities/ciphertexts are authenticated before use.
        """
        session_id = self._canonical_session_id(session_id)
        bounded_ids = list(dict.fromkeys(request_ids))[:4]
        if not bounded_ids:
            return []
        keys = [self._progress_event_key(session_id, request_id, event_id)
                for request_id in bounded_ids for event_id in ("request", "complete")]
        placeholders = ",".join("?" for _ in keys)
        with self._db_connection() as conn:
            rows = conn.execute(
                f"SELECT * FROM conversation_progress WHERE event_key IN ({placeholders}) "
                "ORDER BY created_at, rowid", tuple(keys),
            ).fetchall()
        box = self._session_box(session_id)
        events = [self._decode_progress(row, session_id=session_id, box=box) for row in rows]
        completed = {row["request_id"] for row in events if row["event_id"] == "complete"}
        return [row for row in events
                if row["event_id"] == "request" and row["request_id"] not in completed]

    def has_completed_request(self, session_id: str, request_id: str) -> bool:
        session_id = self._canonical_session_id(session_id)
        with self._db_connection() as conn:
            row = conn.execute(
                "SELECT * FROM conversation_progress "
                "WHERE session_id = ? AND request_id = ? AND event_id = 'complete' LIMIT 1",
                (session_id, request_id),
            ).fetchone()
        if row is None:
            return False
        self._decode_progress(row, session_id=session_id, box=self._session_box(session_id))
        return True

    def append_message(
        self,
        session_id: str,
        *,
        role: str,
        content: str,
        meta: dict[str, Any] | None = None,
        message_key: str | None = None,
    ) -> SessionMessage:
        session_id = self._canonical_session_id(session_id)
        now = time.time()
        message_id = str(uuid.uuid5(uuid.NAMESPACE_URL, json.dumps(
            [session_id, role, message_key], separators=(",", ":"),
        ))) if message_key is not None else str(uuid.uuid4())
        metadata = meta or {}
        # Resolve the key before taking a write lock: a cache miss opens a second
        # connection for session-key/schema reads.
        box = self._session_box(session_id)

        with self._db_connection() as conn:
            conn.execute("BEGIN IMMEDIATE")
            existing = conn.execute(
                "SELECT * FROM messages WHERE message_id = ?", (message_id,),
            ).fetchone()
            if existing is not None:
                original = box.decrypt_text(
                    existing["content_enc"], aad=message_id.encode(),
                )
                if original != content:
                    raise MemoryStoreError("A conversation event ID was reused with different content")
                return SessionMessage(
                    message_id=message_id, role=role, content=original,
                    created_at=float(existing["created_at"]), turn_index=int(existing["turn_index"]),
                    meta=self._safe_json_object(existing["meta_json"]),
                )
            row = conn.execute(
                "SELECT COALESCE(MAX(turn_index), -1) AS max_turn FROM messages WHERE session_id = ?",
                (session_id,)
            ).fetchone()
            turn_index = int(row["max_turn"]) + 1

            encrypted = box.encrypt_text(content, aad=message_id.encode("utf-8"))
            conn.execute(
                """
                INSERT INTO messages (
                    message_id, session_id, turn_index, role, content_enc, created_at, token_estimate, meta_json
                ) VALUES (?, ?, ?, ?, ?, ?, ?, ?)
                """,
                (
                    message_id,
                    session_id,
                    turn_index,
                    role,
                    encrypted,
                    now,
                    max(1, len(content) // 4),
                    json.dumps(metadata, separators=(",", ":")),
                ),
            )

        self._touch_session(session_id)
        return SessionMessage(
            message_id=message_id,
            role=role,
            content=content,
            created_at=now,
            turn_index=turn_index,
            meta=metadata,
        )

    def list_recent_messages(self, session_id: str, *, limit: int = 10) -> list[SessionMessage]:
        session_id = self._canonical_session_id(session_id)
        try:
            bounded_limit = max(1, min(int(limit), 5000))
        except (TypeError, ValueError):
            bounded_limit = 10
        with self._db_connection() as conn:
            rows = conn.execute(
                """
                SELECT message_id, turn_index, role, content_enc, created_at, meta_json
                FROM messages
                WHERE session_id = ?
                ORDER BY turn_index DESC
                LIMIT ?
                """,
                (session_id, bounded_limit),
            ).fetchall()

        box = self._session_box(session_id)
        parsed: list[SessionMessage] = []
        for row in rows:
            try:
                message_id = row["message_id"]
                content = box.decrypt_text(row["content_enc"], aad=message_id.encode("utf-8"))
                parsed.append(
                    SessionMessage(
                        message_id=message_id,
                        role=row["role"],
                        content=content,
                        created_at=float(row["created_at"]),
                        turn_index=int(row["turn_index"]),
                        meta=self._safe_json_object(row["meta_json"]),
                    )
                )
            except Exception as exc:
                raise MemoryStoreError(
                    f"Failed to decode recent message {row['message_id']} for session {session_id}"
                ) from exc

        parsed.sort(key=lambda item: item.turn_index)
        return parsed

    def list_messages(self, session_id: str, *, limit: int = 500) -> list[SessionMessage]:
        session_id = self._canonical_session_id(session_id)
        try:
            bounded_limit = max(1, min(int(limit), 5000))
        except (TypeError, ValueError):
            bounded_limit = 500
        with self._db_connection() as conn:
            rows = conn.execute(
                """
                SELECT message_id, turn_index, role, content_enc, created_at, meta_json
                FROM messages
                WHERE session_id = ?
                ORDER BY turn_index DESC
                LIMIT ?
                """,
                (session_id, bounded_limit),
            ).fetchall()

        box = self._session_box(session_id)
        parsed: list[SessionMessage] = []
        for row in rows:
            try:
                message_id = row["message_id"]
                content = box.decrypt_text(row["content_enc"], aad=message_id.encode("utf-8"))
                parsed.append(
                    SessionMessage(
                        message_id=message_id,
                        role=row["role"],
                        content=content,
                        created_at=float(row["created_at"]),
                        turn_index=int(row["turn_index"]),
                        meta=self._safe_json_object(row["meta_json"]),
                    )
                )
            except Exception as exc:
                raise MemoryStoreError(
                    f"Failed to decode message {row['message_id']} for session {session_id}"
                ) from exc
        parsed.sort(key=lambda item: item.turn_index)
        return parsed

    def list_conversation_recovery_pairs(
        self, *, limit: int = 8,
    ) -> list[tuple[str, SessionMessage, SessionMessage]]:
        """Return a bounded oldest-first queue across all eligible conversations.

        Request identities pair modern concurrent turns. Legacy turns qualify
        only when adjacent and surrounded by unambiguous conversation boundaries.
        The query reads metadata globally, but decrypts only the bounded result.
        """
        bounded_limit = max(1, min(int(limit), 100))
        with self._db_connection() as conn:
            pairs = conn.execute(
                """
                WITH normalized AS (
                    SELECT m.*,
                           CASE WHEN json_valid(m.meta_json) THEN
                               CASE WHEN json_type(m.meta_json, '$.request_id') = 'text'
                                    THEN json_extract(m.meta_json, '$.request_id')
                                    ELSE '' END
                               ELSE '' END AS request_key
                    FROM messages m JOIN sessions s ON s.session_id = m.session_id
                    WHERE s.memory_mode = 'on' AND s.status != 'deleted'
                ), transcript AS (
                    SELECT *,
                           LAG(role) OVER conversation AS preceding_role,
                           LEAD(role) OVER conversation AS following_role,
                           LEAD(message_id) OVER conversation AS following_message_id,
                           COUNT(*) OVER (
                               PARTITION BY session_id, role, request_key
                           ) AS request_role_count
                    FROM normalized
                    WINDOW conversation AS (PARTITION BY session_id ORDER BY turn_index)
                )
                SELECT u.session_id, u.message_id AS user_id, a.message_id AS assistant_id
                FROM transcript u JOIN transcript a
                  ON a.session_id = u.session_id AND a.role = 'assistant'
                 AND a.turn_index > u.turn_index
                 AND (
                     (u.request_key != '' AND a.request_key = u.request_key
                      AND u.request_role_count = 1 AND a.request_role_count = 1)
                     OR
                     (u.request_key = '' AND a.request_key = ''
                      AND u.following_message_id = a.message_id
                      AND (u.preceding_role IS NULL OR u.preceding_role = 'assistant')
                      AND (a.following_role IS NULL OR a.following_role = 'user'))
                 )
                WHERE u.role = 'user'
                  AND NOT EXISTS (
                      SELECT 1 FROM semantic_memories memory
                      WHERE memory.session_id = u.session_id
                        AND memory.fact_key = 'conversation_' || u.message_id
                  )
                  AND NOT EXISTS (
                      SELECT 1 FROM conversation_progress progress
                      WHERE progress.session_id = u.session_id
                        AND progress.request_id = u.message_id
                        AND progress.event_id = 'memory_recovery'
                  )
                ORDER BY u.created_at, u.session_id, u.turn_index
                LIMIT ?
                """,
                (bounded_limit,),
            ).fetchall()
            message_ids = [row[key] for row in pairs for key in ("user_id", "assistant_id")]
            if not message_ids:
                return []
            placeholders = ",".join("?" for _ in message_ids)
            rows = conn.execute(
                f"SELECT * FROM messages WHERE message_id IN ({placeholders})", tuple(message_ids),
            ).fetchall()

        messages = {row["message_id"]: row for row in rows}
        result: list[tuple[str, SessionMessage, SessionMessage]] = []
        for pair in pairs:
            session_id = pair["session_id"]
            session = self.get_session(session_id)
            if session is None or session.memory_mode != MemoryMode.ON:
                continue
            box = self._session_box(session_id)
            decoded = []
            for key in ("user_id", "assistant_id"):
                row = messages[pair[key]]
                message_id = row["message_id"]
                try:
                    decoded.append(SessionMessage(
                        message_id=message_id, role=row["role"],
                        content=box.decrypt_text(row["content_enc"], aad=message_id.encode()),
                        created_at=float(row["created_at"]), turn_index=int(row["turn_index"]),
                        meta=self._safe_json_object(row["meta_json"]),
                    ))
                except Exception as exc:
                    raise MemoryStoreError("Cannot decode conversation recovery message") from exc
            result.append((session_id, decoded[0], decoded[1]))
        return result

    def list_messages_page(
        self,
        session_id: str,
        *,
        direction: str,
        limit: int = 120,
        anchor_turn_index: int | None = None,
    ) -> tuple[list[SessionMessage], bool]:
        session_id = self._canonical_session_id(session_id)
        try:
            bounded_limit = max(1, min(int(limit), 5000))
        except (TypeError, ValueError):
            bounded_limit = 120

        normalized_direction = str(direction).strip().lower()
        if normalized_direction not in {"latest", "older"}:
            raise ValueError(f"Unsupported history page direction: {direction}")

        if normalized_direction == "older" and anchor_turn_index is None:
            raise ValueError("anchor_turn_index is required for older history pages")

        params: tuple[Any, ...]
        query: str
        if normalized_direction == "latest":
            query = """
                SELECT message_id, turn_index, role, content_enc, created_at, meta_json
                FROM messages
                WHERE session_id = ?
                ORDER BY turn_index DESC
                LIMIT ?
            """
            params = (session_id, bounded_limit)
        else:
            assert anchor_turn_index is not None
            query = """
                SELECT message_id, turn_index, role, content_enc, created_at, meta_json
                FROM messages
                WHERE session_id = ? AND turn_index < ?
                ORDER BY turn_index DESC
                LIMIT ?
            """
            params = (session_id, int(anchor_turn_index), bounded_limit)

        with self._db_connection() as conn:
            rows = conn.execute(query, params).fetchall()

            if not rows:
                return ([], False)

            oldest_turn_index = int(rows[-1]["turn_index"])
            has_older_row = conn.execute(
                "SELECT 1 FROM messages WHERE session_id = ? AND turn_index < ? LIMIT 1",
                (session_id, oldest_turn_index,),
            ).fetchone()

        box = self._session_box(session_id)
        parsed: list[SessionMessage] = []
        for row in rows:
            try:
                message_id = row["message_id"]
                content = box.decrypt_text(row["content_enc"], aad=message_id.encode("utf-8"))
                parsed.append(
                    SessionMessage(
                        message_id=message_id,
                        role=row["role"],
                        content=content,
                        created_at=float(row["created_at"]),
                        turn_index=int(row["turn_index"]),
                        meta=self._safe_json_object(row["meta_json"]),
                    )
                )
            except Exception as exc:
                raise MemoryStoreError(
                    f"Failed to decode message {row['message_id']} for session {session_id}"
                ) from exc
        parsed.sort(key=lambda item: item.turn_index)
        return (parsed, has_older_row is not None)

    def upsert_summary(self, session_id: str, *, turn_start: int, turn_end: int, summary: str) -> None:
        session_id = self._canonical_session_id(session_id)
        now = time.time()
        summary_id = f"{session_id}-summary-{turn_end}"
        box = self._session_box(session_id)
        encrypted = box.encrypt_text(summary, aad=summary_id.encode("utf-8"))

        with self._db_connection() as conn:
            conn.execute(
                """
                INSERT INTO summaries (summary_id, session_id, turn_start, turn_end, summary_enc, created_at)
                VALUES (?, ?, ?, ?, ?, ?)
                ON CONFLICT(summary_id) DO UPDATE SET
                    turn_start=excluded.turn_start,
                    turn_end=excluded.turn_end,
                    summary_enc=excluded.summary_enc,
                    created_at=excluded.created_at
                """,
                (summary_id, session_id, turn_start, turn_end, encrypted, now),
            )

        self._touch_session(session_id)

    def latest_summary(self, session_id: str) -> str:
        session_id = self._canonical_session_id(session_id)
        with self._db_connection() as conn:
            row = conn.execute(
                """
                SELECT summary_id, summary_enc
                FROM summaries
                WHERE session_id = ?
                ORDER BY turn_end DESC, created_at DESC
                LIMIT 1
                """,
                (session_id,)
            ).fetchone()

        if row is None:
            return ""

        box = self._session_box(session_id)
        try:
            return box.decrypt_text(row["summary_enc"], aad=row["summary_id"].encode("utf-8"))
        except Exception as exc:
            raise MemoryStoreError(
                f"Failed to decrypt summary for session {session_id}"
            ) from exc

    def _semantic_hmac_payload(
        self,
        *,
        memory_id: str,
        kind: str,
        fact_key: str,
        content_enc: str,
        confidence: float,
        source_message_id: str,
        trust_flags_json: str,
        policy_flags_json: str,
        created_at: float,
        updated_at: float,
        is_deleted: int,
    ) -> str:
        payload = {
            "memory_id": str(memory_id),
            "kind": str(kind),
            "fact_key": str(fact_key),
            "content_enc": str(content_enc),
            "confidence": float(confidence),
            "source_message_id": str(source_message_id),
            "trust_flags_json": str(trust_flags_json),
            "policy_flags_json": str(policy_flags_json),
            "created_at": float(created_at),
            "updated_at": float(updated_at),
            "is_deleted": int(is_deleted),
        }
        return json.dumps(payload, sort_keys=True, separators=(",", ":"))

    def _semantic_hmac_v2(
        self,
        *,
        memory_id: str,
        kind: str,
        fact_key: str,
        content_enc: str,
        confidence: float,
        source_message_id: str,
        trust_flags_json: str,
        policy_flags_json: str,
        created_at: float,
        updated_at: float,
        is_deleted: int,
    ) -> str:
        payload = self._semantic_hmac_payload(
            memory_id=memory_id,
            kind=kind,
            fact_key=fact_key,
            content_enc=content_enc,
            confidence=confidence,
            source_message_id=source_message_id,
            trust_flags_json=trust_flags_json,
            policy_flags_json=policy_flags_json,
            created_at=created_at,
            updated_at=updated_at,
            is_deleted=is_deleted,
        )
        digest = compute_hmac(self._master_key, payload)
        return f"{self._SEMANTIC_HMAC_PREFIX}{digest}"

    def _verify_semantic_hmac_v2(
        self,
        *,
        memory_id: str,
        kind: str,
        fact_key: str,
        content_enc: str,
        confidence: float,
        source_message_id: str,
        trust_flags_json: str,
        policy_flags_json: str,
        created_at: float,
        updated_at: float,
        is_deleted: int,
        stored_hmac: str,
    ) -> bool:
        if not stored_hmac.startswith(self._SEMANTIC_HMAC_PREFIX):
            return False
        payload = self._semantic_hmac_payload(
            memory_id=memory_id,
            kind=kind,
            fact_key=fact_key,
            content_enc=content_enc,
            confidence=confidence,
            source_message_id=source_message_id,
            trust_flags_json=trust_flags_json,
            policy_flags_json=policy_flags_json,
            created_at=created_at,
            updated_at=updated_at,
            is_deleted=is_deleted,
        )
        return verify_hmac(
            self._master_key,
            payload,
            stored_hmac[len(self._SEMANTIC_HMAC_PREFIX):],
        )

    # ------------------------------------------------------------------
    # semantic memory
    # ------------------------------------------------------------------
    def _require_cross_session_indexing(
        self, conn: sqlite3.Connection, *, session_id: str, fact_key: str, kind: MemoryKind,
    ) -> None:
        """Recheck current owner intent without opening a nested connection."""
        session = conn.execute(
            "SELECT * FROM sessions WHERE session_id = ?", (session_id,),
        ).fetchone()
        if session is None:
            raise MemoryStoreError(f"Unknown session: {session_id}")
        if not self._verify_session_hmac(session):
            raise MemoryStoreError("Session authentication failed before automatic indexing")
        if session["memory_mode"] != MemoryMode.ON.value or session["status"] == "deleted":
            raise MemoryStoreError("Cross-conversation memory is no longer enabled")
        forgotten = conn.execute(
            "SELECT 1 FROM semantic_memories WHERE session_id = ? AND fact_key = ? "
            "AND kind = ? AND is_deleted = 1 LIMIT 1",
            (session_id, fact_key, kind.value),
        ).fetchone()
        if forgotten is not None:
            raise MemoryStoreError("Forgotten memory cannot be restored by automatic indexing")

    def upsert_semantic_memory(
        self,
        session_id: str,
        *,
        kind: MemoryKind,
        fact_key: str,
        content: str,
        confidence: float,
        source_message_id: str,
        trust_flags: tuple[str, ...],
        policy_flags: tuple[str, ...],
        embedding_service: object | None = None,
        require_cross_session_enabled: bool = False,
        commit_guard: Callable[[], AbstractContextManager[None]] | None = None,
    ) -> MemoryRecord:
        """Index content, entering an optional retention guard only for the final write."""
        session_id = self._canonical_session_id(session_id)
        now = time.time()
        box = self._session_box(session_id)

        with self._db_connection() as conn:
            existing = conn.execute(
                """
                SELECT memory_id, confidence, content_enc, created_at
                FROM semantic_memories
                WHERE session_id = ? AND fact_key = ? AND kind = ? AND is_deleted = 0
                ORDER BY updated_at DESC
                LIMIT 1
                """,
                (session_id, fact_key, kind.value),
            ).fetchone()

            if existing is not None:
                memory_id = existing["memory_id"]
                old_confidence = float(existing["confidence"])
                if confidence < old_confidence and abs(confidence - old_confidence) > 0.2:
                    confidence = old_confidence
                created_at = float(existing["created_at"])
            else:
                memory_id = str(uuid.uuid4())
                created_at = now

        encrypted = box.encrypt_text(content, aad=memory_id.encode("utf-8"))
        trust_flags_json = json.dumps(list(trust_flags), separators=(",", ":"))
        policy_flags_json = json.dumps(list(policy_flags), separators=(",", ":"))
        digest = self._semantic_hmac_v2(
            memory_id=memory_id,
            kind=kind.value,
            fact_key=fact_key,
            content_enc=encrypted,
            confidence=confidence,
            source_message_id=source_message_id,
            trust_flags_json=trust_flags_json,
            policy_flags_json=policy_flags_json,
            created_at=created_at,
            updated_at=now,
            is_deleted=0,
        )

        service = cast("EmbeddingService | None", embedding_service)
        if service is None:
            raise MemoryStoreError(
                "Embedding service is required for semantic memory indexing."
            )
        if require_cross_session_enabled:
            with self._db_connection() as conn:
                self._require_cross_session_indexing(
                    conn, session_id=session_id, fact_key=fact_key, kind=kind,
                )
        encoded = encode_text_semantic(content, service, task_type="RETRIEVAL_DOCUMENT")

        preserved_memory_id: str | None = None
        # Acquire retention authority after embedding, before the database lock,
        # and retain it until the connection commits. Never lock owner privacy
        # changes while an embedding service performs blocking/network work.
        with (
            commit_guard() if commit_guard is not None else nullcontext(),
            self._db_connection() as conn,
        ):
            conn.execute("BEGIN IMMEDIATE")
            if require_cross_session_enabled:
                self._require_cross_session_indexing(
                    conn, session_id=session_id, fact_key=fact_key, kind=kind,
                )
                # Two automatic writers may both finish embedding after observing
                # no fact. Resolve the logical identity again under the write lock.
                current = conn.execute(
                    "SELECT memory_id, source_message_id, confidence, created_at "
                    "FROM semantic_memories WHERE session_id = ? AND fact_key = ? "
                    "AND kind = ? AND is_deleted = 0 ORDER BY updated_at DESC LIMIT 1",
                    (session_id, fact_key, kind.value),
                ).fetchone()
                if current is not None:
                    if current["source_message_id"] == source_message_id:
                        # Never let delayed extraction overwrite an owner's edit
                        # to the fact originating from this same transcript turn.
                        preserved_memory_id = str(current["memory_id"])
                    else:
                        memory_id = str(current["memory_id"])
                        created_at = float(current["created_at"])
                        old_confidence = float(current["confidence"])
                        if confidence < old_confidence and old_confidence - confidence > 0.2:
                            confidence = old_confidence
                        encrypted = box.encrypt_text(content, aad=memory_id.encode("utf-8"))
                        digest = self._semantic_hmac_v2(
                            memory_id=memory_id, kind=kind.value, fact_key=fact_key,
                            content_enc=encrypted, confidence=confidence,
                            source_message_id=source_message_id, trust_flags_json=trust_flags_json,
                            policy_flags_json=policy_flags_json, created_at=created_at,
                            updated_at=now, is_deleted=0,
                        )
            if preserved_memory_id is None:
                conn.execute(
                    """
                    INSERT INTO semantic_memories (
                        memory_id, session_id, kind, fact_key, content_enc, confidence,
                        source_message_id, trust_flags_json, policy_flags_json,
                        created_at, updated_at, is_deleted, hmac
                    ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, 0, ?)
                    ON CONFLICT(memory_id) DO UPDATE SET
                        session_id=excluded.session_id,
                        kind=excluded.kind,
                        fact_key=excluded.fact_key,
                        content_enc=excluded.content_enc,
                        confidence=excluded.confidence,
                        source_message_id=excluded.source_message_id,
                        trust_flags_json=excluded.trust_flags_json,
                        policy_flags_json=excluded.policy_flags_json,
                        updated_at=excluded.updated_at,
                        hmac=excluded.hmac,
                        is_deleted=0
                    """,
                    (
                        memory_id,
                        session_id,
                        kind.value,
                        fact_key,
                        encrypted,
                        confidence,
                        source_message_id,
                        trust_flags_json,
                        policy_flags_json,
                        created_at,
                        now,
                        digest,
                    ),
                )

                conn.execute(
                    """
                    INSERT INTO semantic_index (
                        memory_id, session_id, kind, fact_key,
                        vector_json, token_set_json, confidence, updated_at, embedding_model
                    ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
                    ON CONFLICT(memory_id) DO UPDATE SET
                        session_id=excluded.session_id,
                        kind=excluded.kind,
                        fact_key=excluded.fact_key,
                        vector_json=excluded.vector_json,
                        embedding_model=excluded.embedding_model,
                        token_set_json=excluded.token_set_json,
                        confidence=excluded.confidence,
                        updated_at=excluded.updated_at
                    """,
                    (
                        memory_id,
                        session_id,
                        kind.value,
                        fact_key,
                        json.dumps(encoded.vector, separators=(",", ":")),
                        json.dumps(list(dict.fromkeys(encoded.tokens)), separators=(",", ":")),
                        confidence,
                        now,
                        str(getattr(embedding_service, "model_name", "custom")),
                    ),
                )

        if preserved_memory_id is not None:
            # Decrypt/authenticate only after releasing the write transaction.
            # Concurrent Forget may legitimately remove the winner before this read.
            preserved = self.load_records_by_ids([preserved_memory_id])
            if len(preserved) != 1:
                raise MemoryStoreError("Automatic memory changed before it could be returned")
            return preserved[0]

        self._touch_session(session_id)

        return MemoryRecord(
            memory_id=memory_id,
            session_id=session_id,
            kind=kind,
            fact_key=fact_key,
            content=content,
            confidence=confidence,
            source_message_id=source_message_id,
            trust_flags=trust_flags,
            policy_flags=policy_flags,
            created_at=created_at,
            updated_at=now,
        )

    def load_records_by_ids(self, memory_ids: list[str]) -> list[MemoryRecord]:
        if not memory_ids:
            return []

        grouped: dict[str, list[str]] = {}
        with self._db_connection() as conn:
            placeholders = ",".join("?" for _ in memory_ids)
            rows = conn.execute(
                f"SELECT memory_id, session_id FROM semantic_index WHERE memory_id IN ({placeholders})",
                tuple(memory_ids),
            ).fetchall()

        for row in rows:
            grouped.setdefault(row["session_id"], []).append(row["memory_id"])

        records: list[MemoryRecord] = []
        for session_id, ids in grouped.items():
            with self._db_connection() as conn:
                placeholders = ",".join("?" for _ in ids)
                rows = conn.execute(
                    f"""
                    SELECT memory_id, kind, fact_key, content_enc, confidence,
                           source_message_id, trust_flags_json, policy_flags_json,
                           created_at, updated_at, hmac
                    FROM semantic_memories
                    WHERE session_id = ? AND is_deleted = 0 AND memory_id IN ({placeholders})
                    """,
                    (session_id, *ids),
                ).fetchall()

            if not rows:
                continue
            try:
                box = self._session_box(session_id)
            except MemoryStoreError:
                # Deleted after its rows were read (a delete on another worker thread): its
                # records are gone. Any other key failure (a changed master key) still raises.
                if self._session_row_exists(session_id):
                    raise
                continue
            for row in rows:
                try:
                    memory_id = row["memory_id"]
                    encrypted = row["content_enc"]
                    if not self._verify_semantic_hmac_v2(
                        memory_id=memory_id,
                        kind=row["kind"],
                        fact_key=row["fact_key"],
                        content_enc=encrypted,
                        confidence=float(row["confidence"]),
                        source_message_id=row["source_message_id"],
                        trust_flags_json=row["trust_flags_json"],
                        policy_flags_json=row["policy_flags_json"],
                        created_at=float(row["created_at"]),
                        updated_at=float(row["updated_at"]),
                        is_deleted=0,
                        stored_hmac=str(row["hmac"]),
                    ):
                        raise MemoryStoreError(
                            f"HMAC verification failed for memory record {memory_id}"
                        )

                    content = box.decrypt_text(encrypted, aad=memory_id.encode("utf-8"))
                    records.append(
                        MemoryRecord(
                            memory_id=memory_id,
                            session_id=session_id,
                            kind=MemoryKind(row["kind"]),
                            fact_key=row["fact_key"],
                            content=content,
                            confidence=float(row["confidence"]),
                            source_message_id=row["source_message_id"],
                            trust_flags=tuple(self._safe_json_array(row["trust_flags_json"])),
                            policy_flags=tuple(self._safe_json_array(row["policy_flags_json"])),
                            created_at=float(row["created_at"]),
                            updated_at=float(row["updated_at"]),
                        )
                    )
                except Exception as exc:
                    raise MemoryStoreError(
                        f"Failed to load memory record {row['memory_id']} for session {session_id}"
                    ) from exc

        id_order = {memory_id: index for index, memory_id in enumerate(memory_ids)}
        records.sort(key=lambda item: id_order.get(item.memory_id, 10**9))
        return records

    def replace_semantic_vector(
        self, memory_id: str, *, vector: tuple[float, ...], model: str,
    ) -> None:
        """Refresh only the derived index; never resurrect a deleted memory."""
        with self._db_connection() as conn:
            conn.execute(
                "UPDATE semantic_index SET vector_json = ?, embedding_model = ? "
                "WHERE memory_id = ? AND EXISTS (SELECT 1 FROM semantic_memories "
                "WHERE semantic_memories.memory_id = semantic_index.memory_id AND is_deleted = 0)",
                (json.dumps(vector, separators=(",", ":")), model, memory_id),
            )

    def stale_semantic_ids(self, *, model: str, limit: int = 32) -> list[str]:
        """Session 7 (ADR-0006): live memories whose index row another embedding generation
        made, least recently refreshed first (the background pass re-embeds them)."""
        with self._db_connection() as conn:
            rows = conn.execute(
                "SELECT si.memory_id FROM semantic_index si JOIN semantic_memories sm "
                "ON sm.memory_id = si.memory_id WHERE si.embedding_model != ? "
                "AND sm.is_deleted = 0 ORDER BY si.updated_at, si.memory_id LIMIT ?",
                (model, max(1, min(int(limit), 500))),
            ).fetchall()
        return [str(row[0]) for row in rows]

    def has_semantic_fact(self, session_id: str, fact_key: str) -> bool:
        """Include tombstones so automatic backfill cannot undo Forget."""
        with self._db_connection() as conn:
            return conn.execute(
                "SELECT 1 FROM semantic_memories WHERE session_id = ? AND fact_key = ? LIMIT 1",
                (self._canonical_session_id(session_id), fact_key),
            ).fetchone() is not None

    def semantic_index_candidates(
        self, *, limit: int = 500, query_tokens: tuple[str, ...] = (),
        scope: MemoryScope | None = None,
    ) -> list[dict[str, Any]]:
        # Keep decryption/model context bounded while allowing an old exact topic
        # to compete with recent records across the complete derived index.
        tokens = tuple(dict.fromkeys(query_tokens))[:32]
        order = "si.updated_at DESC"
        params: tuple[Any, ...] = (limit,)
        if tokens:
            marks = ",".join("?" for _ in tokens)
            order = ("(SELECT COUNT(DISTINCT value) FROM json_each(si.token_set_json) "
                     f"WHERE value IN ({marks})) DESC, si.updated_at DESC")
            params = (*tokens, limit)
        # Projects (Session 4): candidates are filtered by scope BEFORE ranking. A project reads
        # its own sessions plus the owner's general preferences / profile facts; general reads
        # general only. The manager re-checks each against its signed session row.
        where_scope = ""
        scope_params: tuple[Any, ...] = ()
        if scope is not None and scope.project_id is not None:
            where_scope = ("AND (s.project_id = ? OR (s.project_id IS NULL "
                           "AND si.kind IN ('preference', 'profile_fact'))) ")
            scope_params = (scope.project_id,)
        elif scope is not None:
            where_scope = "AND s.project_id IS NULL "
        if tokens:
            params = (*scope_params, *tokens, limit)
        else:
            params = (*scope_params, limit)
        with self._db_connection() as conn:
            rows = conn.execute(
                "SELECT si.memory_id, si.session_id, si.kind, si.fact_key, si.vector_json, "
                "si.token_set_json, si.confidence, si.embedding_model FROM semantic_index si "
                "JOIN sessions s ON s.session_id = si.session_id "
                "WHERE s.memory_mode = 'on' AND s.status != 'deleted' "
                f"{where_scope}ORDER BY {order} LIMIT ?", params,
            ).fetchall()
        return [dict(row) for row in rows]

    def list_session_memories(self, session_id: str, *, limit: int = 200) -> list[MemoryRecord]:
        session_id = self._canonical_session_id(session_id)
        with self._db_connection() as conn:
            rows = conn.execute(
                """
                SELECT memory_id, kind, fact_key, content_enc, confidence,
                       source_message_id, trust_flags_json, policy_flags_json,
                       created_at, updated_at, hmac
                FROM semantic_memories
                WHERE session_id = ? AND is_deleted = 0
                ORDER BY updated_at DESC
                LIMIT ?
                """,
                (session_id, limit),
            ).fetchall()

        box = self._session_box(session_id)
        records: list[MemoryRecord] = []
        for row in rows:
            try:
                memory_id = row["memory_id"]
                encrypted = row["content_enc"]
                if not self._verify_semantic_hmac_v2(
                    memory_id=memory_id,
                    kind=row["kind"],
                    fact_key=row["fact_key"],
                    content_enc=encrypted,
                    confidence=float(row["confidence"]),
                    source_message_id=row["source_message_id"],
                    trust_flags_json=row["trust_flags_json"],
                    policy_flags_json=row["policy_flags_json"],
                    created_at=float(row["created_at"]),
                    updated_at=float(row["updated_at"]),
                    is_deleted=0,
                    stored_hmac=str(row["hmac"]),
                ):
                    raise MemoryStoreError(
                        f"HMAC verification failed for memory record {memory_id}"
                    )
                content = box.decrypt_text(encrypted, aad=memory_id.encode("utf-8"))
                records.append(
                    MemoryRecord(
                        memory_id=memory_id,
                        session_id=session_id,
                        kind=MemoryKind(row["kind"]),
                        fact_key=row["fact_key"],
                        content=content,
                        confidence=float(row["confidence"]),
                        source_message_id=row["source_message_id"],
                        trust_flags=tuple(self._safe_json_array(row["trust_flags_json"])),
                        policy_flags=tuple(self._safe_json_array(row["policy_flags_json"])),
                        created_at=float(row["created_at"]),
                        updated_at=float(row["updated_at"]),
                    )
                )
            except MemoryStoreError:
                raise
            except Exception as exc:
                raise MemoryStoreError(
                    f"Failed to decode memory record {row['memory_id']} for session {session_id}"
                ) from exc
        return records

    def delete_memory(self, session_id: str, memory_id: str) -> bool:
        session_id = self._canonical_session_id(session_id)
        with self._db_connection() as conn:
            result = conn.execute(
                """
                UPDATE semantic_memories
                SET is_deleted = 1, updated_at = ?
                WHERE session_id = ? AND memory_id = ?
                """,
                (time.time(), session_id, memory_id),
            )
            changed = result.rowcount > 0
            if changed:
                conn.execute(
                    "DELETE FROM semantic_index WHERE memory_id = ?",
                    (memory_id,)
                )

        self._touch_session(session_id)
        return changed

    def _touch_session(self, session_id: str) -> None:
        session_id = self._canonical_session_id(session_id)
        with self._db_connection() as conn:
            self._touch_session_in_transaction(conn, session_id)

    def _touch_session_in_transaction(self, conn: sqlite3.Connection, session_id: str) -> None:
        revision = self._next_session_revision(conn)
        now = time.time()
        current = conn.execute(
            "SELECT title, memory_mode, project_id FROM sessions WHERE session_id = ?",
            (session_id,),
        ).fetchone()
        if current is None:
            raise MemoryStoreError(f"Unknown session: {session_id}")
        row_hmac = self._compute_session_hmac(
            session_id=session_id,
            title=current["title"],
            memory_mode=current["memory_mode"],
            updated_at=now,
            project_id=current["project_id"],
        )
        result = conn.execute(
            """
            UPDATE sessions
            SET updated_at = ?, last_activity = ?, row_hmac = ?,
                store_version = ?
            WHERE session_id = ?
            """,
            (now, now, row_hmac, revision, session_id),
        )
        if result.rowcount <= 0:
            raise MemoryStoreError(f"Unknown session: {session_id}")

    # ------------------------------------------------------------------
    # notes CRUD
    # ------------------------------------------------------------------

    def _normalize_note_workspace_kind(self, workspace_kind: str | None) -> str:
        normalized = str(workspace_kind or self._NOTE_WORKSPACE_TAB).strip().lower()
        if normalized == self._NOTE_WORKSPACE_SESSION_PAD:
            return self._NOTE_WORKSPACE_SESSION_PAD
        return self._NOTE_WORKSPACE_TAB

    def _normalize_note_title(self, title: str | None, *, workspace_kind: str) -> str:
        normalized = str(title or "").strip()
        if normalized:
            return normalized[:200]
        if workspace_kind == self._NOTE_WORKSPACE_SESSION_PAD:
            return self._DEFAULT_SESSION_PAD_TITLE
        return ""

    def _resolve_note_id_alias(self, session_id: str, note_id: str) -> str:
        normalized = str(note_id or "").strip()
        if normalized.lower() in {"session_pad", "default", "default_tab"}:
            return str(self.get_or_create_session_pad(session_id)["note_id"])
        return normalized

    def _next_note_tab_order(self, session_id: str, conn: sqlite3.Connection) -> int:
        row = conn.execute(
            "SELECT COALESCE(MAX(tab_order), -1) AS max_tab_order FROM notes WHERE session_id = ? AND is_deleted = 0",
            (session_id,)
        ).fetchone()
        return max(1, int(row["max_tab_order"]) + 1)

    def _derive_note_title(self, content: str, *, workspace_kind: str, fallback: str) -> str:
        if workspace_kind == self._NOTE_WORKSPACE_SESSION_PAD:
            return self._DEFAULT_SESSION_PAD_TITLE

        for raw_line in content.replace("\r\n", "\n").split("\n"):
            line = raw_line.strip()
            if not line:
                continue
            if line.startswith("<!--") and line.endswith("-->"):
                continue
            if line.startswith("### "):
                return line[4:204].strip() or fallback
            if line.startswith("## "):
                return line[3:203].strip() or fallback
            if line.startswith("# "):
                return line[2:202].strip() or fallback
            if line.startswith("**") and line.endswith("**") and len(line) > 4:
                return line[2:-2][:200].strip() or fallback
            return line[:200]
        return fallback

    def _note_dict_from_row(self, session_id: str, row: sqlite3.Row) -> dict[str, object] | None:
        note_id = str(row["note_id"])
        box = self._session_box(session_id)
        try:
            content = box.decrypt_text(row["content_enc"], aad=note_id.encode("utf-8"))
        except Exception:
            logger.warning("Failed to decrypt note %s in session %s", note_id, session_id)
            return None

        workspace_kind = self._normalize_note_workspace_kind(row["workspace_kind"])
        stored_title = str(row["title"] or "").strip()
        return {
            "note_id": note_id,
            "title": stored_title or self._derive_note_title(
                content,
                workspace_kind=workspace_kind,
                fallback="Untitled Tab",
            ),
            "content": content,
            "workspace_kind": workspace_kind,
            "is_default_tab": bool(row["is_default_tab"]),
            "tab_order": int(row["tab_order"]),
            "is_pinned": bool(row["is_pinned"]),
            "created_at": float(row["created_at"]),
            "updated_at": float(row["updated_at"]),
            "source": row["source"],
        }

    def get_or_create_session_pad(self, session_id: str) -> dict[str, object]:
        session_id = self._canonical_session_id(session_id)
        with self._db_connection() as conn:
            row = conn.execute(
                """
                SELECT note_id, content_enc, title, workspace_kind, is_default_tab, tab_order,
                       is_pinned, created_at, updated_at, source
                FROM notes
                WHERE session_id = ? AND is_deleted = 0 AND is_default_tab = 1
                ORDER BY updated_at DESC
                LIMIT 1
                """,
                (session_id,)
            ).fetchone()
            if row is not None:
                note = self._note_dict_from_row(session_id, row)
                if note is not None:
                    return note

            now = time.time()
            note_id = str(uuid.uuid4())
            encrypted = self._session_box(session_id).encrypt_text("", aad=note_id.encode("utf-8"))
            conn.execute(
                """
                INSERT INTO notes (
                    note_id, session_id, content_enc, title, workspace_kind, is_default_tab, tab_order,
                    is_pinned, created_at, updated_at, is_deleted, source
                )
                VALUES (?, ?, ?, ?, ?, 1, 0, 0, ?, ?, 0, ?)
                """,
                (
                    note_id,
                    session_id,
                    encrypted,
                    self._DEFAULT_SESSION_PAD_TITLE,
                    self._NOTE_WORKSPACE_SESSION_PAD,
                    now,
                    now,
                    "user",
                ),
            )
            created_row = conn.execute(
                """
                SELECT note_id, content_enc, title, workspace_kind, is_default_tab, tab_order,
                       is_pinned, created_at, updated_at, source
                FROM notes
                WHERE note_id = ?
                """,
                (note_id,),
            ).fetchone()

        self._touch_session(session_id)
        if created_row is None:
            raise MemoryStoreError("Failed to create session pad")
        note = self._note_dict_from_row(session_id, created_row)
        if note is None:
            raise MemoryStoreError("Failed to read session pad after creation")
        return note

    def create_note(
        self,
        session_id: str,
        *,
        content: str,
        source: str = "user",
        title: str | None = None,
        workspace_kind: str | None = None,
        is_default_tab: bool = False,
        tab_order: int | None = None,
    ) -> dict[str, object]:
        """Create a new note in a session. Returns the note dict."""
        session_id = self._canonical_session_id(session_id)
        now = time.time()
        note_id = str(uuid.uuid4())
        box = self._session_box(session_id)
        normalized_workspace_kind = self._normalize_note_workspace_kind(workspace_kind)
        if normalized_workspace_kind == self._NOTE_WORKSPACE_SESSION_PAD:
            is_default_tab = True
        if is_default_tab:
            normalized_workspace_kind = self._NOTE_WORKSPACE_SESSION_PAD
        normalized_title = self._normalize_note_title(
            title,
            workspace_kind=normalized_workspace_kind,
        )
        encrypted = box.encrypt_text(content, aad=note_id.encode("utf-8"))

        with self._db_connection() as conn:
            resolved_tab_order = 0 if is_default_tab else (
                max(1, int(tab_order)) if tab_order is not None else self._next_note_tab_order(session_id, conn)
            )
            conn.execute(
                """
                INSERT INTO notes (
                    note_id, session_id, content_enc, title, workspace_kind, is_default_tab, tab_order,
                    is_pinned, created_at, updated_at, is_deleted, source
                )
                VALUES (?, ?, ?, ?, ?, ?, ?, 0, ?, ?, 0, ?)
                """,
                (
                    note_id,
                    session_id,
                    encrypted,
                    normalized_title,
                    normalized_workspace_kind,
                    int(is_default_tab),
                    resolved_tab_order,
                    now,
                    now,
                    source,
                ),
            )
        self._touch_session(session_id)
        return {
            "note_id": note_id,
            "title": normalized_title or self._derive_note_title(
                content,
                workspace_kind=normalized_workspace_kind,
                fallback="Untitled Tab",
            ),
            "content": content,
            "workspace_kind": normalized_workspace_kind,
            "is_default_tab": bool(is_default_tab),
            "tab_order": resolved_tab_order,
            "is_pinned": False,
            "created_at": now,
            "updated_at": now,
            "source": source,
        }

    def list_notes(self, session_id: str, *, limit: int = 200) -> list[dict[str, object]]:
        """List non-deleted notes for a session, session pad first."""
        session_id = self._canonical_session_id(session_id)
        try:
            bounded_limit = max(1, min(int(limit), 1000))
        except (TypeError, ValueError):
            bounded_limit = 200

        self.get_or_create_session_pad(session_id)
        with self._db_connection() as conn:
            rows = conn.execute(
                """
                SELECT note_id, content_enc, title, workspace_kind, is_default_tab, tab_order,
                       is_pinned, created_at, updated_at, source
                FROM notes
                WHERE session_id = ? AND is_deleted = 0
                ORDER BY is_default_tab DESC, is_pinned DESC, tab_order ASC, updated_at DESC
                LIMIT ?
                """,
                (session_id, bounded_limit),
            ).fetchall()

        notes: list[dict[str, object]] = []
        for row in rows:
            note = self._note_dict_from_row(session_id, row)
            if note is not None:
                notes.append(note)
        return notes

    def reorder_notes(self, session_id: str, note_ids: list[str]) -> bool:
        """Move listed tabs to the front of their priority group, atomically.

        The session pad stays first, then pinned tabs, then ordinary tabs.
        Unlisted tabs keep their relative order; content/history are untouched.
        """
        session_id = self._canonical_session_id(session_id)
        if not note_ids or len(set(note_ids)) != len(note_ids):
            return False
        with self._db_connection() as conn:
            # Resolve targets and write their order under the same writer lock.
            conn.execute("BEGIN IMMEDIATE")
            rows = conn.execute(
                """
                SELECT note_id, is_default_tab, is_pinned, tab_order
                FROM notes WHERE session_id = ? AND is_deleted = 0
                ORDER BY is_default_tab DESC, is_pinned DESC, tab_order ASC, updated_at DESC
                """,
                (session_id,),
            ).fetchall()
            by_id = {row["note_id"]: row for row in rows}
            if any(note_id not in by_id for note_id in note_ids):
                return False

            def priority(row: sqlite3.Row) -> int:
                return 0 if row["is_default_tab"] else (1 if row["is_pinned"] else 2)

            requested = [by_id[note_id] for note_id in note_ids]
            priorities = [priority(row) for row in requested]
            if priorities != sorted(priorities):
                return False
            selected = set(note_ids)
            remaining = [row for row in rows if row["note_id"] not in selected]
            ordered = sorted([*requested, *remaining], key=priority)
            changed = False
            next_tab_order = 1
            for row in ordered:
                tab_order = 0 if row["is_default_tab"] else next_tab_order
                if not row["is_default_tab"]:
                    next_tab_order += 1
                if row["tab_order"] == tab_order:
                    continue
                conn.execute(
                    "UPDATE notes SET tab_order = ? WHERE session_id = ? AND note_id = ?",
                    (tab_order, session_id, row["note_id"]),
                )
                changed = True
            if changed:
                self._touch_session_in_transaction(conn, session_id)
        return True

    def get_note(self, session_id: str, note_id: str) -> dict[str, object] | None:
        """Get a single note by ID. Returns None if not found or deleted."""
        session_id = self._canonical_session_id(session_id)
        normalized_note_id = self._resolve_note_id_alias(session_id, note_id)
        with self._db_connection() as conn:
            row = conn.execute(
                "SELECT note_id, content_enc, title, workspace_kind, is_default_tab, tab_order, "
                "is_pinned, created_at, updated_at, source "
                "FROM notes WHERE session_id = ? AND note_id = ? AND is_deleted = 0",
                (session_id, normalized_note_id),
            ).fetchone()
        return None if row is None else self._note_dict_from_row(session_id, row)

    def update_note(
        self,
        session_id: str,
        note_id: str,
        *,
        content: str | None = None,
        is_pinned: bool | None = None,
        title: str | None = None,
        touch_timestamp: float | None = None,
    ) -> dict[str, object] | None:
        """Update a note's content and/or pinned state. Returns updated note or None."""
        return self._edit_note(
            session_id, note_id, content=content, is_pinned=is_pinned,
            title=title, touch_timestamp=touch_timestamp,
        )

    def append_note(
        self, session_id: str, note_id: str, *, content: str,
    ) -> dict[str, object] | None:
        """Append Markdown atomically, preserving the encrypted predecessor version."""
        return self._edit_note(session_id, note_id, append_content=content)

    def _edit_note(
        self,
        session_id: str,
        note_id: str,
        *,
        content: str | None = None,
        append_content: str | None = None,
        is_pinned: bool | None = None,
        title: str | None = None,
        touch_timestamp: float | None = None,
    ) -> dict[str, object] | None:
        session_id = self._canonical_session_id(session_id)
        normalized_note_id = self._resolve_note_id_alias(session_id, note_id)
        box = self._session_box(session_id)

        with self._db_connection() as conn:
            # The read and version snapshot must describe the state this write
            # replaces, including when another store instance is editing it.
            conn.execute("BEGIN IMMEDIATE")
            now = touch_timestamp if touch_timestamp is not None else time.time()
            existing = conn.execute(
                "SELECT note_id, content_enc, title, workspace_kind, is_default_tab, tab_order, "
                "is_pinned, created_at, source "
                "FROM notes WHERE session_id = ? AND note_id = ? AND is_deleted = 0",
                (session_id, normalized_note_id),
            ).fetchone()
            if existing is None:
                return None

            new_content_enc = existing["content_enc"]
            final_title = str(existing["title"] or "").strip()
            workspace_kind = self._normalize_note_workspace_kind(existing["workspace_kind"])
            try:
                final_content = box.decrypt_text(
                    existing["content_enc"], aad=normalized_note_id.encode("utf-8")
                )
            except Exception:
                logger.warning(
                    "Failed to decrypt note %s in session %s during update",
                    normalized_note_id,
                    session_id,
                )
                if content is None:
                    # Can't read existing content AND caller didn't provide new content.
                    return None
                # Caller provided new content — we can proceed despite decrypt failure.
                final_content = ""
            if append_content is not None:
                content = "\n\n---\n\n".join(
                    part for part in (final_content.strip(), append_content.strip()) if part
                )
            if content is not None:
                # Snapshot old content as a version before overwriting
                version_id = str(uuid.uuid4())
                conn.execute(
                    "INSERT INTO note_versions (version_id, note_id, session_id, content_enc, created_at) "
                    "VALUES (?, ?, ?, ?, ?)",
                    (version_id, normalized_note_id, session_id, existing["content_enc"], now),
                )
                final_content = content
                new_content_enc = box.encrypt_text(content, aad=normalized_note_id.encode("utf-8"))

            if title is not None:
                final_title = self._normalize_note_title(title, workspace_kind=workspace_kind)

            final_pinned = bool(existing["is_pinned"])
            if is_pinned is not None:
                final_pinned = is_pinned

            conn.execute(
                """
                UPDATE notes SET content_enc = ?, title = ?, is_pinned = ?, updated_at = ?
                WHERE session_id = ? AND note_id = ? AND is_deleted = 0
                """,
                (new_content_enc, final_title, int(final_pinned), now, session_id, normalized_note_id),
            )

        self._touch_session(session_id)
        return {
            "note_id": normalized_note_id,
            "title": final_title or self._derive_note_title(
                final_content,
                workspace_kind=workspace_kind,
                fallback="Untitled Tab",
            ),
            "content": final_content,
            "workspace_kind": workspace_kind,
            "is_default_tab": bool(existing["is_default_tab"]),
            "tab_order": int(existing["tab_order"]),
            "is_pinned": final_pinned,
            "created_at": float(existing["created_at"]),
            "updated_at": now,
            "source": existing["source"],
        }

    def delete_note(self, session_id: str, note_id: str) -> bool:
        """Soft-delete a note. Returns True if the note existed and was deleted."""
        session_id = self._canonical_session_id(session_id)
        now = time.time()
        normalized_note_id = self._resolve_note_id_alias(session_id, note_id)
        with self._db_connection() as conn:
            existing = conn.execute(
                "SELECT is_default_tab FROM notes WHERE session_id = ? AND note_id = ? AND is_deleted = 0",
                (session_id, normalized_note_id),
            ).fetchone()
            if existing is not None and bool(existing["is_default_tab"]):
                raise MemoryStoreError("Cannot delete the session pad")
            result = conn.execute(
                "UPDATE notes SET is_deleted = 1, updated_at = ? "
                "WHERE session_id = ? AND note_id = ? AND is_deleted = 0",
                (now, session_id, normalized_note_id),
            )
            changed = result.rowcount > 0
            if changed:
                conn.execute(
                    "UPDATE note_images SET is_deleted = 1 "
                    "WHERE session_id = ? AND note_id = ? AND is_deleted = 0",
                    (session_id, normalized_note_id),
                )
        if changed:
            self._touch_session(session_id)
        return changed

    # ------------------------------------------------------------------
    # Note Images
    # ------------------------------------------------------------------

    def create_note_image(
        self,
        session_id: str,
        note_id: str,
        *,
        image_bytes: bytes,
        mime_type: str = "image/png",
        width: int = 0,
        height: int = 0,
        alt_text: str = "",
    ) -> dict[str, object]:
        """Store an encrypted image associated with a note. Returns metadata dict."""
        session_id = self._canonical_session_id(session_id)
        now = time.time()
        image_id = str(uuid.uuid4())
        normalized_note_id = self._resolve_note_id_alias(session_id, note_id)
        box = self._session_box(session_id)
        image_enc = box.encrypt_bytes(image_bytes, aad=image_id.encode("utf-8"))

        with self._db_connection() as conn:
            note_row = conn.execute(
                "SELECT 1 FROM notes WHERE session_id = ? AND note_id = ? AND is_deleted = 0",
                (session_id, normalized_note_id,),
            ).fetchone()
            if note_row is None:
                raise MemoryStoreError(
                    f"Note not found or deleted: {normalized_note_id}"
                )
            conn.execute(
                """
                INSERT INTO note_images
                    (image_id, note_id, session_id, image_enc, mime_type, width, height, alt_text, created_at, is_deleted)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, 0)
                """,
                (image_id, normalized_note_id, session_id, image_enc, mime_type, width, height, alt_text, now),
            )
        return {
            "image_id": image_id,
            "note_id": normalized_note_id,
            "mime_type": mime_type,
            "width": width,
            "height": height,
            "alt_text": alt_text,
            "created_at": now,
        }

    def get_note_image(self, session_id: str, image_id: str) -> dict[str, object] | None:
        """Retrieve a single image including decrypted bytes. Returns None if not found."""
        session_id = self._canonical_session_id(session_id)
        with self._db_connection() as conn:
            row = conn.execute(
                "SELECT ni.image_id, ni.note_id, ni.image_enc, ni.mime_type, ni.width, "
                "ni.height, ni.alt_text, ni.created_at "
                "FROM note_images ni "
                "INNER JOIN notes n ON n.note_id = ni.note_id "
                "WHERE ni.session_id = ? AND ni.image_id = ? AND ni.is_deleted = 0 AND n.is_deleted = 0",
                (session_id, image_id,),
            ).fetchone()
        if row is None:
            return None

        box = self._session_box(session_id)
        try:
            image_bytes = box.decrypt_bytes(row["image_enc"], aad=row["image_id"].encode("utf-8"))
        except Exception:
            logger.warning("Failed to decrypt image %s in session %s", image_id, session_id)
            return None

        return {
            "image_id": row["image_id"],
            "note_id": row["note_id"],
            "image_data": image_bytes,
            "mime_type": row["mime_type"],
            "width": int(row["width"]),
            "height": int(row["height"]),
            "alt_text": row["alt_text"],
            "created_at": float(row["created_at"]),
        }

    def list_note_images(self, session_id: str, note_id: str) -> list[dict[str, object]]:
        """List metadata for all images attached to a note (no bytes returned)."""
        session_id = self._canonical_session_id(session_id)
        normalized_note_id = self._resolve_note_id_alias(session_id, note_id)
        with self._db_connection() as conn:
            rows = conn.execute(
                "SELECT ni.image_id, ni.note_id, ni.mime_type, ni.width, ni.height, "
                "ni.alt_text, ni.created_at "
                "FROM note_images ni "
                "INNER JOIN notes n ON n.note_id = ni.note_id "
                "WHERE ni.session_id = ? AND ni.note_id = ? AND ni.is_deleted = 0 AND n.is_deleted = 0 "
                "ORDER BY ni.created_at ASC",
                (session_id, normalized_note_id,),
            ).fetchall()
        return [
            {
                "image_id": row["image_id"],
                "note_id": row["note_id"],
                "mime_type": row["mime_type"],
                "width": int(row["width"]),
                "height": int(row["height"]),
                "alt_text": row["alt_text"],
                "created_at": float(row["created_at"]),
            }
            for row in rows
        ]

    def delete_note_images_for_note(self, session_id: str, note_id: str) -> int:
        """Soft-delete all images for a note. Returns count of deleted images."""
        session_id = self._canonical_session_id(session_id)
        normalized_note_id = self._resolve_note_id_alias(session_id, note_id)
        with self._db_connection() as conn:
            result = conn.execute(
                "UPDATE note_images SET is_deleted = 1 "
                "WHERE session_id = ? AND note_id = ? AND is_deleted = 0",
                (session_id, normalized_note_id,),
            )
        return result.rowcount

    # ── note versions ──

    def list_note_versions(
        self, session_id: str, note_id: str, *, limit: int = 50
    ) -> list[dict[str, object]]:
        """List version history for a note (most recent first). Content is decrypted."""
        session_id = self._canonical_session_id(session_id)
        try:
            bounded_limit = max(1, min(int(limit), 500))
        except (TypeError, ValueError):
            bounded_limit = 50
        normalized_note_id = self._resolve_note_id_alias(session_id, note_id)
        box = self._session_box(session_id)
        with self._db_connection() as conn:
            rows = conn.execute(
                "SELECT version_id, note_id, content_enc, created_at "
                "FROM note_versions WHERE session_id = ? AND note_id = ? "
                "ORDER BY created_at DESC LIMIT ?",
                (session_id, normalized_note_id, bounded_limit),
            ).fetchall()

        versions: list[dict[str, object]] = []
        for row in rows:
            try:
                content = box.decrypt_text(
                    row["content_enc"], aad=row["note_id"].encode("utf-8")
                )
            except Exception:
                content = "(unable to decrypt)"
            versions.append({
                "version_id": row["version_id"],
                "note_id": row["note_id"],
                "content": content,
                "created_at": float(row["created_at"]),
            })
        return versions
