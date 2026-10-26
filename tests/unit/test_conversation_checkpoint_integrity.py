"""Checkpoint retries and metadata must preserve authenticated evidence."""

import json
import uuid

import pytest

from agent_host.memory.store import MemoryStore, MemoryStoreError
from agent_host.memory.types import MemoryMode


@pytest.fixture
def checkpoint_store(tmp_path):
    store = MemoryStore(root_dir=tmp_path / "memory", master_key=b"c" * 32)
    session = store.create_session(title="Checkpoint integrity", memory_mode=MemoryMode.ON)
    return store, session.session_id


def test_progress_rejects_conflicting_retry_and_preserves_original(checkpoint_store):
    store, sid = checkpoint_store
    store.append_progress(sid, request_id="one", event_id="tool:1", content="Action failed")
    with pytest.raises(MemoryStoreError, match="different content"):
        store.append_progress(sid, request_id="one", event_id="tool:1", content="Action succeeded")
    assert store.list_progress(sid)[0]["content"] == "Action failed"
    store.append_progress(sid, request_id="one", event_id="tool:1", content="Action failed")
    assert len(store.list_progress(sid)) == 1


@pytest.mark.parametrize("column,value", [("request_id", "other"), ("event_id", "complete")])
def test_progress_rejects_modified_identity(checkpoint_store, column, value):
    store, sid = checkpoint_store
    store.append_progress(sid, request_id="one", event_id="request", content="Do the task")
    with store._db_connection() as conn:
        conn.execute(f"UPDATE conversation_progress SET {column} = ?", (value,))
    with pytest.raises(MemoryStoreError):
        store.list_progress(sid)


def test_completion_rejects_relabelled_request_even_with_recomputed_key(checkpoint_store):
    store, sid = checkpoint_store
    store.append_progress(sid, request_id="one", event_id="request", content="Do the task")
    forged_key = str(uuid.uuid5(uuid.NAMESPACE_URL, json.dumps(
        [sid, "one", "complete"], separators=(",", ":"),
    )))
    with store._db_connection() as conn:
        conn.execute("UPDATE conversation_progress SET event_id = 'complete', event_key = ?",
                     (forged_key,))
    with pytest.raises(MemoryStoreError):
        store.has_completed_request(sid, "one")


def test_completion_rejects_corrupt_ciphertext(checkpoint_store):
    store, sid = checkpoint_store
    store.append_progress(sid, request_id="one", event_id="complete", content="Final reply saved")
    assert store.has_completed_request(sid, "one")
    with store._db_connection() as conn:
        conn.execute("UPDATE conversation_progress SET content_enc = 'corrupt'")
    with pytest.raises(MemoryStoreError):
        store.has_completed_request(sid, "one")


def test_progress_survives_restart_and_retries_after_key_cache_miss(checkpoint_store):
    store, sid = checkpoint_store
    store.append_progress(sid, request_id="one", event_id="request", content="Original request")
    message = store.append_message(sid, role="user", content="Original request", message_key="one")
    restarted = MemoryStore(root_dir=store.root_dir, master_key=b"c" * 32)
    retried = restarted.append_message(sid, role="user", content="Original request", message_key="one")
    assert retried.message_id == message.message_id
    assert restarted.list_progress(sid)[0]["content"] == "Original request"


class _EmbeddingStub:
    def embed(self, *args, **kwargs):
        return (0.1,) * 8


def _auto_index(store, sid, service):
    from agent_host.memory.types import MemoryKind

    return store.upsert_semantic_memory(
        sid, kind=MemoryKind.TASK_STATE, fact_key="conversation_fact", content="Saved result",
        confidence=0.6, source_message_id="source", trust_flags=(), policy_flags=(),
        embedding_service=service, require_cross_session_enabled=True,
    )


