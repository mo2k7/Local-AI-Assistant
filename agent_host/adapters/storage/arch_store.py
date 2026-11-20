"""One encrypted SQLite store for the memory and execution architecture (ADR-0001).

``<memory_root>/arch.db`` (the memory root is always blocked to ``files`` and carded for the
shell). Owner content only ever sits in AES-GCM payloads under the ``memory-arch`` purpose key,
each bound to its table and row id (AAD), so a ciphertext copied to another row fails closed.
Plaintext columns hold ids, hashes, enums, counts, timestamps and scope strings.

Writes are short ``BEGIN IMMEDIATE`` transactions on one connection guarded by a lock; no call
here waits on the network. A database that fails to open raises ``ArchStoreUnavailable`` so the
composition root can fall back to today's behavior.
"""

from __future__ import annotations

import hashlib
import json
import logging
import sqlite3
import stat
import threading
import time
from collections.abc import Callable, Iterator, Sequence
from contextlib import contextmanager
from pathlib import Path
from typing import Any, Final, TypeVar

from agent_host.contracts.ports.memory_arch import ArchStoreUnavailable, StaleVersionError
from agent_host.contracts.types.accounting import UsageEntry, UsageStatus
from agent_host.contracts.types.memory_arch import (
    CompactionDecision, Dependency, EffectIntent, EvidenceKind, EvidenceRef, KnowledgeRecord,
    Procedure, SemanticResult, TaskCheckpoint, content_digest, is_scope_wire,
)
from agent_host.contracts.types.record_codec import RecordCodecError, decode, encode
from agent_host.memory.crypto import CryptoBox

logger = logging.getLogger(__name__)
T = TypeVar("T")

_STATUS_RANK: Final = {UsageStatus.UNKNOWN: 0, UsageStatus.ESTIMATE: 1, UsageStatus.ACTUAL: 2}
# Checkpoint versions kept per run branch (only the newest is ever read; one more in reserve).
KEEP_CHECKPOINT_VERSIONS: Final = 2
# Retention (the integrator's store audit): nothing here grows without bound.
_DAY_MS: Final = 86_400_000
AGED_EVIDENCE_KINDS: Final = ("artifact", "compaction_input")   # captured tables, archives
AGED_EVIDENCE_MS: Final = 30 * _DAY_MS
# Per-call detail for 3 months (~2 KB a call, Session 2's soak); Session 6's ledger keeps the
# daily and per-chat totals far longer.
USAGE_JOURNAL_MS: Final = 92 * _DAY_MS
ENDED_RUN_MS: Final = 7 * _DAY_MS

_SCHEMA: Final = """
CREATE TABLE IF NOT EXISTS arch_schema (version INTEGER NOT NULL);
CREATE TABLE IF NOT EXISTS evidence (
    evidence_id TEXT PRIMARY KEY, scope TEXT NOT NULL, kind TEXT NOT NULL, size INTEGER NOT NULL,
    content_hash TEXT NOT NULL, media_type TEXT NOT NULL, created_ms INTEGER NOT NULL,
    payload TEXT);
CREATE INDEX IF NOT EXISTS evidence_scope ON evidence(scope, kind);
CREATE TABLE IF NOT EXISTS task_runs (
    run_id TEXT PRIMARY KEY, status TEXT NOT NULL, state_version INTEGER NOT NULL DEFAULT 0,
    updated_ms INTEGER NOT NULL DEFAULT 0);
CREATE TABLE IF NOT EXISTS task_checkpoints (
    run_id TEXT NOT NULL, branch_id TEXT NOT NULL, state_version INTEGER NOT NULL,
    body TEXT NOT NULL, continuation_id TEXT, PRIMARY KEY (run_id, branch_id, state_version));
CREATE TABLE IF NOT EXISTS task_events (
    run_id TEXT NOT NULL, seq INTEGER NOT NULL, kind TEXT NOT NULL, at_ms INTEGER NOT NULL,
    digest TEXT NOT NULL, PRIMARY KEY (run_id, seq));
CREATE TABLE IF NOT EXISTS effect_intents (
    run_id TEXT NOT NULL, effect_id TEXT NOT NULL, state TEXT NOT NULL, body TEXT NOT NULL,
    PRIMARY KEY (run_id, effect_id));
CREATE TABLE IF NOT EXISTS usage_calls (
    call_id TEXT PRIMARY KEY, local_day TEXT NOT NULL, at_ms INTEGER NOT NULL,
    session_id TEXT NOT NULL, run_id TEXT, status TEXT NOT NULL, body TEXT NOT NULL);
CREATE INDEX IF NOT EXISTS usage_day ON usage_calls(local_day, at_ms);
CREATE INDEX IF NOT EXISTS usage_run ON usage_calls(run_id);
CREATE INDEX IF NOT EXISTS usage_session ON usage_calls(session_id);
CREATE TABLE IF NOT EXISTS knowledge (
    record_id TEXT PRIMARY KEY, scope TEXT NOT NULL, kind TEXT NOT NULL, state TEXT NOT NULL,
    subject_hash TEXT NOT NULL, updated_ms INTEGER NOT NULL, meta TEXT NOT NULL, payload TEXT);
CREATE INDEX IF NOT EXISTS knowledge_scope ON knowledge(scope, kind, state);
CREATE INDEX IF NOT EXISTS knowledge_subject ON knowledge(subject_hash);
CREATE TABLE IF NOT EXISTS deps (
    owner_kind TEXT NOT NULL, owner_id TEXT NOT NULL, dep_key_hash TEXT NOT NULL,
    dep_kind TEXT NOT NULL, body TEXT NOT NULL,
    PRIMARY KEY (owner_kind, owner_id, dep_key_hash, dep_kind));
CREATE INDEX IF NOT EXISTS deps_key ON deps(dep_key_hash);
CREATE TABLE IF NOT EXISTS semantic_results (
    result_id TEXT PRIMARY KEY, scope TEXT NOT NULL, contract_key TEXT NOT NULL,
    created_ms INTEGER NOT NULL, meta TEXT NOT NULL, payload TEXT);
CREATE INDEX IF NOT EXISTS semantic_contract ON semantic_results(contract_key);
CREATE TABLE IF NOT EXISTS procedures (
    procedure_id TEXT NOT NULL, version INTEGER NOT NULL, scope TEXT NOT NULL,
    family_hash TEXT NOT NULL, state TEXT NOT NULL, meta TEXT NOT NULL,
    PRIMARY KEY (procedure_id, version));
CREATE TABLE IF NOT EXISTS compaction_log (
    run_id TEXT NOT NULL, seq INTEGER NOT NULL, at_ms INTEGER NOT NULL, body TEXT NOT NULL,
    PRIMARY KEY (run_id, seq));
CREATE TABLE IF NOT EXISTS embedding_generations (
    generation_id TEXT PRIMARY KEY, body TEXT NOT NULL);
CREATE TABLE IF NOT EXISTS embedding_vectors (
    generation_id TEXT NOT NULL, item_id TEXT NOT NULL, content_hash TEXT NOT NULL,
    scope TEXT NOT NULL, vector TEXT NOT NULL, PRIMARY KEY (generation_id, item_id));
CREATE TABLE IF NOT EXISTS kv (name TEXT PRIMARY KEY, body TEXT NOT NULL);
"""


