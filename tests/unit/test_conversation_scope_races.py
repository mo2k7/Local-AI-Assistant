"""Retention changes during embedding I/O must invalidate stale recall snapshots."""

from __future__ import annotations

import base64
from collections.abc import Callable

import pytest

from agent_host.memory.manager import MemoryManager
from agent_host.memory.types import MemoryKind, MemoryMode


class _CallbackEmbeddings:
    model_name = "scope-race-test-model"

    def __init__(self) -> None:
        self.on_query: Callable[[], None] | None = None
        self.callback_calls = 0

    def embed(self, _text: str, *, task_type: str = "RETRIEVAL_DOCUMENT") -> tuple[float, ...]:
        if task_type == "RETRIEVAL_QUERY" and self.on_query is not None:
            callback, self.on_query = self.on_query, None
            self.callback_calls += 1
            callback()
        return (0.1,) * 8


def _save_fact(manager: MemoryManager, service: _CallbackEmbeddings, session_id: str, text: str):
    return manager.store.upsert_semantic_memory(
        session_id,
        kind=MemoryKind.TASK_STATE,
        fact_key="cedar_launch_day",
        content=text,
        confidence=0.9,
        source_message_id="",
        trust_flags=(),
        policy_flags=(),
        embedding_service=service,
    )


@pytest.fixture
def recall_case(tmp_path, monkeypatch):
    monkeypatch.setenv(
        "AI_AGENT_MEMORY_MASTER_KEY_B64", base64.b64encode(b"r" * 32).decode("ascii")
    )
    manager = MemoryManager(tmp_path / "memory")
    service = _CallbackEmbeddings()
    manager.set_embedding_service(service)
    source = manager.create_session(memory_mode=MemoryMode.ON)
    target = manager.create_session(memory_mode=MemoryMode.ON)
    record = _save_fact(
        manager, service, source.session_id, "Cedar Lantern launches Thursday."
    )
    # A passing race test must remove a fact that was actually retrievable.
    baseline = manager.prepare_prompt_context(
        session_id=target.session_id,
        prompt="What did we decide about Cedar Lantern?",
        memory_mode=MemoryMode.ON,
    )
    assert "Thursday" in baseline.augmented_prompt
    return manager, service, source, target, record


def _retrieve(manager: MemoryManager, target_id: str):
    return manager.prepare_prompt_context(
        session_id=target_id,
        prompt="What did we decide about Cedar Lantern?",
        memory_mode=MemoryMode.ON,
    )


@pytest.mark.parametrize("tightened_mode", [MemoryMode.OFF, MemoryMode.EPHEMERAL])
def test_target_tightening_during_query_embedding_discards_cross_chat_context(
    recall_case, tightened_mode
):
    manager, service, _source, target, _record = recall_case
    service.on_query = lambda: manager.set_session_mode(
        target.session_id, memory_mode=tightened_mode
    )

    prepared = _retrieve(manager, target.session_id)

    assert service.callback_calls == 1
    assert manager.get_session(target.session_id).memory_mode == tightened_mode
    assert prepared.context_bundle.semantic_hits == ()
    assert "Thursday" not in prepared.augmented_prompt


@pytest.mark.parametrize("tightened_mode", [MemoryMode.OFF, MemoryMode.EPHEMERAL])
def test_source_tightening_during_query_embedding_discards_its_snapshot(
    recall_case, tightened_mode
):
    manager, service, source, target, record = recall_case
    service.on_query = lambda: manager.set_session_mode(
        source.session_id, memory_mode=tightened_mode
    )

    prepared = _retrieve(manager, target.session_id)

    assert service.callback_calls == 1
    assert manager.get_session(source.session_id).memory_mode == tightened_mode
    assert all(hit.memory_id != record.memory_id for hit in prepared.context_bundle.semantic_hits)
    assert "Thursday" not in prepared.augmented_prompt


