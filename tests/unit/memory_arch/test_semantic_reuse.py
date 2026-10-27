"""Validated semantic reuse and invalidation (spec §14; test matrix §23E)."""

from __future__ import annotations

from pathlib import Path

import pytest

from agent_host.adapters.storage.arch_store import ArchStore
from agent_host.contracts.types.memory_arch import (
    Dependency, DependencyKind, ModelConfig, Provenance, RecordKind, TrustClass,
    ValidationStatus,
)
from agent_host.core.execution.dependencies import DependencyIndex
from agent_host.core.execution.semantic_results import (
    SemanticResultService, label_payload, payload_label,
)
from agent_host.core.knowledge.knowledge import KnowledgeService

MODEL = ModelConfig("gemini", "gemini-3.6-flash", reasoning="level:high",
                    model_version="gemini-3.6-flash-001")
TAXONOMY = "Label each expense: travel | meals | office"
FAMILY = "recurring_report"


@pytest.fixture
def env(tmp_path: Path):
    store = ArchStore(tmp_path / "mem", key=b"s" * 32)
    service = SemanticResultService(store, store, family_enabled=lambda f: f == FAMILY)
    index = DependencyIndex(store, {"result": service.invalidate_result})
    return service, index, store


def contract(service, value="Uber to airport", *, model=MODEL, context=TAXONOMY,
             scope="project:books", version="1", **kw):
    return service.contract(operation="classify_expense", operation_version=version,
                            model=model, inputs=[value], context=context, scope=scope, **kw)


def seed(service, **kw):
    c = contract(service, **kw)
    service.record(c, label_payload("travel"), family=FAMILY, validated=True)
    return c


def test_valid_reuse_returns_the_exact_validated_result(env):
    service, _, _ = env
    seed(service)
    payload, reason = service.lookup(contract(service), family=FAMILY)
    assert reason == "reused" and payload_label(payload) == "travel"
    assert service.stats.reused == 1


@pytest.mark.parametrize("change", [
    {"value": "Uber to the office"},                                     # changed input
    {"context": TAXONOMY + " | software"},                               # taxonomy change
    {"version": "2"},                                                    # tool/schema change
    {"model": ModelConfig("gemini", "gemini-3.6-flash", reasoning="level:high",
                          model_version="gemini-3.6-flash-002")},        # model alias drift
    {"model": ModelConfig("gemini", "gemini-3.6-flash", reasoning="level:low",
                          model_version="gemini-3.6-flash-001")},        # effort change
    {"scope": "project:other"},                                          # another scope
])
def test_any_change_in_the_contract_forces_recomputation(env, change):
    service, _, _ = env
    seed(service)
    payload, reason = service.lookup(contract(service, **change), family=FAMILY)
    assert payload is None and reason == "miss"


def test_independent_reconsideration_bypasses_reuse(env):
    service, _, _ = env
    seed(service)
    payload, reason = service.lookup(contract(service), family=FAMILY, independent=True)
    assert payload is None and reason == "independent_requested"


def test_reuse_is_off_for_task_families_without_evidence(env):
    service, _, _ = env
    seed(service)
    assert service.lookup(contract(service), family="novel_reasoning") == (None,
                                                                          "family_disabled")


def test_unvalidated_results_are_never_reused(env):
    service, _, _ = env
    c = contract(service)
    service.record(c, label_payload("meals"), family=FAMILY, validated=False)
    assert service.lookup(c, family=FAMILY) == (None, "miss")


def test_a_new_group_member_invalidates_a_group_result_and_an_absence_claim(env):
    service, index, store = env
    members = ["inv-1", "inv-2"]
    ranking = contract(service, value="rank vendors", group_members=members, group_id="q3")
    absence = contract(service, value="any invoice from Acme?", group_members=members,
                       group_id="q3", absence_claim=True)
    service.record(ranking, label_payload("Bolt first"), family=FAMILY, validated=True)
    service.record(absence, label_payload("no"), family=FAMILY, validated=True)
    grown = members + ["inv-3"]
    assert service.lookup(contract(service, value="rank vendors", group_members=grown,
                                   group_id="q3"), family=FAMILY)[1] == "miss"
    report = index.invalidate("group:q3")          # the corpus changed: both are invalid now
    assert report.count == 2
    assert service.lookup(absence, family=FAMILY) == (None, "miss")


def test_a_deleted_or_revoked_source_invalidates_what_it_supported(env):
    service, index, store = env
    c = contract(service, source_ids=["receipt-77"])
    result = service.record(c, label_payload("travel"), family=FAMILY, validated=True)
    assert index.invalidate("source:receipt-77").count == 1
    assert store.get_result(result.result_id).validation == ValidationStatus.INVALIDATED
    assert service.lookup(c, family=FAMILY) == (None, "miss")
    seed(service)
    assert index.invalidate("scope:project:books").count == 1     # access revoked


def test_partial_dependency_information_means_any_change_in_scope_invalidates(env, tmp_path):
    service, index, store = env
    c = contract(service, complete=False)
    service.record(c, label_payload("office"), family=FAMILY, validated=True)
    knowledge = KnowledgeService(store, store, invalidate=index.count)
    knowledge.remember(kind=RecordKind.PROJECT_FACT, scope="project:books",
                       text="Meals over $50 count as travel", trust=TrustClass.OWNER_STATED,
                       provenance=Provenance("owner"), subject_key="rule:meals")
    knowledge.remember(kind=RecordKind.PROJECT_FACT, scope="project:books",
                       text="Meals over $80 count as travel", trust=TrustClass.OWNER_STATED,
                       provenance=Provenance("owner"), subject_key="rule:meals")
    # Superseding a definition in the scope invalidated the result with unknown deps.
    assert service.lookup(c, family=FAMILY) == (None, "miss")


def test_cascades_are_transitive_and_visit_each_owner_once(env):
    service, index, store = env
    first = service.record(contract(service, value="a", version="9"), label_payload("x"),
                           family=FAMILY, validated=True)
    second = service.record(contract(service, value="b", version="8"), label_payload("y"),
                            family=FAMILY, validated=True)
    # "second" was derived from "first": it depends on it.
    store.set_dependencies("result", second.result_id, [
        *store.dependencies_of("result", second.result_id),
        Dependency(DependencyKind.POSITIVE, f"result:{first.result_id}", "*")])
    report = index.invalidate("operation:classify_expense")   # both depend on the operation
    assert report.count == 2 and len(set(report.invalidated)) == 2
    assert index.invalidate("operation:classify_expense").count == 0   # already invalid
