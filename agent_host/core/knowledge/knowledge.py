"""L3 Durable Knowledge: admit, supersede, correct, forget, revoke (Session 7, spec §5 L3, §20).

Records live in ``arch.db`` (encrypted payloads). The existing long-term memories in
``memory.db`` are governed, not copied: each gets a sidecar record ``mem:<memory_id>`` (no payload
here) carrying provenance, trust, state, supersession and dependencies, so the owner can inspect,
correct and forget them in one place and retrieval honors the result.

Rules (spec):
- Only the owner's own words or approval make an owner preference (``PREFERENCE_TRUST``).
- A task-specific choice stays with its chat or run; it is never read elsewhere.
- Text from documents is data (``DOCUMENT_CONTENT``), never policy.
- A new record about the same subject supersedes the old one instead of piling up.
- Forgetting takes effect at once (state + derived results invalidated); the payload is purged
  after a short undo window, or at once with ``purge_now``.
"""

from __future__ import annotations

import json
import secrets
import time
from collections.abc import Callable, Iterable, Sequence
from dataclasses import dataclass, replace
from typing import Any, Final, Protocol

from agent_host.contracts.ports.memory_arch import DependencyStorePort, KnowledgeStorePort
from agent_host.contracts.types.memory_arch import (
    PREFERENCE_TRUST, Dependency, DependencyManifest, FreshnessKind,
    FreshnessPolicy, KnowledgeRecord, Provenance, RecordKind, RecordState, TrustClass,
    ValidationStatus, readable_scopes,
)

UNDO_WINDOW_MS: Final = 30_000
MAX_TEXT: Final = 20_000
LEGACY_PREFIX: Final = "mem:"


class LegacyMemoryPort(Protocol):
    """The existing memory store (``MemoryManager``), for memories L3 governs."""

    def delete_memory(self, session_id: str, memory_id: str) -> bool: ...

    def memory_text(self, memory_id: str) -> str | None: ...


Invalidate = Callable[[str], int]   # dependency key -> how many derived results it invalidated


@dataclass(frozen=True)
class RecordView:
    record: KnowledgeRecord
    text: str | None                    # None when forgotten or held by the legacy store
    owner_stated: bool
    current: bool


class _Revised:
    """The knowledge store, counting writes (``KnowledgeService.revision``)."""

    def __init__(self, store: KnowledgeStorePort) -> None:
        self._inner = store
        self.revision = 0

    def __getattr__(self, name: str) -> Any:
        return getattr(self._inner, name)

    def put_record(self, *args: Any, **kwargs: Any) -> Any:
        self.revision += 1
        return self._inner.put_record(*args, **kwargs)

    def update_record(self, *args: Any, **kwargs: Any) -> Any:
        self.revision += 1
        return self._inner.update_record(*args, **kwargs)

    def delete_payload(self, *args: Any, **kwargs: Any) -> Any:
        self.revision += 1
        return self._inner.delete_payload(*args, **kwargs)