def test_automatic_index_does_not_dispatch_after_cross_chat_disabled(checkpoint_store):
    store, sid = checkpoint_store
    store.set_session_mode(sid, MemoryMode.EPHEMERAL)

    class NoDispatch:
        def embed(self, *args, **kwargs):
            pytest.fail("Private conversation must not be sent for automatic cross-chat indexing")

    with pytest.raises(MemoryStoreError):
        _auto_index(store, sid, NoDispatch())
    assert store.semantic_index_candidates() == []


def test_automatic_index_rechecks_mode_after_embedding(checkpoint_store):
    store, sid = checkpoint_store

    class DisablesDuringEmbedding(_EmbeddingStub):
        def embed(self, *args, **kwargs):
            store.set_session_mode(sid, MemoryMode.OFF)
            return super().embed(*args, **kwargs)

    with pytest.raises(MemoryStoreError):
        _auto_index(store, sid, DisablesDuringEmbedding())
    assert store.semantic_index_candidates() == []
    with store._db_connection() as conn:
        assert conn.execute("SELECT count(*) FROM semantic_memories").fetchone()[0] == 0


def test_automatic_index_never_resurrects_forget_during_embedding(checkpoint_store):
    store, sid = checkpoint_store
    memory = _auto_index(store, sid, _EmbeddingStub())

    class ForgetsDuringEmbedding(_EmbeddingStub):
        def embed(self, *args, **kwargs):
            store.delete_memory(sid, memory.memory_id)
            return super().embed(*args, **kwargs)

    with pytest.raises(MemoryStoreError):
        _auto_index(store, sid, ForgetsDuringEmbedding())
    assert store.semantic_index_candidates() == []
    with store._db_connection() as conn:
        row = conn.execute("SELECT is_deleted FROM semantic_memories").fetchone()
        assert row["is_deleted"] == 1
    with pytest.raises(MemoryStoreError):
        _auto_index(store, sid, _EmbeddingStub())


def _legacy_pair(store, sid, label):
    user = store.append_message(sid, role="user", content=f"Request {label}")
    assistant = store.append_message(sid, role="assistant", content=f"Answer {label}")
    return user, assistant


def test_recovery_queue_reaches_old_conversations_and_old_turns(checkpoint_store):
    store, sid = checkpoint_store
    original = _legacy_pair(store, sid, "original")
    for index in range(4):
        _legacy_pair(store, sid, f"later {index}")
    for index in range(10):
        newer = store.create_session(title=f"Newer {index}", memory_mode=MemoryMode.ON)
        _legacy_pair(store, newer.session_id, f"newer {index}")
    pairs = store.list_conversation_recovery_pairs(limit=3)
    assert len(pairs) == 3
    assert pairs[0][0] == sid
    assert pairs[0][1].message_id == original[0].message_id
    assert pairs[0][2].message_id == original[1].message_id
    seen = set()
    while pairs:
        for session_id, user, _ in pairs:
            assert user.message_id not in seen
            seen.add(user.message_id)
            store.record_recovery_processed(session_id, user.message_id)
        pairs = store.list_conversation_recovery_pairs(limit=3)
    assert len(seen) == 15


def test_recovery_pairs_interleaved_tagged_messages_by_request_identity(checkpoint_store):
    store, sid = checkpoint_store
    first = store.append_message(sid, role="user", content="First", meta={"request_id": "first"})
    second = store.append_message(sid, role="user", content="Second", meta={"request_id": "second"})
    second_answer = store.append_message(sid, role="assistant", content="Second answer",
                                         meta={"request_id": "second"})
    first_answer = store.append_message(sid, role="assistant", content="First answer",
                                        meta={"request_id": "first"})
    pairs = store.list_conversation_recovery_pairs()
    assert {(u.message_id, a.message_id) for _, u, a in pairs} == {
        (first.message_id, first_answer.message_id),
        (second.message_id, second_answer.message_id),
    }


def test_recovery_excludes_ambiguous_legacy_pairs(checkpoint_store):
    store, sid = checkpoint_store
    for role, content in [("user", "First"), ("user", "Second"),
                          ("assistant", "Maybe first"), ("assistant", "Maybe second")]:
        store.append_message(sid, role=role, content=content)
    assert store.list_conversation_recovery_pairs() == []


