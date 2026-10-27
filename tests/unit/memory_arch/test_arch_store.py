"""The one encrypted SQLite store behind L2–L4, the usage journal and indexes (ADR-0001)."""

from __future__ import annotations

import sqlite3
import stat
from decimal import Decimal
from pathlib import Path

import pytest

from agent_host.adapters.storage.arch_store import ArchStore
from agent_host.contracts.ports.memory_arch import StaleVersionError
from agent_host.contracts.types.accounting import (
    BilledOperation, BillingQuantities, CallOutcome, Charged, PricedCost, UsageEntry, UsageStatus,
)
from agent_host.contracts.types.memory_arch import (
    CompactionDecision, CompactionOutcome, Dependency, DependencyKind, DependencyManifest,
    EffectIntent, EffectState, EvidenceKind, KnowledgeRecord, ModelConfig, Procedure,
    ProcedureState, Provenance, RecordKind, RecordState, RunIdentity, SemanticResult,
    TaskCheckpoint, TrustClass,
)

KEY = b"a" * 32
SECRET = b"the owner's quarterly numbers are 4,812,113"


@pytest.fixture
def store(tmp_path: Path) -> ArchStore:
    return ArchStore(tmp_path / "mem", key=KEY)


def test_files_are_private_and_payloads_encrypted_at_rest(store: ArchStore, tmp_path: Path):
    ref = store.put(scope="general", kind=EvidenceKind.TOOL_OUTPUT, data=SECRET)
    assert store.get(ref.evidence_id, scopes=("general",)) == SECRET
    folder = tmp_path / "mem"
    assert stat.S_IMODE(folder.stat().st_mode) == 0o700
    assert stat.S_IMODE((folder / "arch.db").stat().st_mode) == 0o600
    store.checkpoint_wal()
    raw = b"".join(p.read_bytes() for p in folder.iterdir() if p.is_file())
    assert SECRET not in raw and b"4,812,113" not in raw


def test_evidence_is_content_addressed_within_a_scope_only(store: ArchStore):
    a = store.put(scope="general", kind=EvidenceKind.TOOL_OUTPUT, data=b"same")
    b = store.put(scope="general", kind=EvidenceKind.TOOL_OUTPUT, data=b"same")
    c = store.put(scope="project:alpha", kind=EvidenceKind.TOOL_OUTPUT, data=b"same")
    assert a.evidence_id == b.evidence_id
    assert c.evidence_id != a.evidence_id          # no cross-scope dedup (no existence leak)
    assert a.content_hash == c.content_hash
    assert store.get(c.evidence_id, scopes=("general",)) is None
    assert store.get(c.evidence_id, scopes=("project:alpha", "general")) == b"same"


def test_forget_removes_the_payload_and_a_reput_restores_it(store: ArchStore):
    ref = store.put(scope="general", kind=EvidenceKind.USER_MESSAGE, data=b"hello")
    assert store.forget(ref.evidence_id) is True
    assert store.get(ref.evidence_id, scopes=("general",)) is None
    assert store.forget(ref.evidence_id) is False
    again = store.put(scope="general", kind=EvidenceKind.USER_MESSAGE, data=b"hello")
    assert again.evidence_id == ref.evidence_id
    assert store.get(ref.evidence_id, scopes=("general",)) == b"hello"


def test_a_ciphertext_moved_to_another_row_fails_closed(store: ArchStore, tmp_path: Path):
    a = store.put(scope="general", kind=EvidenceKind.TOOL_OUTPUT, data=b"alpha")
    b = store.put(scope="general", kind=EvidenceKind.TOOL_OUTPUT, data=b"bravo")
    with sqlite3.connect(tmp_path / "mem" / "arch.db") as conn:
        payload = conn.execute("SELECT payload FROM evidence WHERE evidence_id=?",
                               (a.evidence_id,)).fetchone()[0]
        conn.execute("UPDATE evidence SET payload=? WHERE evidence_id=?", (payload, b.evidence_id))
    assert store.get(b.evidence_id, scopes=("general",)) is None   # AAD binds row identity


def test_forget_scope_removes_only_that_scope(store: ArchStore):
    keep = store.put(scope="general", kind=EvidenceKind.ARTIFACT, data=b"k")
    gone = store.put(scope="project:beta", kind=EvidenceKind.ARTIFACT, data=b"g")
    assert store.forget_scope("project:beta") == 1
    assert store.get(gone.evidence_id, scopes=("project:beta",)) is None
    assert store.get(keep.evidence_id, scopes=("general",)) == b"k"


