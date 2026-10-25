"""Recovery must eventually visit retained history without inventing turn pairs."""

import base64

import pytest

from agent_host.memory.manager import MemoryManager
from agent_host.memory.types import MemoryMode


class _Embeddings:
    model_name = "recovery-test-model"

    def embed(self, *_args, **_kwargs):
        return (0.1,) * 8


@pytest.fixture
def manager(tmp_path, monkeypatch):
    monkeypatch.setenv("AI_AGENT_MEMORY_MASTER_KEY_B64", base64.b64encode(b"r" * 32).decode())
    result = MemoryManager(tmp_path / "memory")
    result.set_embedding_service(_Embeddings())
    return result


def _message(manager, session_id, role, content, request_id=None):
    return manager.store.append_message(
        session_id,
        role=role,
        content=content,
        meta={"request_id": request_id} if request_id is not None else {},
    )


def test_recovery_eventually_visits_old_conversations_and_old_turns(manager):
    expected = []
    for session_number in range(10):
        session_id = manager.create_session().session_id
        for turn in range(6):
            user = _message(manager, session_id, "user", f"Discuss project {session_number} step {turn}")
            _message(manager, session_id, "assistant", f"Project {session_number} step {turn} considered")
            expected.append((session_id, f"conversation_{user.message_id}"))

    for _ in range(80):
        manager._backfill_conversation_memories()

    missing = [(sid, key) for sid, key in expected if not manager.store.has_semantic_fact(sid, key)]
    assert not missing, "Recovery must advance beyond the newest sessions and newest four messages"


def test_recovery_pairs_interleaved_requests_by_request_id(manager):
    session_id = manager.create_session().session_id
    first = _message(manager, session_id, "user", "Describe the cobalt launch", "cobalt")
    second = _message(manager, session_id, "user", "Describe the amber launch", "amber")
    _message(manager, session_id, "assistant", "Cobalt launch is Thursday", "cobalt")
    _message(manager, session_id, "assistant", "Amber launch is Monday", "amber")

    for _ in range(8):
        manager._backfill_conversation_memories()

    facts = {record.fact_key: record for record in manager.store.list_session_memories(session_id)}
    cobalt = facts[f"conversation_{first.message_id}"].content
    amber = facts[f"conversation_{second.message_id}"].content
    assert "Thursday" in cobalt and "Monday" not in cobalt
    assert "Monday" in amber and "Thursday" not in amber


def test_recovery_does_not_pair_tagged_request_with_unrelated_legacy_answer(manager):
    session_id = manager.create_session().session_id
    user = _message(manager, session_id, "user", "Describe the cobalt launch", "cobalt")
    _message(manager, session_id, "assistant", "Unrelated legacy reply")

    manager._backfill_conversation_memories()

    assert not manager.store.has_semantic_fact(session_id, f"conversation_{user.message_id}")


def test_recovery_leaves_current_conversation_only_history_unindexed(manager):
    session_id = manager.create_session(memory_mode=MemoryMode.EPHEMERAL).session_id
    user = _message(manager, session_id, "user", "Describe the cobalt launch")
    _message(manager, session_id, "assistant", "Cobalt launch is Thursday")

    manager._backfill_conversation_memories()

    assert not manager.store.has_semantic_fact(session_id, f"conversation_{user.message_id}")


def test_recovery_batches_embedding_requests_before_index_writes(manager):
    class BatchingEmbeddings:
        model_name = "batch-test"
        def __init__(self):
            self.cache = {}
            self.batches = 0
            self.single_misses = 0
        def embed_batch(self, texts, **kwargs):
            self.batches += 1
            for text in texts:
                self.cache[text] = (0.1,) * 8
            return [self.cache[text] for text in texts]
        def embed(self, text, **kwargs):
            if text not in self.cache:
                self.single_misses += 1
            return self.cache.get(text, (0.1,) * 8)
    service = BatchingEmbeddings()
    manager.set_embedding_service(service)
    sid = manager.create_session().session_id
    for index in range(4):
        _message(manager, sid, "user", f"Discuss cedar topic {index}")
        _message(manager, sid, "assistant", f"Cedar topic {index} reviewed")
    manager._backfill_conversation_memories()
    assert service.batches == 1
    assert service.single_misses == 0
    assert len(manager.store.list_session_memories(sid)) == 4