def test_recovery_excludes_forgotten_and_private_conversations(checkpoint_store):
    from agent_host.memory.types import MemoryKind

    store, sid = checkpoint_store
    user, assistant = _legacy_pair(store, sid, "forgotten")
    memory = store.upsert_semantic_memory(
        sid, kind=MemoryKind.TASK_STATE, fact_key=f"conversation_{user.message_id}",
        content="Forgotten result", confidence=0.6, source_message_id=assistant.message_id,
        trust_flags=(), policy_flags=(), embedding_service=_EmbeddingStub(),
    )
    store.delete_memory(sid, memory.memory_id)
    private = store.create_session(title="Private", memory_mode=MemoryMode.EPHEMERAL)
    _legacy_pair(store, private.session_id, "private")
    assert store.list_conversation_recovery_pairs() == []


def test_recovery_markers_do_not_touch_session_or_displace_visible_progress(checkpoint_store):
    store, sid = checkpoint_store
    store.append_progress(sid, request_id="task", event_id="tool:1", content="Visible action")
    original = store.get_session(sid)
    for index in range(4):
        store.record_recovery_processed(sid, str(index))
    current = store.get_session(sid)
    assert current.last_activity == original.last_activity
    assert current.store_version == original.store_version
    assert store.list_progress(sid, limit=1) == [
        {"request_id": "task", "event_id": "tool:1", "content": "Visible action"},
    ]


@pytest.mark.parametrize("same_source", [True, False])
def test_concurrent_automatic_indexing_keeps_one_logical_fact_identity(checkpoint_store, same_source):
    from concurrent.futures import ThreadPoolExecutor
    from threading import Barrier
    from agent_host.memory.types import MemoryKind

    store, sid = checkpoint_store
    both_embedding = Barrier(2)

    class ConcurrentEmbedding(_EmbeddingStub):
        def embed(self, *args, **kwargs):
            both_embedding.wait(timeout=5)
            return super().embed(*args, **kwargs)

    def index(number):
        return store.upsert_semantic_memory(
            sid, kind=MemoryKind.TASK_STATE, fact_key="conversation_fact", content="Saved result",
            confidence=0.6, source_message_id="source" if same_source else f"source-{number}",
            trust_flags=(), policy_flags=(), embedding_service=ConcurrentEmbedding(),
            require_cross_session_enabled=True,
        )

    with ThreadPoolExecutor(max_workers=2) as executor:
        jobs = [executor.submit(index, number) for number in range(2)]
        results = [job.result(timeout=10) for job in jobs]

    assert results[0].memory_id == results[1].memory_id
    assert len(store.list_session_memories(sid)) == 1
    assert len(store.semantic_index_candidates()) == 1
    assert store.delete_memory(sid, results[0].memory_id)
    assert store.list_session_memories(sid) == []
    assert store.semantic_index_candidates() == []


def test_automatic_retry_preserves_owner_edit_during_embedding(checkpoint_store):
    from agent_host.memory.types import MemoryKind

    store, sid = checkpoint_store
    original = _auto_index(store, sid, _EmbeddingStub())

    class OwnerEditsDuringEmbedding(_EmbeddingStub):
        def embed(self, *args, **kwargs):
            store.upsert_semantic_memory(
                sid, kind=MemoryKind.TASK_STATE, fact_key="conversation_fact",
                content="Owner corrected this result", confidence=0.9, source_message_id="source",
                trust_flags=("owner_corrected",), policy_flags=(),
                embedding_service=_EmbeddingStub(),
            )
            return super().embed(*args, **kwargs)

    result = _auto_index(store, sid, OwnerEditsDuringEmbedding())
    assert result.memory_id == original.memory_id
    assert result.content == "Owner corrected this result"
    assert result.trust_flags == ("owner_corrected",)
    assert store.load_records_by_ids([result.memory_id]) == [result]
