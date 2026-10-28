"""Ports of the memory and execution architecture (Session 7). Implemented by
``adapters/storage/arch_store.py`` (one encrypted SQLite database, ADR-0001).

Every method is synchronous and short; callers run them off the event loop. No method holds a
write transaction across a network or model call. Reads take the caller's readable scopes and
filter before anything is returned (Session 4's rule).
"""

from __future__ import annotations

from collections.abc import Sequence
from typing import Any, Protocol

from agent_host.contracts.types.accounting import UsageEntry
from agent_host.contracts.types.memory_arch import (
    CompactionDecision, Dependency, EffectIntent, EvidenceKind, EvidenceRef, KnowledgeRecord,
    Procedure, SemanticResult, TaskCheckpoint,
)


class StaleVersionError(RuntimeError):
    """Compare-and-swap failed: someone committed a newer version first."""


class ArchStoreUnavailable(RuntimeError):
    """The architecture store can't be opened; callers fall back to today's behavior."""


class EvidenceArchivePort(Protocol):
    def put(self, *, scope: str, kind: EvidenceKind, data: bytes,
            media_type: str = "application/octet-stream") -> EvidenceRef: ...

    def get(self, evidence_id: str, *, scopes: Sequence[str]) -> bytes | None:
        """The exact bytes, or None when absent, forgotten or outside ``scopes``."""
        ...

    def ref(self, evidence_id: str) -> EvidenceRef | None: ...

    def forget(self, evidence_id: str) -> bool: ...

    def forget_scope(self, scope: str) -> int: ...


class TaskCheckpointStorePort(Protocol):
    def commit(self, checkpoint: TaskCheckpoint, *, expected_version: int) -> int:
        """Store ``checkpoint`` as version ``expected_version + 1``. Raises
        ``StaleVersionError`` when the latest stored version isn't ``expected_version``."""
        ...

    def latest(self, run_id: str, branch_id: str = "main") -> TaskCheckpoint | None: ...

    def set_status(self, run_id: str, status: str, *, at_ms: int | None = None) -> None:
        """``working`` | ``finished`` | ``restored``."""
        ...

    def runs_with_status(self, status: str) -> list[str]: ...

    def record_event(self, run_id: str, seq: int, kind: str, at_ms: int, digest: str) -> bool:
        """False when ``seq`` was already recorded (events are never duplicated)."""
        ...

    def last_event_seq(self, run_id: str) -> int: ...

    def record_effect(self, run_id: str, intent: EffectIntent) -> None: ...

    def effects(self, run_id: str) -> list[EffectIntent]: ...

    def forget_run(self, run_id: str) -> None: ...


class UsageJournalStorePort(Protocol):
    def ingest(self, entry: UsageEntry) -> bool:
        """Idempotent on ``call_id``. A repeat with a more complete status replaces the row
        (reconciliation); an equal or less complete repeat is ignored. True when stored."""
        ...

    def entries(self, *, local_day: str | None = None, run_id: str | None = None,
                session_id: str | None = None, limit: int = 1000) -> list[UsageEntry]: ...

    def days(self) -> list[str]: ...


class KnowledgeStorePort(Protocol):
    def put_record(self, record: KnowledgeRecord, payload: bytes) -> None: ...

    def get_record(self, record_id: str, *, scopes: Sequence[str]
                   ) -> tuple[KnowledgeRecord, bytes | None] | None: ...

    def list_records(self, *, scopes: Sequence[str], kinds: Sequence[str] = (),
                     states: Sequence[str] = (), subject_key: str | None = None,
                     limit: int = 500) -> list[KnowledgeRecord]: ...

    def update_record(self, record: KnowledgeRecord, payload: bytes | None = None) -> None: ...

    def delete_payload(self, record_id: str) -> None: ...


class DependencyStorePort(Protocol):
    def set_dependencies(self, owner_kind: str, owner_id: str,
                         deps: Sequence[Dependency]) -> None: ...

    def dependents_of(self, dep_key: str) -> list[tuple[str, str, Dependency]]:
        """``(owner_kind, owner_id, dependency)`` for every owner depending on ``dep_key``."""
        ...

    def dependencies_of(self, owner_kind: str, owner_id: str) -> list[Dependency]: ...

    def drop_owner(self, owner_kind: str, owner_id: str) -> None: ...


class SemanticResultStorePort(Protocol):
    def put_result(self, result: SemanticResult, contract_key: str, payload: bytes) -> None: ...

    def find_by_contract(self, contract_key: str, *, scopes: Sequence[str]
                         ) -> list[tuple[SemanticResult, bytes]]: ...

    def get_result(self, result_id: str) -> SemanticResult | None: ...

    def update_result(self, result: SemanticResult) -> None: ...

    def results(self, *, scopes: Sequence[str], limit: int = 500) -> list[SemanticResult]: ...


class ProcedureStorePort(Protocol):
    def put_procedure(self, procedure: Procedure) -> None: ...

    def procedure(self, procedure_id: str, version: int | None = None) -> Procedure | None: ...

    def procedures(self, *, scopes: Sequence[str], family: str | None = None,
                   states: Sequence[str] = ()) -> list[Procedure]: ...


class CompactionLogPort(Protocol):
    def log_compaction(self, run_id: str, decision: CompactionDecision, at_ms: int) -> None: ...

    def compactions(self, run_id: str) -> list[CompactionDecision]: ...


class DocStorePort(Protocol):
    """Small encrypted named documents (indexes, flags, migration progress)."""

    def get_doc(self, name: str) -> dict[str, Any] | None: ...

    def put_doc(self, name: str, value: dict[str, Any]) -> None: ...
