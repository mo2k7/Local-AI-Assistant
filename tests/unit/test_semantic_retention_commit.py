"""A revoked request cannot commit semantic memory after document embedding."""

from collections.abc import Callable
import threading

import pytest

from agent_host.memory.keychain import KeyMaterial
from agent_host.memory.manager import MemoryManager
from agent_host.memory.types import MemoryMode


class _DocumentEmbeddings:
    model_name = "retention-commit-fixture"

    def __init__(self, callback: Callable[[], None] | None = None):
        self.callback = callback
        self.document_calls = 0

    def embed(self, _text, *, task_type="RETRIEVAL_DOCUMENT"):
        if task_type == "RETRIEVAL_DOCUMENT":
            self.document_calls += 1
            callback, self.callback = self.callback, None
            if callback is not None:
                callback()
        return (0.1,) * 8


@pytest.fixture
def manager(tmp_path, monkeypatch):
    monkeypatch.setattr("agent_host.memory.manager.get_or_create_master_key",
                        lambda: KeyMaterial(b"s" * 32))
    return MemoryManager(tmp_path / "memory")


def _turn(manager):
    session_id = manager.create_session(memory_mode=MemoryMode.ON).session_id
    request_id = "document-embedding-turn"
    lease = manager.begin_request(session_id=session_id, memory_mode=MemoryMode.ON,
                                  request_id=request_id)
    kwargs = dict(session_id=session_id, memory_mode=MemoryMode.ON, request_id=request_id,
                  request_retention=lease, user_prompt="Report Cedar Lantern validation.",
                  assistant_response="Cedar Lantern validation has 14 passing tests.",
                  model_name="fixture-model")
    return session_id, request_id, kwargs


def _revoke(manager, session_id, request_id, reason):
    if reason == "off_on":
        manager.set_session_mode(session_id, memory_mode=MemoryMode.OFF)
        manager.set_session_mode(session_id, memory_mode=MemoryMode.ON)
    else:
        manager.record_progress(session_id=session_id, memory_mode=MemoryMode.ON,
                                request_id=request_id, event_id="request_closed", content="")


def _assert_no_semantic_commit(manager, session_id):
    assert manager.get_session(session_id).memory_mode == MemoryMode.ON
    messages = manager.store.list_messages(session_id)
    assert [(message.role, message.content) for message in messages] == [
        ("user", "Report Cedar Lantern validation."),
        ("assistant", "Cedar Lantern validation has 14 passing tests."),
    ], "Transcript saved before revocation must remain intact"
    with manager.store._db_connection() as conn:
        for table in ("semantic_memories", "semantic_index"):
            assert conn.execute(f"SELECT COUNT(*) FROM {table} WHERE session_id = ?",
                                (session_id,)).fetchone()[0] == 0


@pytest.mark.parametrize("reason", ["off_on", "closed"])
def test_revocation_during_document_embedding_prevents_semantic_commit(manager, reason):
    session_id, request_id, kwargs = _turn(manager)
    service = _DocumentEmbeddings(lambda: _revoke(manager, session_id, request_id, reason))
    manager.set_embedding_service(service)

    manager.record_interaction(**kwargs)

    assert service.document_calls == 1
    _assert_no_semantic_commit(manager, session_id)


@pytest.mark.parametrize("reason", ["off_on", "closed"])
def test_document_embedding_does_not_block_owner_retention_changes(manager, reason):
    session_id, request_id, kwargs = _turn(manager)
    finished = threading.Event()
    completed_during_embedding = []
    errors = []
    workers = []

    def owner_change():
        try:
            _revoke(manager, session_id, request_id, reason)
        except BaseException as exc:
            errors.append(exc)
        finally:
            finished.set()

    def embed_callback():
        worker = threading.Thread(target=owner_change)
        workers.append(worker)
        worker.start()
        completed_during_embedding.append(finished.wait(2))

    manager.set_embedding_service(_DocumentEmbeddings(embed_callback))
    try:
        manager.record_interaction(**kwargs)
    finally:
        for worker in workers:
            worker.join(5)
            assert not worker.is_alive()

    assert errors == []
    assert completed_during_embedding == [True], "Embedding must not hold the retention lock"
    _assert_no_semantic_commit(manager, session_id)


def test_unrevoked_request_keeps_cross_conversation_semantic_memory(manager):
    source_id, _request_id, kwargs = _turn(manager)
    service = _DocumentEmbeddings()
    manager.set_embedding_service(service)
    manager.record_interaction(**kwargs)

    assert service.document_calls >= 1
    assert manager.list_memories(source_id)
    target = manager.create_session(memory_mode=MemoryMode.ON)
    recalled = manager.prepare_prompt_context(session_id=target.session_id,
                                              memory_mode=MemoryMode.ON,
                                              prompt="What was Cedar Lantern validation?")
    assert "14 passing tests" in recalled.augmented_prompt