def _key_hash(text: str) -> str:
    return hashlib.sha256(text.encode("utf-8")).hexdigest()[:32]


class ArchStore:
    """Implements every port in ``contracts/ports/memory_arch.py``."""

    SCHEMA_VERSION: Final = 2       # 2: task_checkpoints.continuation_id (reference checks)
    FILE_NAME: Final = "arch.db"

    def __init__(self, root: Path, *, key: bytes,
                 clock_ms: Callable[[], int] = lambda: time.time_ns() // 1_000_000) -> None:
        if len(key) != 32:
            raise ValueError("a 32-byte key is required")
        self._clock = clock_ms
        self.root = Path(root)
        self.path = self.root / self.FILE_NAME
        self._box = CryptoBox(key)
        self._lock = threading.RLock()
        try:
            self.root.mkdir(parents=True, exist_ok=True)
            self.root.chmod(0o700)
            self._conn = sqlite3.connect(self.path, timeout=5.0, check_same_thread=False,
                                         isolation_level=None)
            self._conn.row_factory = sqlite3.Row
            self._conn.execute("PRAGMA journal_mode=WAL")
            self._conn.execute("PRAGMA foreign_keys=ON")
            self._conn.execute("PRAGMA secure_delete=ON")   # forgotten payloads are overwritten
            self._conn.executescript(_SCHEMA)
            self._migrate()
            self._secure_files()
        except (OSError, sqlite3.Error) as exc:
            raise ArchStoreUnavailable(f"architecture store unavailable: {type(exc).__name__}") \
                from exc

    # -- plumbing ---------------------------------------------------------------

    def _secure_files(self) -> None:
        for suffix in ("", "-wal", "-shm"):
            path = Path(f"{self.path}{suffix}")
            if path.exists():
                path.chmod(0o600)
                if stat.S_IMODE(path.stat().st_mode) & 0o077:
                    raise ArchStoreUnavailable(f"insecure permissions on {path.name}")

    def _migrate(self) -> None:
        columns = {r["name"] for r in self._conn.execute("PRAGMA table_info(task_checkpoints)")}
        if "continuation_id" not in columns:          # a v1 file: add, then fill below
            self._conn.execute("ALTER TABLE task_checkpoints ADD COLUMN continuation_id TEXT")
        self._conn.execute("CREATE INDEX IF NOT EXISTS checkpoint_continuation ON "
                           "task_checkpoints(continuation_id)")
        row = self._conn.execute("SELECT version FROM arch_schema").fetchone()
        if row is None:
            self._conn.execute("INSERT INTO arch_schema(version) VALUES (?)",
                               (self.SCHEMA_VERSION,))
        elif row["version"] > self.SCHEMA_VERSION:
            # A newer app wrote this file: never rewrite or drop its data.
            raise ArchStoreUnavailable("architecture store is from a newer version")
        elif row["version"] < 2:
            self._fill_continuation_ids()
            # Evidence was stored with created_ms 0: date it now, so what's already there gets
            # a full retention period instead of vanishing at the first sweep.
            self._conn.execute("UPDATE evidence SET created_ms=? WHERE created_ms=0",
                               (self._clock(),))
            self._conn.execute("UPDATE arch_schema SET version=?", (self.SCHEMA_VERSION,))

    def _fill_continuation_ids(self) -> None:
        """v1 -> v2: each checkpoint's saved-conversation id, read once from its sealed body, so
        a conversation another checkpoint still uses is never deleted (content-addressed)."""
        rows = self._conn.execute("SELECT run_id, branch_id, state_version, body FROM "
                                  "task_checkpoints WHERE continuation_id IS NULL").fetchall()
        for row in rows:
            checkpoint = self._open_record(
                TaskCheckpoint, "task_checkpoints",
                f"{row['run_id']}/{row['branch_id']}/{row['state_version']}", row["body"])
            ref = getattr(checkpoint, "continuation", None)
            if ref is not None:
                self._conn.execute("UPDATE task_checkpoints SET continuation_id=? WHERE run_id=?"
                                   " AND branch_id=? AND state_version=?",
                                   (ref.evidence_id, row["run_id"], row["branch_id"],
                                    row["state_version"]))

    def schema_version(self) -> int:
        with self._lock:
            return int(self._conn.execute("SELECT version FROM arch_schema").fetchone()[0])

    @contextmanager
    def _write(self) -> Iterator[sqlite3.Connection]:
        with self._lock:
            self._conn.execute("BEGIN IMMEDIATE")
            try:
                yield self._conn
            except BaseException:
                self._conn.execute("ROLLBACK")
                raise
            else:
                self._conn.execute("COMMIT")
        self._secure_files()

    def _read(self, sql: str, params: Sequence[Any] = ()) -> list[sqlite3.Row]:
        with self._lock:
            return list(self._conn.execute(sql, tuple(params)))

    def _seal(self, table: str, row_id: str, data: bytes) -> str:
        return self._box.encrypt_bytes(data, aad=f"{table}:{row_id}".encode("utf-8"))

    def _open(self, table: str, row_id: str, sealed: str | None) -> bytes | None:
        if sealed is None:
            return None
        try:
            return self._box.decrypt_bytes(sealed, aad=f"{table}:{row_id}".encode("utf-8"))
        except Exception:  # wrong key, moved ciphertext or corruption: fail closed
            logger.warning("arch store: a %s payload failed authentication", table)
            return None

    def _seal_record(self, table: str, row_id: str, record: Any) -> str:
        return self._seal(table, row_id, json.dumps(encode(record), sort_keys=True).encode())

    def _open_record(self, cls: type[T], table: str, row_id: str, sealed: str | None) -> T | None:
        data = self._open(table, row_id, sealed)
        if data is None:
            return None
        try:
            return decode(cls, json.loads(data))
        except (RecordCodecError, ValueError) as exc:
            logger.warning("arch store: unreadable %s record (%s)", table, type(exc).__name__)
            return None

    @staticmethod
    def _scopes(scopes: Sequence[str]) -> tuple[str, ...]:
        clean = tuple(dict.fromkeys(scopes))
        if not clean or not all(is_scope_wire(s) for s in clean):
            raise ValueError("scopes must be 'general' or 'project:<id>' values")
        return clean

    def checkpoint_wal(self) -> None:
        with self._lock:
            self._conn.execute("PRAGMA wal_checkpoint(TRUNCATE)")

    def close(self) -> None:
        with self._lock:
            self._conn.close()

    # -- L4 evidence -------------------------------------------------------------

    def put(self, *, scope: str, kind: EvidenceKind, data: bytes,
            media_type: str = "application/octet-stream", created_ms: int = 0) -> EvidenceRef:
        if not is_scope_wire(scope):
            raise ValueError("scope must be 'general' or 'project:<id>'")
        created_ms = created_ms or self._clock()      # when it was stored (retention ages it)
        evidence_id = "ev-" + hashlib.sha256(
            scope.encode() + b"\x00" + kind.value.encode() + b"\x00" + data).hexdigest()[:40]
        ref = EvidenceRef(evidence_id=evidence_id, kind=kind, scope=scope, size=len(data),
                          content_hash=content_digest(data), media_type=media_type,
                          created_ms=created_ms)
        sealed = self._seal("evidence", evidence_id, data)
        with self._write() as conn:
            conn.execute(
                "INSERT INTO evidence(evidence_id, scope, kind, size, content_hash, media_type,"
                " created_ms, payload) VALUES (?,?,?,?,?,?,?,?) ON CONFLICT(evidence_id) DO"
                " UPDATE SET payload=COALESCE(evidence.payload, excluded.payload)",
                (evidence_id, scope, kind.value, len(data), ref.content_hash, media_type,
                 created_ms, sealed))
        return ref

    def get(self, evidence_id: str, *, scopes: Sequence[str]) -> bytes | None:
        allowed = self._scopes(scopes)
        rows = self._read("SELECT scope, payload FROM evidence WHERE evidence_id=?",
                          (evidence_id,))
        if not rows or rows[0]["scope"] not in allowed:
            return None
        return self._open("evidence", evidence_id, rows[0]["payload"])

    def ref(self, evidence_id: str) -> EvidenceRef | None:
        rows = self._read("SELECT * FROM evidence WHERE evidence_id=? AND payload IS NOT NULL",
                          (evidence_id,))
        if not rows:
            return None
        row = rows[0]
        return EvidenceRef(evidence_id=row["evidence_id"], kind=EvidenceKind(row["kind"]),
                           scope=row["scope"], size=row["size"], content_hash=row["content_hash"],
                           media_type=row["media_type"], created_ms=row["created_ms"])

    def forget(self, evidence_id: str) -> bool:
        with self._write() as conn:
            cursor = conn.execute("UPDATE evidence SET payload=NULL WHERE evidence_id=? AND "
                                  "payload IS NOT NULL", (evidence_id,))
            return cursor.rowcount > 0

    def forget_scope(self, scope: str) -> int:
        with self._write() as conn:
            cursor = conn.execute("UPDATE evidence SET payload=NULL WHERE scope=? AND "
                                  "payload IS NOT NULL", (scope,))
            return cursor.rowcount

    # -- L2 task state ------------------------------------------------------------

    def commit(self, checkpoint: TaskCheckpoint, *, expected_version: int) -> int:
        run_id, branch = checkpoint.identity.run_id, checkpoint.identity.branch_id
        new_version = expected_version + 1
        stored = TaskCheckpoint(**{**checkpoint.__dict__, "identity": type(checkpoint.identity)(
            **{**checkpoint.identity.__dict__, "state_version": new_version})})
        row_id = f"{run_id}/{branch}/{new_version}"
        sealed = self._seal_record("task_checkpoints", row_id, stored)
        with self._write() as conn:
            row = conn.execute("SELECT MAX(state_version) AS v FROM task_checkpoints WHERE "
                               "run_id=? AND branch_id=?", (run_id, branch)).fetchone()
            current = int(row["v"] or 0)
            if current != expected_version:
                raise StaleVersionError(f"expected version {expected_version}, found {current}")
            continuation = checkpoint.continuation.evidence_id \
                if checkpoint.continuation is not None else None
            conn.execute("INSERT INTO task_checkpoints(run_id, branch_id, state_version, body, "
                         "continuation_id) VALUES (?,?,?,?,?)",
                         (run_id, branch, new_version, sealed, continuation))
            # A checkpoint means the run is working (again): a resumed or rewound run must be
            # found by the next start's restore, whatever it was before (Session 1's audit).
            conn.execute("INSERT INTO task_runs(run_id, status, state_version, updated_ms) "
                         "VALUES (?, 'working', ?, ?) ON CONFLICT(run_id) DO UPDATE SET "
                         "status='working', state_version=excluded.state_version, "
                         "updated_ms=excluded.updated_ms",
                         (run_id, new_version, checkpoint.created_ms))
            # Only the newest versions are ever read (restore reads the latest); older ones are
            # superseded snapshots, and each archived its own saved conversation: both go.
            self._drop_checkpoints(conn, run_id, branch=branch,
                                   through_version=new_version - KEEP_CHECKPOINT_VERSIONS)
        return new_version

    def _drop_checkpoints(self, conn: Any, run_id: str, *, branch: str | None,
                          through_version: int | None) -> int:
        """Delete checkpoint rows (all of a run's, or one branch's up to a version) and the
        saved conversations they archived. Returns how many conversations went."""
        where, params = "run_id=?", list[Any]([run_id])
        if branch is not None:
            where, params = where + " AND branch_id=?", [*params, branch]
        if through_version is not None:
            if through_version < 1:
                return 0
            where, params = where + " AND state_version <= ?", [*params, through_version]
        evidence_ids = {row["continuation_id"] for row in conn.execute(
            f"SELECT continuation_id FROM task_checkpoints WHERE {where} AND "
            f"continuation_id IS NOT NULL", params).fetchall()}
        conn.execute(f"DELETE FROM task_checkpoints WHERE {where}", params)
        dropped = 0
        for evidence_id in evidence_ids:
            dropped += self._drop_unreferenced_continuation(conn, evidence_id)
        return dropped

    @staticmethod
    def _drop_unreferenced_continuation(conn: Any, evidence_id: str) -> int:
        """Saved conversations are content-addressed: one is deleted only when no checkpoint
        (of any run) still points at it."""
        cursor = conn.execute(
            "DELETE FROM evidence WHERE evidence_id=? AND kind=? AND NOT EXISTS (SELECT 1 FROM "
            "task_checkpoints WHERE continuation_id=evidence.evidence_id)",
            (evidence_id, EvidenceKind.CONTINUATION.value))
        return cursor.rowcount

    def discard_derived(self, evidence_id: str, kind: EvidenceKind) -> None:
        """Delete a derived record outright (a dropped context manifest): it is telemetry
        about a prompt, not owner evidence, so it leaves no tombstone row."""
        if kind not in (EvidenceKind.CONTEXT_MANIFEST,):
            raise ValueError("only derived records are discarded this way")
        with self._write() as conn:
            conn.execute("DELETE FROM evidence WHERE evidence_id=? AND kind=?",
                         (evidence_id, kind.value))

    def discard_continuation(self, evidence_id: str) -> None:
        """A saved conversation no checkpoint will ever reference (its commit failed)."""
        with self._write() as conn:
            self._drop_unreferenced_continuation(conn, evidence_id)

    def purge_ended_runs(self, *, ended_before_ms: int) -> int:
        """Finished or lost runs whose end is older than ``ended_before_ms``: their checkpoints,
        saved conversations, events, effect records and compaction log go."""
        with self._write() as conn:
            ended = [row["run_id"] for row in conn.execute(
                "SELECT run_id FROM task_runs WHERE status IN ('finished', 'lost') AND "
                "updated_ms < ?", (ended_before_ms,)).fetchall()]
            for run_id in ended:
                self._drop_checkpoints(conn, run_id, branch=None, through_version=None)
                for table in ("task_events", "effect_intents", "task_runs", "compaction_log"):
                    conn.execute(f"DELETE FROM {table} WHERE run_id=?", (run_id,))
        return len(ended)

    def latest(self, run_id: str, branch_id: str = "main") -> TaskCheckpoint | None:
        rows = self._read("SELECT state_version, body FROM task_checkpoints WHERE run_id=? AND "
                          "branch_id=? ORDER BY state_version DESC LIMIT 1", (run_id, branch_id))
        if not rows:
            return None
        row_id = f"{run_id}/{branch_id}/{rows[0]['state_version']}"
        return self._open_record(TaskCheckpoint, "task_checkpoints", row_id, rows[0]["body"])

    def set_status(self, run_id: str, status: str, *, at_ms: int | None = None) -> None:
        """``lost``: a run startup read but couldn't bring back (released, never re-read).
        ``at_ms`` stamps the change (an end's time starts its retention)."""
        if status not in {"working", "finished", "restored", "lost"}:
            raise ValueError("unknown run status")
        with self._write() as conn:
            if at_ms is None:
                conn.execute("INSERT INTO task_runs(run_id, status) VALUES (?, ?) ON "
                             "CONFLICT(run_id) DO UPDATE SET status=excluded.status",
                             (run_id, status))
            else:
                conn.execute("INSERT INTO task_runs(run_id, status, updated_ms) VALUES (?, ?, ?)"
                             " ON CONFLICT(run_id) DO UPDATE SET status=excluded.status, "
                             "updated_ms=excluded.updated_ms", (run_id, status, int(at_ms)))

    def runs_with_status(self, status: str) -> list[str]:
        return [row["run_id"] for row in self._read(
            "SELECT run_id FROM task_runs WHERE status=? ORDER BY updated_ms, run_id", (status,))]

    def record_event(self, run_id: str, seq: int, kind: str, at_ms: int, digest: str) -> bool:
        with self._write() as conn:
            cursor = conn.execute("INSERT OR IGNORE INTO task_events(run_id, seq, kind, at_ms, "
                                  "digest) VALUES (?,?,?,?,?)", (run_id, seq, kind, at_ms, digest))
            return cursor.rowcount > 0

    def last_event_seq(self, run_id: str) -> int:
        rows = self._read("SELECT MAX(seq) AS s FROM task_events WHERE run_id=?", (run_id,))
        return int(rows[0]["s"] or 0)

    def record_effect(self, run_id: str, intent: EffectIntent) -> None:
        body = self._seal_record("effect_intents", f"{run_id}/{intent.effect_id}", intent)
        with self._write() as conn:
            conn.execute("INSERT INTO effect_intents(run_id, effect_id, state, body) VALUES "
                         "(?,?,?,?) ON CONFLICT(run_id, effect_id) DO UPDATE SET "
                         "state=excluded.state, body=excluded.body",
                         (run_id, intent.effect_id, intent.state.value, body))

    def effects(self, run_id: str) -> list[EffectIntent]:
        out = []
        for row in self._read("SELECT effect_id, body FROM effect_intents WHERE run_id=? "
                              "ORDER BY rowid", (run_id,)):
            intent = self._open_record(EffectIntent, "effect_intents",
                                       f"{run_id}/{row['effect_id']}", row["body"])
            if intent is not None:
                out.append(intent)
        return out

    def forget_run(self, run_id: str) -> None:
        with self._write() as conn:
            for table in ("task_checkpoints", "task_events", "effect_intents", "task_runs",
                          "compaction_log"):
                conn.execute(f"DELETE FROM {table} WHERE run_id=?", (run_id,))

    # -- usage journal -------------------------------------------------------------

    def ingest(self, entry: UsageEntry) -> bool:
        body = self._seal_record("usage_calls", entry.call_id, entry)
        with self._write() as conn:
            row = conn.execute("SELECT status FROM usage_calls WHERE call_id=?",
                               (entry.call_id,)).fetchone()
            if row is not None and _STATUS_RANK[UsageStatus(row["status"])] >= \
                    _STATUS_RANK[entry.status]:
                return False
            conn.execute("INSERT INTO usage_calls(call_id, local_day, at_ms, session_id, run_id, "
                         "status, body) VALUES (?,?,?,?,?,?,?) ON CONFLICT(call_id) DO UPDATE SET"
                         " status=excluded.status, body=excluded.body",
                         (entry.call_id, entry.local_day, entry.at_ms, entry.session_id,
                          entry.run_id, entry.status.value, body))
            return True

    def entries(self, *, local_day: str | None = None, run_id: str | None = None,
                session_id: str | None = None, limit: int = 1000) -> list[UsageEntry]:
        clauses, params = [], []
        for column, value in (("local_day", local_day), ("run_id", run_id),
                              ("session_id", session_id)):
            if value is not None:
                clauses.append(f"{column}=?")
                params.append(value)
        where = f"WHERE {' AND '.join(clauses)}" if clauses else ""
        rows = self._read(f"SELECT call_id, body FROM usage_calls {where} ORDER BY at_ms, "
                          f"call_id LIMIT ?", (*params, max(1, min(limit, 100_000))))
        return [entry for row in rows if (entry := self._open_record(
            UsageEntry, "usage_calls", row["call_id"], row["body"])) is not None]

    def days(self) -> list[str]:
        return [row["local_day"] for row in self._read(
            "SELECT DISTINCT local_day FROM usage_calls ORDER BY local_day")]

    # -- L3 knowledge ---------------------------------------------------------------

    def put_record(self, record: KnowledgeRecord, payload: bytes) -> None:
        self._upsert_record(record, payload, replace_payload=True)

    def update_record(self, record: KnowledgeRecord, payload: bytes | None = None) -> None:
        self._upsert_record(record, payload, replace_payload=payload is not None)

    def _upsert_record(self, record: KnowledgeRecord, payload: bytes | None, *,
                       replace_payload: bool) -> None:
        meta = self._seal_record("knowledge.meta", record.record_id, record)
        sealed = self._seal("knowledge", record.record_id, payload) if payload is not None \
            else None
        with self._write() as conn:
            conn.execute(
                "INSERT INTO knowledge(record_id, scope, kind, state, subject_hash, updated_ms, "
                "meta, payload) VALUES (?,?,?,?,?,?,?,?) ON CONFLICT(record_id) DO UPDATE SET "
                "scope=excluded.scope, kind=excluded.kind, state=excluded.state, "
                "subject_hash=excluded.subject_hash, updated_ms=excluded.updated_ms, "
                "meta=excluded.meta" + (", payload=excluded.payload" if replace_payload else ""),
                (record.record_id, record.scope, record.kind.value, record.state.value,
                 _key_hash(record.subject_key), record.updated_ms, meta, sealed))

    def get_record(self, record_id: str, *, scopes: Sequence[str]
                   ) -> tuple[KnowledgeRecord, bytes | None] | None:
        allowed = self._scopes(scopes)
        rows = self._read("SELECT scope, meta, payload FROM knowledge WHERE record_id=?",
                          (record_id,))
        if not rows or rows[0]["scope"] not in allowed:
            return None
        record = self._open_record(KnowledgeRecord, "knowledge.meta", record_id, rows[0]["meta"])
        if record is None:
            return None
        return record, self._open("knowledge", record_id, rows[0]["payload"])

    def list_records(self, *, scopes: Sequence[str], kinds: Sequence[str] = (),
                     states: Sequence[str] = (), subject_key: str | None = None,
                     limit: int = 500) -> list[KnowledgeRecord]:
        allowed = self._scopes(scopes)
        clauses = [f"scope IN ({','.join('?' * len(allowed))})"]
        params: list[Any] = list(allowed)
        if kinds:
            clauses.append(f"kind IN ({','.join('?' * len(kinds))})")
            params += list(kinds)
        if states:
            clauses.append(f"state IN ({','.join('?' * len(states))})")
            params += list(states)
        if subject_key is not None:
            clauses.append("subject_hash=?")
            params.append(_key_hash(subject_key))
        rows = self._read(f"SELECT record_id, meta FROM knowledge WHERE {' AND '.join(clauses)}"
                          f" ORDER BY updated_ms DESC, record_id LIMIT ?",
                          (*params, max(1, min(limit, 10_000))))
        out = []
        for row in rows:
            record = self._open_record(KnowledgeRecord, "knowledge.meta", row["record_id"],
                                       row["meta"])
            if record is not None and record.scope in allowed:
                out.append(record)
        return out

    def delete_payload(self, record_id: str) -> None:
        with self._write() as conn:
            conn.execute("UPDATE knowledge SET payload=NULL WHERE record_id=?", (record_id,))

    # -- dependencies -----------------------------------------------------------------

    @staticmethod
    def _dep_row_id(owner_kind: str, owner_id: str, key_hash: str, kind: str) -> str:
        return f"{owner_kind}/{owner_id}/{key_hash}/{kind}"

    def set_dependencies(self, owner_kind: str, owner_id: str, deps: Sequence[Dependency]) -> None:
        with self._write() as conn:
            conn.execute("DELETE FROM deps WHERE owner_kind=? AND owner_id=?",
                         (owner_kind, owner_id))
            for dep in deps:
                key_hash = _key_hash(dep.key)
                row_id = self._dep_row_id(owner_kind, owner_id, key_hash, dep.kind.value)
                conn.execute("INSERT OR REPLACE INTO deps(owner_kind, owner_id, dep_key_hash, "
                             "dep_kind, body) VALUES (?,?,?,?,?)",
                             (owner_kind, owner_id, key_hash, dep.kind.value,
                              self._seal_record("deps", row_id, dep)))

    def _open_dep(self, row: sqlite3.Row) -> Dependency | None:
        row_id = self._dep_row_id(row["owner_kind"], row["owner_id"], row["dep_key_hash"],
                                  row["dep_kind"])
        return self._open_record(Dependency, "deps", row_id, row["body"])

    def dependents_of(self, dep_key: str) -> list[tuple[str, str, Dependency]]:
        out = []
        for row in self._read("SELECT * FROM deps WHERE dep_key_hash=? ORDER BY owner_kind, "
                              "owner_id", (_key_hash(dep_key),)):
            dep = self._open_dep(row)
            if dep is not None and dep.key == dep_key:
                out.append((row["owner_kind"], row["owner_id"], dep))
        return out

    def dependencies_of(self, owner_kind: str, owner_id: str) -> list[Dependency]:
        rows = self._read("SELECT * FROM deps WHERE owner_kind=? AND owner_id=? ORDER BY rowid",
                          (owner_kind, owner_id))
        return [dep for row in rows if (dep := self._open_dep(row)) is not None]

    def drop_owner(self, owner_kind: str, owner_id: str) -> None:
        with self._write() as conn:
            conn.execute("DELETE FROM deps WHERE owner_kind=? AND owner_id=?",
                         (owner_kind, owner_id))

    # -- semantic results --------------------------------------------------------------

    def put_result(self, result: SemanticResult, contract_key: str, payload: bytes) -> None:
        with self._write() as conn:
            conn.execute("INSERT OR REPLACE INTO semantic_results(result_id, scope, contract_key,"
                         " created_ms, meta, payload) VALUES (?,?,?,?,?,?)",
                         (result.result_id, result.scope, contract_key, result.created_ms,
                          self._seal_record("semantic.meta", result.result_id, result),
                          self._seal("semantic", result.result_id, payload)))

    def find_by_contract(self, contract_key: str, *, scopes: Sequence[str]
                         ) -> list[tuple[SemanticResult, bytes]]:
        allowed = self._scopes(scopes)
        out = []
        for row in self._read("SELECT * FROM semantic_results WHERE contract_key=? ORDER BY "
                              "created_ms DESC", (contract_key,)):
            if row["scope"] not in allowed:
                continue
            result = self._open_record(SemanticResult, "semantic.meta", row["result_id"],
                                       row["meta"])
            payload = self._open("semantic", row["result_id"], row["payload"])
            if result is not None and payload is not None:
                out.append((result, payload))
        return out

    def get_result(self, result_id: str) -> SemanticResult | None:
        rows = self._read("SELECT meta FROM semantic_results WHERE result_id=?", (result_id,))
        if not rows:
            return None
        return self._open_record(SemanticResult, "semantic.meta", result_id, rows[0]["meta"])

    def update_result(self, result: SemanticResult) -> None:
        with self._write() as conn:
            conn.execute("UPDATE semantic_results SET meta=? WHERE result_id=?",
                         (self._seal_record("semantic.meta", result.result_id, result),
                          result.result_id))

    def delete_result(self, result_id: str) -> None:
        with self._write() as conn:
            conn.execute("DELETE FROM semantic_results WHERE result_id=?", (result_id,))

    def results(self, *, scopes: Sequence[str], limit: int = 500) -> list[SemanticResult]:
        allowed = self._scopes(scopes)
        out = []
        for row in self._read(f"SELECT result_id, meta FROM semantic_results WHERE scope IN "
                              f"({','.join('?' * len(allowed))}) ORDER BY created_ms DESC LIMIT ?",
                              (*allowed, max(1, min(limit, 10_000)))):
            result = self._open_record(SemanticResult, "semantic.meta", row["result_id"],
                                       row["meta"])
            if result is not None:
                out.append(result)
        return out

    # -- procedures ----------------------------------------------------------------------

    def put_procedure(self, procedure: Procedure) -> None:
        row_id = f"{procedure.procedure_id}/{procedure.version}"
        with self._write() as conn:
            conn.execute("INSERT OR REPLACE INTO procedures(procedure_id, version, scope, "
                         "family_hash, state, meta) VALUES (?,?,?,?,?,?)",
                         (procedure.procedure_id, procedure.version, procedure.scope,
                          _key_hash(procedure.family), procedure.state.value,
                          self._seal_record("procedures", row_id, procedure)))

    def procedure(self, procedure_id: str, version: int | None = None) -> Procedure | None:
        if version is None:
            rows = self._read("SELECT version, meta FROM procedures WHERE procedure_id=? ORDER BY"
                              " version DESC LIMIT 1", (procedure_id,))
        else:
            rows = self._read("SELECT version, meta FROM procedures WHERE procedure_id=? AND "
                              "version=?", (procedure_id, version))
        if not rows:
            return None
        return self._open_record(Procedure, "procedures",
                                 f"{procedure_id}/{rows[0]['version']}", rows[0]["meta"])

    def procedures(self, *, scopes: Sequence[str], family: str | None = None,
                   states: Sequence[str] = ()) -> list[Procedure]:
        allowed = self._scopes(scopes)
        clauses = [f"scope IN ({','.join('?' * len(allowed))})"]
        params: list[Any] = list(allowed)
        if family is not None:
            clauses.append("family_hash=?")
            params.append(_key_hash(family))
        if states:
            clauses.append(f"state IN ({','.join('?' * len(states))})")
            params += list(states)
        out = []
        for row in self._read(f"SELECT procedure_id, version, meta FROM procedures WHERE "
                              f"{' AND '.join(clauses)} ORDER BY procedure_id, version", params):
            procedure = self._open_record(Procedure, "procedures",
                                          f"{row['procedure_id']}/{row['version']}", row["meta"])
            if procedure is not None:
                out.append(procedure)
        return out

    # -- compaction log ---------------------------------------------------------------

    def log_compaction(self, run_id: str, decision: CompactionDecision, at_ms: int) -> None:
        with self._write() as conn:
            row = conn.execute("SELECT MAX(seq) AS s FROM compaction_log WHERE run_id=?",
                               (run_id,)).fetchone()
            seq = int(row["s"] or 0) + 1
            conn.execute("INSERT INTO compaction_log(run_id, seq, at_ms, body) VALUES (?,?,?,?)",
                         (run_id, seq, at_ms,
                          self._seal_record("compaction_log", f"{run_id}/{seq}", decision)))

    def compactions(self, run_id: str) -> list[CompactionDecision]:
        rows = self._read("SELECT seq, body FROM compaction_log WHERE run_id=? ORDER BY seq",
                          (run_id,))
        return [decision for row in rows if (decision := self._open_record(
            CompactionDecision, "compaction_log", f"{run_id}/{row['seq']}", row["body"]))
            is not None]

    # -- small named documents (flags, migration progress) ------------------------------

    def get_doc(self, name: str) -> dict[str, Any] | None:
        rows = self._read("SELECT body FROM kv WHERE name=?", (name,))
        if not rows:
            return None
        data = self._open("kv", name, rows[0]["body"])
        if data is None:
            return None
        value = json.loads(data)
        return value if isinstance(value, dict) else None

    def put_doc(self, name: str, value: dict[str, Any]) -> None:
        sealed = self._seal("kv", name, json.dumps(value, sort_keys=True).encode())
        with self._write() as conn:
            conn.execute("INSERT INTO kv(name, body) VALUES (?, ?) ON CONFLICT(name) DO UPDATE "
                         "SET body=excluded.body", (name, sealed))


def store_maintenance(store: ArchStore, *, now_ms: int) -> dict[str, int]:
    """One retention sweep (the composition root runs it at start and every few hours): aged
    captured tables and archived tool results, usage journal rows past 3 months, and runs that
    ended more than a week ago. Owner evidence of other kinds is never touched here."""
    removed = {"evidence": 0, "usage_calls": 0, "runs": 0}
    placeholders = ",".join("?" for _ in AGED_EVIDENCE_KINDS)
    with store._write() as conn:
        removed["evidence"] = conn.execute(
            f"DELETE FROM evidence WHERE kind IN ({placeholders}) AND created_ms < ?",
            (*AGED_EVIDENCE_KINDS, now_ms - AGED_EVIDENCE_MS)).rowcount
        # Tombstones of dropped context manifests (an older build forgot instead of deleting).
        removed["evidence"] += conn.execute(
            "DELETE FROM evidence WHERE kind=? AND payload IS NULL",
            (EvidenceKind.CONTEXT_MANIFEST.value,)).rowcount
        removed["usage_calls"] = conn.execute(
            "DELETE FROM usage_calls WHERE at_ms < ?", (now_ms - USAGE_JOURNAL_MS,)).rowcount
    removed["runs"] = store.purge_ended_runs(ended_before_ms=now_ms - ENDED_RUN_MS)
    return removed