def _checkpoint(version: int = 0, step: int = 1) -> TaskCheckpoint:
    return TaskCheckpoint(identity=RunIdentity("owner", "general", "run-" + "a" * 32,
                                               state_version=version),
                          scope="general", label="Step 1", step=step, created_ms=5,
                          last_event_seq=3, attempts=2, session_id="s1")


def test_checkpoint_commits_are_compare_and_swap(store: ArchStore):
    run_id = "run-" + "a" * 32
    assert store.commit(_checkpoint(step=1), expected_version=0) == 1
    assert store.commit(_checkpoint(step=2), expected_version=1) == 2
    with pytest.raises(StaleVersionError):
        store.commit(_checkpoint(step=9), expected_version=1)   # a stale writer loses
    latest = store.latest(run_id)
    assert latest is not None and latest.step == 2 and latest.identity.state_version == 2
    assert latest.attempts == 2 and latest.session_id == "s1"


def test_run_status_and_events_are_never_duplicated(store: ArchStore):
    run_id = "run-" + "b" * 32
    store.set_status(run_id, "working")
    assert store.runs_with_status("working") == [run_id]
    assert store.record_event(run_id, 1, "step", 10, "sha256:x") is True
    assert store.record_event(run_id, 1, "step", 10, "sha256:x") is False
    assert store.record_event(run_id, 2, "step", 11, "sha256:y") is True
    assert store.last_event_seq(run_id) == 2
    store.set_status(run_id, "finished")
    assert store.runs_with_status("working") == []


def test_effect_intents_upsert_by_id(store: ArchStore):
    run_id = "run-" + "c" * 32
    intent = EffectIntent(effect_id="e1", tool="files", action="apply", args_digest="sha256:z",
                          state=EffectState.INTENDED, intent_revision=0, created_ms=1)
    store.record_effect(run_id, intent)
    store.record_effect(run_id, EffectIntent(**{**intent.__dict__, "state": EffectState.COMMITTED,
                                                "receipt_ref": "ev1"}))
    [only] = store.effects(run_id)
    assert only.state == EffectState.COMMITTED and only.receipt_ref == "ev1"


def _entry(call_id: str, status: UsageStatus, total: str, day: str = "2026-10-27",
           run_id: str | None = None) -> UsageEntry:
    return UsageEntry(call_id=call_id, provider="gemini", model="gemini-2.5-flash",
                      operation=BilledOperation.CHAT, outcome=CallOutcome.COMPLETED,
                      charged=Charged.YES, status=status, at_ms=1, local_day=day,
                      quantities=BillingQuantities(ordinary_input=10, output=5),
                      cost=PricedCost(Decimal(total), status, "v1"), run_id=run_id,
                      raw_envelope={"prompt_token_count": 10})


def test_usage_ingest_is_idempotent_and_upgrades_only_to_more_complete(store: ArchStore):
    assert store.ingest(_entry("c1", UsageStatus.UNKNOWN, "0")) is True
    assert store.ingest(_entry("c1", UsageStatus.UNKNOWN, "0")) is False      # duplicate event
    assert store.ingest(_entry("c1", UsageStatus.ACTUAL, "0.5")) is True       # reconciliation
    assert store.ingest(_entry("c1", UsageStatus.ESTIMATE, "9")) is False      # never downgraded
    [row] = store.entries(local_day="2026-10-27")
    assert row.status == UsageStatus.ACTUAL and row.cost.total == Decimal("0.5")
    store.ingest(_entry("c2", UsageStatus.ACTUAL, "1", day="2026-10-28", run_id="run-1"))
    assert store.days() == ["2026-10-27", "2026-10-28"]
    assert [e.call_id for e in store.entries(run_id="run-1")] == ["c2"]


def _record(record_id: str, scope: str, kind: RecordKind = RecordKind.PROJECT_FACT,
            trust: TrustClass = TrustClass.OWNER_STATED) -> KnowledgeRecord:
    return KnowledgeRecord(record_id=record_id, kind=kind, scope=scope, payload_schema_version=1,
                           payload_ref="", provenance=Provenance("owner"), trust=trust,
                           version=1, created_ms=1, updated_ms=1, subject_key="fact:deadline")


def test_knowledge_records_filter_by_scope_before_returning(store: ArchStore):
    store.put_record(_record("k1", "general"), b"general payload")
    store.put_record(_record("k2", "project:alpha"), b"alpha payload")
    store.put_record(_record("k3", "project:beta"), b"beta payload")
    seen = {r.record_id for r in store.list_records(scopes=("project:alpha", "general"))}
    assert seen == {"k1", "k2"}
    assert store.get_record("k3", scopes=("project:alpha", "general")) is None
    record, payload = store.get_record("k2", scopes=("project:alpha",)) or (None, None)
    assert payload == b"alpha payload"
    store.delete_payload("k2")
    record, payload = store.get_record("k2", scopes=("project:alpha",)) or (None, None)
    assert record is not None and payload is None
    assert [r.record_id for r in store.list_records(scopes=("general",),
                                                    subject_key="fact:deadline")] == ["k1"]