class KnowledgeService:
    def __init__(self, store: KnowledgeStorePort, deps: DependencyStorePort, *,
                 clock_ms: Callable[[], int] = lambda: time.time_ns() // 1_000_000,
                 legacy: LegacyMemoryPort | None = None,
                 invalidate: Invalidate | None = None,
                 undo_window_ms: int = UNDO_WINDOW_MS) -> None:
        self._store: Any = _Revised(store)
        self._deps, self._clock = deps, clock_ms
        self._legacy, self._invalidate = legacy, invalidate
        self._undo_ms = undo_window_ms

    # -- admission ---------------------------------------------------------------

    def remember(self, *, kind: RecordKind, scope: str, text: str, provenance: Provenance,
                 trust: TrustClass, subject_key: str = "",
                 valid_until_ms: int | None = None,
                 dependencies: Sequence[Dependency] = ()) -> KnowledgeRecord:
        text = text.strip()
        if not text or len(text) > MAX_TEXT:
            raise ValueError(f"text must be 1-{MAX_TEXT} characters")
        if kind == RecordKind.OWNER_PREFERENCE and trust not in PREFERENCE_TRUST:
            raise ValueError("only the owner's own words or approval make an owner preference")
        if trust == TrustClass.DOCUMENT_CONTENT and kind in (RecordKind.OWNER_PREFERENCE,
                                                            RecordKind.PROJECT_DECISION):
            raise ValueError("text found in a document is data, never a preference or decision")
        if kind == RecordKind.TASK_CHOICE and not (provenance.session_id or provenance.run_id):
            raise ValueError("a task choice names the chat or run it belongs to")
        readable_scopes(scope)  # validates
        now = self._clock()
        current = self._current(scope, kind, subject_key) if subject_key else []
        for old in current:
            if self._payload_text(old) == text:
                touched = replace(old, updated_ms=now)
                self._store.update_record(touched)
                return touched
        record = KnowledgeRecord(
            record_id=f"k-{secrets.token_hex(12)}", kind=kind, scope=scope,
            payload_schema_version=1, payload_ref="self", provenance=provenance, trust=trust,
            version=1, created_ms=now, updated_ms=now, subject_key=subject_key,
            valid_until_ms=valid_until_ms,
            freshness=FreshnessPolicy(FreshnessKind.UNTIL_SUPERSEDED),
            supersedes=tuple(old.record_id for old in current),
            dependency_manifest=DependencyManifest(tuple(dependencies), complete=True),
            validation=ValidationStatus.VALIDATED if trust in PREFERENCE_TRUST
            else ValidationStatus.UNVALIDATED)
        self._store.put_record(record, _payload(text))
        if dependencies:
            self._deps.set_dependencies("record", record.record_id, list(dependencies))
        for old in current:
            self._supersede(old, record.record_id, now)
        return record

    def adopt_legacy(self, *, memory_id: str, scope: str, legacy_kind: str, session_id: str,
                     message_id: str, trust_flags: Iterable[str], created_ms: int,
                     fact_key: str) -> KnowledgeRecord:
        """A governance sidecar for an existing ``memory.db`` memory (migration, M10). The
        provenance is exactly what the old store recorded; nothing is invented."""
        record_id = LEGACY_PREFIX + memory_id
        found = self._store.get_record(record_id, scopes=readable_scopes(scope))
        if found is not None:
            return found[0]
        flags = set(trust_flags)
        trust = (TrustClass.OWNER_STATED if "user_stated" in flags
                 else TrustClass.ASSISTANT_INFERRED if flags & {"assistant_inferred",
                                                                "assistant_reported"}
                 else TrustClass.MIGRATED_UNVERIFIED)
        kind = {"preference": RecordKind.OWNER_PREFERENCE if trust in PREFERENCE_TRUST
                else RecordKind.INFERRED_NOTE,
                "profile_fact": RecordKind.PROJECT_FACT if trust in PREFERENCE_TRUST
                else RecordKind.INFERRED_NOTE,
                # Past requests and conversation outcomes: history, never a preference or a
                # task choice (they stay recallable as before, labelled as reported).
                "task_state": RecordKind.INFERRED_NOTE,
                "artifact_reference": RecordKind.SOURCE_CLAIM}.get(legacy_kind,
                                                                    RecordKind.INFERRED_NOTE)
        record = KnowledgeRecord(
            record_id=record_id, kind=kind, scope=scope, payload_schema_version=1,
            payload_ref="legacy", trust=trust, version=1, created_ms=created_ms,
            updated_ms=self._clock(), subject_key=f"legacy:{fact_key}",
            provenance=Provenance("migration", session_id=session_id, message_id=message_id,
                                  note="from the earlier memory store; trust flags: "
                                       + (",".join(sorted(flags)) or "none")))
        self._store.put_record(record, b"")
        return record

    # -- owner controls -----------------------------------------------------------

    def correct(self, record_id: str, text: str, *, scopes: Sequence[str]) -> KnowledgeRecord:
        """The owner's correction: a new owner-stated record that supersedes the old one."""
        old = self._get(record_id, scopes)
        kind = old.kind if old.kind != RecordKind.INFERRED_NOTE else RecordKind.PROJECT_FACT
        record = self.remember(
            kind=kind, scope=old.scope, text=text, trust=TrustClass.OWNER_STATED,
            subject_key=old.subject_key or f"corrected:{old.record_id}",
            provenance=Provenance("owner", session_id=old.provenance.session_id,
                                  note=f"corrects {old.record_id}"))
        if old.state == RecordState.ACTIVE:
            self._supersede(old, record.record_id, self._clock())
        return record

    def promote_to_preference(self, record_id: str, *, scopes: Sequence[str]) -> KnowledgeRecord:
        """Only the owner's explicit approval turns an inferred note into a preference."""
        old = self._get(record_id, scopes)
        text = self._payload_text(old)
        if text is None:
            raise ValueError("this memory's text isn't available to promote")
        record = self.remember(kind=RecordKind.OWNER_PREFERENCE, scope=old.scope, text=text,
                               trust=TrustClass.OWNER_APPROVED,
                               subject_key=old.subject_key or f"pref:{old.record_id}",
                               provenance=Provenance("owner", session_id=old.provenance.session_id,
                                                     note=f"approved from {old.record_id}"))
        if old.state == RecordState.ACTIVE:
            self._supersede(old, record.record_id, self._clock())
        return record

    def forget(self, record_id: str, *, scopes: Sequence[str]) -> int:
        """Forget at once (and everything derived from it); the payload is purged after the
        undo window. Returns how many derived results were invalidated."""
        record = self._get(record_id, scopes)
        now = self._clock()
        self._store.update_record(replace(record, state=RecordState.FORGOTTEN, updated_ms=now,
                                          valid_until_ms=now + self._undo_ms))
        return self._propagate(record.record_id, record.scope)

    def undo_forget(self, record_id: str, *, scopes: Sequence[str]) -> bool:
        record = self._get(record_id, scopes)
        now = self._clock()
        if record.state != RecordState.FORGOTTEN or (record.valid_until_ms or 0) < now:
            return False
        self._store.update_record(replace(record, state=RecordState.ACTIVE, updated_ms=now,
                                          valid_until_ms=None))
        return True

    def purge_expired(self, *, scopes: Sequence[str], now_ms: int | None = None) -> int:
        """Delete the payloads of records forgotten longer than the undo window ago."""
        now = self._clock() if now_ms is None else now_ms
        purged = 0
        for record in self._store.list_records(scopes=scopes,
                                               states=(RecordState.FORGOTTEN.value,),
                                               limit=10_000):
            if (record.valid_until_ms or 0) <= now:
                self._erase(record)
                purged += 1
        return purged

    def purge_now(self, record_id: str, *, scopes: Sequence[str]) -> None:
        record = self._get(record_id, scopes)
        if record.state != RecordState.FORGOTTEN:
            self.forget(record_id, scopes=scopes)
            record = self._get(record_id, scopes)
        self._erase(record)

    def revoke_scope(self, scope: str) -> int:
        """A scope's access went away (a project deleted or its folder removed)."""
        count = 0
        for record in self._store.list_records(scopes=(scope,),
                                               states=(RecordState.ACTIVE.value,),
                                               limit=10_000):
            if record.scope != scope:
                continue
            self._store.update_record(replace(record, state=RecordState.REVOKED,
                                              updated_ms=self._clock()))
            self._propagate(record.record_id, record.scope)
            count += 1
        if self._invalidate is not None:
            self._invalidate(f"scope:{scope}")
        return count

    def on_session_moved(self, session_id: str, old_scope: str, new_scope: str) -> int:
        """Session 4's move rule: what a chat taught moves with it; owner globals stay."""
        moved = 0
        for record in self._store.list_records(scopes=(old_scope,), limit=10_000):
            if record.scope != old_scope or record.provenance.session_id != session_id:
                continue
            if record.kind == RecordKind.OWNER_PREFERENCE and old_scope == "general":
                continue
            text = self._payload_text(record) if record.payload_ref == "self" else None
            self._store.update_record(replace(record, scope=new_scope, updated_ms=self._clock()),
                                      _payload(text) if text is not None else None)
            self._propagate(record.record_id, old_scope)
            moved += 1
        if self._invalidate is not None and moved:
            self._invalidate(f"scope:{old_scope}")
        return moved

    # -- reads ---------------------------------------------------------------------

    def view(self, record_id: str, *, scopes: Sequence[str]) -> RecordView:
        record = self._get(record_id, scopes)
        return RecordView(record=record, text=self._payload_text(record),
                          owner_stated=record.trust in PREFERENCE_TRUST,
                          current=record.state == RecordState.ACTIVE)

    def listing(self, *, scope: str, include_inactive: bool = False,
                kinds: Sequence[RecordKind] = ()) -> list[RecordView]:
        states = () if include_inactive else (RecordState.ACTIVE.value,)
        records = self._store.list_records(scopes=readable_scopes(scope),
                                           kinds=[k.value for k in kinds], states=states,
                                           limit=2_000)
        return [RecordView(record=r, text=self._payload_text(r),
                           owner_stated=r.trust in PREFERENCE_TRUST,
                           current=r.state == RecordState.ACTIVE) for r in records]

    def history(self, record_id: str, *, scopes: Sequence[str]) -> list[KnowledgeRecord]:
        """The record and every version it superseded, newest first."""
        chain: list[KnowledgeRecord] = []
        pending = [record_id]
        seen: set[str] = set()
        while pending and len(chain) < 50:
            current = pending.pop()
            if current in seen:
                continue
            seen.add(current)
            found = self._store.get_record(current, scopes=scopes)
            if found is None:
                continue
            chain.append(found[0])
            pending.extend(found[0].supersedes)
        return sorted(chain, key=lambda r: r.created_ms, reverse=True)

    def active_for(self, *, scope: str, session_id: str = "", run_id: str = "",
                   kinds: Sequence[RecordKind] = ()) -> list[tuple[KnowledgeRecord, str]]:
        """What retrieval may consider for this caller: active, unexpired, readable, and a task
        choice only for the chat or run that made it. Legacy sidecars have no text here."""
        now = self._clock()
        out = []
        for view in self.listing(scope=scope, kinds=kinds):
            record = view.record
            if record.record_id.startswith(LEGACY_PREFIX):
                continue        # recalled by memory.db's own recall (governed); never twice
            if record.valid_until_ms is not None and record.valid_until_ms <= now:
                continue
            if record.kind == RecordKind.TASK_CHOICE and not (
                    (session_id and record.provenance.session_id == session_id)
                    or (run_id and record.provenance.run_id == run_id)):
                continue
            if view.text is not None:
                out.append((record, view.text))
        return out

    def inactive_legacy_ids(self, *, scope: str) -> frozenset[str]:
        """Existing memories the owner superseded, forgot or that were revoked: retrieval of
        ``memory.db`` must leave these out."""
        ids = set()
        for record in self._store.list_records(scopes=readable_scopes(scope), limit=10_000):
            if record.record_id.startswith(LEGACY_PREFIX) and record.state != RecordState.ACTIVE:
                ids.add(record.record_id[len(LEGACY_PREFIX):])
        return frozenset(ids)

    def is_adopted(self, memory_id: str, *, scope: str) -> bool:
        return self._store.get_record(LEGACY_PREFIX + memory_id,
                                      scopes=readable_scopes(scope)) is not None

    @property
    def revision(self) -> int:
        """Bumped by every write, so a cache of what retrieval must leave out is never
        stale (forgetting takes effect from the next prompt)."""
        return int(self._store.revision)

    # -- internals -------------------------------------------------------------------

    def _get(self, record_id: str, scopes: Sequence[str]) -> KnowledgeRecord:
        found = self._store.get_record(record_id, scopes=scopes)
        if found is None:
            raise LookupError("no such memory in this scope")
        return found[0]

    def _current(self, scope: str, kind: RecordKind, subject_key: str) -> list[KnowledgeRecord]:
        return [r for r in self._store.list_records(scopes=(scope,), kinds=(kind.value,),
                                                    states=(RecordState.ACTIVE.value,),
                                                    subject_key=subject_key)
                if r.scope == scope]

    def _supersede(self, old: KnowledgeRecord, by: str, now: int) -> None:
        self._store.update_record(replace(old, state=RecordState.SUPERSEDED, superseded_by=by,
                                          updated_ms=now))
        self._propagate(old.record_id, old.scope)

    def _propagate(self, record_id: str, scope: str | None = None) -> int:
        """Everything derived from the record, plus results whose dependency lists weren't
        proven complete in its scope (they depend on any change there)."""
        if self._invalidate is None:
            return 0
        count = self._invalidate(f"record:{record_id}")
        if scope is not None:
            count += self._invalidate(f"scope-any:{scope}")
        return count

    def _payload_text(self, record: KnowledgeRecord) -> str | None:
        if record.payload_ref == "legacy":   # governed, not copied: read from its own store
            reader = getattr(self._legacy, "memory_text", None)
            if not callable(reader) or not record.record_id.startswith(LEGACY_PREFIX):
                return None
            text = reader(record.record_id[len(LEGACY_PREFIX):])
            return text if isinstance(text, str) else None
        if record.payload_ref != "self":
            return None
        found = self._store.get_record(record.record_id, scopes=(record.scope,))
        if found is None or not found[1]:
            return None
        try:
            value: Any = json.loads(found[1])
        except ValueError:
            return None
        text = value.get("text") if isinstance(value, dict) else None
        return text if isinstance(text, str) else None

    def _erase(self, record: KnowledgeRecord) -> None:
        if record.record_id.startswith(LEGACY_PREFIX) and self._legacy is not None:
            self._legacy.delete_memory(record.provenance.session_id,
                                       record.record_id[len(LEGACY_PREFIX):])
        self._store.delete_payload(record.record_id)
        self._deps.drop_owner("record", record.record_id)


def _payload(text: str) -> bytes:
    return json.dumps({"text": text}, ensure_ascii=False).encode("utf-8")