def test_forgetting_source_memory_during_query_embedding_discards_its_snapshot(recall_case):
    manager, service, source, target, record = recall_case
    service.on_query = lambda: manager.delete_memory(source.session_id, record.memory_id)

    prepared = _retrieve(manager, target.session_id)

    assert service.callback_calls == 1
    assert manager.list_memories(source.session_id) == []
    assert prepared.context_bundle.semantic_hits == ()
    assert "Thursday" not in prepared.augmented_prompt


def test_deleting_source_conversation_during_query_embedding_discards_its_snapshot(recall_case):
    manager, service, source, target, _record = recall_case
    service.on_query = lambda: manager.delete_session(source.session_id)

    prepared = _retrieve(manager, target.session_id)

    assert service.callback_calls == 1
    assert manager.get_session(source.session_id) is None
    assert prepared.context_bundle.semantic_hits == ()
    assert "Thursday" not in prepared.augmented_prompt


def test_editing_source_memory_during_query_embedding_never_returns_superseded_text(recall_case):
    manager, service, source, target, record = recall_case
    service.on_query = lambda: _save_fact(
        manager, service, source.session_id, "Cedar Lantern launches Friday."
    )

    prepared = _retrieve(manager, target.session_id)

    assert service.callback_calls == 1
    saved = manager.store.load_records_by_ids([record.memory_id])
    assert len(saved) == 1 and "Friday" in saved[0].content
    assert "Thursday" not in prepared.augmented_prompt
    assert all("Thursday" not in hit.content for hit in prepared.context_bundle.semantic_hits)


def test_candidate_retrieval_reads_each_external_source_mode_once(recall_case, monkeypatch):
    manager, service, source, target, _record = recall_case
    for session, count in ((source, 7), (target, 3)):
        for index in range(count):
            manager.store.upsert_semantic_memory(
                session.session_id, kind=MemoryKind.TASK_STATE,
                fact_key=f"cedar_cache_fact_{index}", content=f"Cedar Lantern fact {index}",
                confidence=0.9, source_message_id="", trust_flags=(), policy_flags=(),
                embedding_service=service,
            )
    original = manager.store.get_session
    lookups: dict[str, int] = {}

    def counted(session_id):
        lookups[session_id] = lookups.get(session_id, 0) + 1
        return original(session_id)

    monkeypatch.setattr(manager.store, "get_session", counted)
    hits = manager._retrieve_semantic_hits(session_id=target.session_id, query="Cedar Lantern")

    assert hits
    # This is only the candidate phase; prepare_prompt_context must separately
    # revalidate source privacy after the embedding call (covered by race tests).
    assert lookups.get(source.session_id, 0) == 1
    # Projects (Session 4): the caller's memory scope comes from its signed row, read exactly
    # once per candidate phase (an unsigned read could be widened by a database edit).
    assert lookups.get(target.session_id, 0) == 1


def test_a_conversation_deleted_between_reading_its_records_and_its_key_drops_them(
        recall_case, monkeypatch):
    """Regression (Session 6): a delete on another worker thread landing between
    ``load_records_by_ids`` reading a session's rows and fetching its key raised
    ``Unknown session`` out of the prompt's memory recall. Its records are gone instead."""
    manager, _service, source, target, record = recall_case
    store = manager.store
    original = store._session_box
    deleted = []

    def delete_first(session_id: str):
        if session_id == source.session_id and not deleted:
            deleted.append(session_id)
            manager.delete_session(session_id)
        return original(session_id)

    monkeypatch.setattr(store, "_session_box", delete_first)
    assert store.load_records_by_ids([record.memory_id]) == []
    assert deleted == [source.session_id]


def test_a_key_failure_of_a_live_conversation_still_raises(recall_case, monkeypatch):
    from agent_host.memory.store import MemoryStoreError

    manager, _service, _source, _target, record = recall_case

    def broken(_session_id: str):
        raise MemoryStoreError("Cannot decrypt session key — master key may have changed")

    monkeypatch.setattr(manager.store, "_session_box", broken)
    with pytest.raises(MemoryStoreError):
        manager.store.load_records_by_ids([record.memory_id])