def test_record_update_keeps_one_row_and_new_state(store: ArchStore):
    original = _record("k1", "general")
    store.put_record(original, b"v1")
    store.update_record(KnowledgeRecord(**{**original.__dict__, "state": RecordState.SUPERSEDED,
                                           "superseded_by": "k9"}))
    [only] = store.list_records(scopes=("general",))
    assert only.state == RecordState.SUPERSEDED and only.superseded_by == "k9"
    assert store.get_record("k1", scopes=("general",))[1] == b"v1"   # payload kept


def test_dependency_reverse_lookup(store: ArchStore):
    dep = Dependency(DependencyKind.MEMBERSHIP, "group:invoices", "v3")
    store.set_dependencies("semantic_result", "r1", [dep])
    store.set_dependencies("semantic_result", "r2", [
        Dependency(DependencyKind.POSITIVE, "source:a", "h1"), dep])
    owners = sorted(owner for _, owner, _ in store.dependents_of("group:invoices"))
    assert owners == ["r1", "r2"]
    store.drop_owner("semantic_result", "r1")
    assert [o for _, o, _ in store.dependents_of("group:invoices")] == ["r2"]
    assert len(store.dependencies_of("semantic_result", "r2")) == 2


def test_semantic_results_by_contract_and_scope(store: ArchStore):
    result = SemanticResult(result_id="r1", operation="classify", operation_version="1",
                            model=ModelConfig("gemini", "gemini-2.5-flash"),
                            input_hashes=("h1",), context_hash="tax1", scope="project:alpha",
                            group_key="rows", dependencies=DependencyManifest(complete=True),
                            result_ref="", created_ms=1)
    store.put_result(result, "contract-1", b'{"label":"travel"}')
    assert store.find_by_contract("contract-1", scopes=("general",)) == []
    [(found, payload)] = store.find_by_contract("contract-1", scopes=("project:alpha", "general"))
    assert found.result_id == "r1" and payload == b'{"label":"travel"}'


def test_procedures_keep_every_version(store: ArchStore):
    for version, state in ((1, ProcedureState.RETIRED), (2, ProcedureState.ACTIVE)):
        store.put_procedure(Procedure(procedure_id="p1", version=version, family="monthly",
                                      title="Monthly report", input_schema="{}",
                                      output_schema="{}", graph_json="[]", scope="general",
                                      state=state, created_ms=version))
    assert store.procedure("p1").version == 2
    assert store.procedure("p1", 1).state == ProcedureState.RETIRED
    assert [p.version for p in store.procedures(scopes=("general",), states=("ACTIVE",))] == [2]


def test_compaction_log_round_trip(store: ArchStore):
    decision = CompactionDecision(outcome=CompactionOutcome.KEEP, reason="warm prefix",
                                  trigger=None, cost_before_usd="0.1", cost_after_usd="0.1",
                                  assumptions=("a",), uncertainty="low")
    store.log_compaction("run-1", decision, 5)
    assert store.compactions("run-1") == [decision]


def test_reopening_keeps_data_and_schema_version(tmp_path: Path):
    first = ArchStore(tmp_path / "mem", key=KEY)
    ref = first.put(scope="general", kind=EvidenceKind.RECEIPT, data=b"r")
    first.close()
    second = ArchStore(tmp_path / "mem", key=KEY)
    assert second.get(ref.evidence_id, scopes=("general",)) == b"r"
    assert second.schema_version() == ArchStore.SCHEMA_VERSION


def test_a_wrong_key_reads_nothing(tmp_path: Path):
    first = ArchStore(tmp_path / "mem", key=KEY)
    ref = first.put(scope="general", kind=EvidenceKind.RECEIPT, data=b"r")
    first.close()
    other = ArchStore(tmp_path / "mem", key=b"b" * 32)
    assert other.get(ref.evidence_id, scopes=("general",)) is None


def test_unknown_scope_strings_are_refused(store: ArchStore):
    with pytest.raises(ValueError):
        store.put(scope="project:", kind=EvidenceKind.RECEIPT, data=b"x")
    with pytest.raises(ValueError):
        store.put(scope="../etc", kind=EvidenceKind.RECEIPT, data=b"x")
