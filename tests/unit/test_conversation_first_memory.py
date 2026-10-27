"""Conversation-first retention, interruption and privacy regressions."""
import base64

import pytest

from agent_host.memory.manager import MemoryManager
from agent_host.memory.types import MemoryMode


@pytest.fixture
def manager(tmp_path, monkeypatch):
    monkeypatch.setenv("AI_AGENT_MEMORY_MASTER_KEY_B64", base64.b64encode(b"c" * 32).decode())
    return MemoryManager(tmp_path / "memory")


def test_interrupted_request_and_action_survive_restart(manager):
    session = manager.create_session()
    manager.record_progress(session_id=session.session_id, memory_mode=MemoryMode.ON,
                            request_id="one", event_id="request", content="Build the zebra inspector")
    manager.record_progress(session_id=session.session_id, memory_mode=MemoryMode.ON,
                            request_id="one", event_id="tool:1", content="shell failed: server blocked")
    restarted = MemoryManager(manager.root_dir)
    context = restarted.prepare_prompt_context(session_id=session.session_id,
                                              memory_mode=MemoryMode.ON, prompt="What happened?")
    assert "Build the zebra inspector" in context.augmented_prompt
    assert "server blocked" in context.augmented_prompt


def test_progress_retry_is_idempotent(manager):
    session = manager.create_session()
    for _ in range(2):
        manager.record_progress(session_id=session.session_id, memory_mode=MemoryMode.ON,
                                request_id="one", event_id="request", content="Unique request zebra")
    context = manager.prepare_prompt_context(session_id=session.session_id,
                                             memory_mode=MemoryMode.ON, prompt="Continue")
    assert context.augmented_prompt.count("Unique request zebra") == 1


def test_temporary_conversation_is_not_persisted(manager):
    session = manager.create_session(memory_mode=MemoryMode.OFF)
    manager.record_progress(session_id=session.session_id, memory_mode=MemoryMode.OFF,
                            request_id="one", event_id="request", content="Private zebra")
    manager.record_interaction(session_id=session.session_id, memory_mode=MemoryMode.OFF,
                               user_prompt="Private zebra", assistant_response="Acknowledged zebra",
                               model_name="test")
    assert manager.list_session_messages(session.session_id) == []
    restarted = MemoryManager(manager.root_dir)
    context = restarted.prepare_prompt_context(session_id=session.session_id,
                                               memory_mode=MemoryMode.OFF, prompt="Continue")
    assert "zebra" not in context.augmented_prompt


def test_conversation_only_recalls_older_turns_without_cross_chat(manager, monkeypatch):
    session = manager.create_session(memory_mode=MemoryMode.EPHEMERAL)
    for i in range(15):
        manager.record_interaction(session_id=session.session_id, memory_mode=MemoryMode.EPHEMERAL,
                                   user_prompt="Original zebra decision" if i == 0 else f"Message {i}",
                                   assistant_response=f"Answer {i}", model_name="test")
    monkeypatch.setattr(manager, "_retrieve_semantic_hits", lambda **kw: pytest.fail("Cross-chat recall"))
    restarted = MemoryManager(manager.root_dir)
    monkeypatch.setattr(restarted, "_retrieve_semantic_hits", lambda **kw: pytest.fail("Cross-chat recall"))
    context = restarted.prepare_prompt_context(session_id=session.session_id,
                                               memory_mode=MemoryMode.EPHEMERAL, prompt="Original zebra decision?")
    assert "Original zebra decision" in context.augmented_prompt


def test_final_reply_retry_does_not_duplicate_transcript(manager):
    session = manager.create_session()
    for _ in range(2):
        manager.record_interaction(
            session_id=session.session_id, memory_mode=MemoryMode.EPHEMERAL,
            user_prompt="Check zebra", assistant_response="Zebra checked", model_name="test",
            request_id="retry-one",
        )
    assert len(manager.list_session_messages(session.session_id)) == 2


def test_completed_work_is_available_to_other_conversations(manager):
    class Embeddings:
        def embed(self, *args, **kwargs):
            return (0.1,) * 8
    manager.set_embedding_service(Embeddings())
    source = manager.create_session()
    manager.record_interaction(
        session_id=source.session_id, memory_mode=MemoryMode.ON,
        user_prompt="Hello zebra", assistant_response="Zebra validation has 14 passing tests.",
        model_name="test", request_id="outcome",
    )
    target = manager.create_session()
    recalled = manager.prepare_prompt_context(
        session_id=target.session_id, memory_mode=MemoryMode.ON, prompt="Zebra validation?",
    )
    assert "14 passing tests" in recalled.augmented_prompt
    manager.set_session_mode(source.session_id, memory_mode=MemoryMode.EPHEMERAL)
    recalled = manager.prepare_prompt_context(
        session_id=target.session_id, memory_mode=MemoryMode.ON, prompt="Zebra validation?",
    )
    assert "14 passing tests" not in recalled.augmented_prompt


def test_deleted_memory_is_not_recreated_by_replayed_completion(manager):
    class Embeddings:
        def embed(self, *args, **kwargs):
            return (0.1,) * 8
    manager.set_embedding_service(Embeddings())
    session = manager.create_session()
    args = dict(session_id=session.session_id, memory_mode=MemoryMode.ON,
                user_prompt="Hello zebra", assistant_response="Zebra validated",
                model_name="test", request_id="finished")
    manager.record_interaction(**args)
    for item in manager.list_memories(session.session_id):
        manager.delete_memory(session.session_id, str(item["memory_id"]))
    manager.record_interaction(**args)
    assert manager.list_memories(session.session_id) == []


def test_temporary_mode_does_not_recall_existing_saved_conversation(manager):
    session = manager.create_session()
    manager.record_interaction(
        session_id=session.session_id, memory_mode=MemoryMode.EPHEMERAL,
        user_prompt="Private old zebra", assistant_response="Saved old zebra", model_name="test",
    )
    context = manager.prepare_prompt_context(
        session_id=session.session_id, memory_mode=MemoryMode.OFF, prompt="Hello",
    )
    assert "zebra" not in context.augmented_prompt


def test_turn_cannot_reenable_memory_after_owner_turns_it_off(manager):
    session = manager.create_session()
    manager.set_session_mode(session.session_id, memory_mode=MemoryMode.OFF)
    manager.record_progress(
        session_id=session.session_id, memory_mode=MemoryMode.ON, request_id="inflight",
        event_id="tool:1", content="zebra private result",
    )
    manager.record_interaction(
        session_id=session.session_id, memory_mode=MemoryMode.ON, request_id="inflight",
        user_prompt="zebra", assistant_response="zebra done", model_name="test",
    )
    assert manager.get_session(session.session_id).memory_mode == MemoryMode.OFF
    assert manager.store.list_progress(session.session_id) == []
    assert manager.list_session_messages(session.session_id) == []


def test_progress_is_encrypted_and_deleted_with_its_conversation(manager):
    session = manager.create_session()
    manager.record_progress(
        session_id=session.session_id, memory_mode=MemoryMode.ON, request_id="encrypted",
        event_id="request", content="Confidential Zebra Checkpoint Sentinel",
    )
    for path in manager.root_dir.rglob('*'):
        if path.is_file():
            assert b"Confidential Zebra Checkpoint Sentinel" not in path.read_bytes()
    manager.delete_session(session.session_id)
    with manager.store._db_connection() as conn:
        count = conn.execute(
            "SELECT COUNT(*) FROM conversation_progress WHERE session_id = ?",
            (session.session_id,),
        ).fetchone()[0]
    assert count == 0


def test_legacy_transcript_is_recalled_after_semantic_service_recovers(manager):
    source = manager.create_session()
    manager.record_interaction(
        session_id=source.session_id, memory_mode=MemoryMode.ON,
        user_prompt="Our codename is Cedar Lantern.",
        assistant_response="Cedar Lantern launches Thursday.", model_name="test",
    )
    class Embeddings:
        model_name = "current-test-model"
        def embed(self, *args, **kwargs):
            return (0.1,) * 8
    manager.set_embedding_service(Embeddings())
    target = manager.create_session()
    context = manager.prepare_prompt_context(
        session_id=target.session_id, memory_mode=MemoryMode.ON, prompt="Cedar Lantern launch day?",
    )
    assert "Thursday" in context.augmented_prompt


def test_embedding_model_change_reindexes_without_changing_memory_identity(manager):
    from agent_host.memory.generations import rebuild_stale_vectors

    class Embeddings:
        model_name = "old-model"
        def embed(self, *args, **kwargs):
            return (0.1,) * 8
        def embed_batch(self, texts, **kwargs):
            return [(0.1,) * 8 for _ in texts]
    service = Embeddings()
    manager.set_embedding_service(service)
    session = manager.create_session()
    manager.record_interaction(
        session_id=session.session_id, memory_mode=MemoryMode.ON, user_prompt="Hello zebra",
        assistant_response="Zebra checked", model_name="test",
    )
    before = {row["memory_id"] for row in manager.store.semantic_index_candidates()}
    service.model_name = "new-model"
    manager.prepare_prompt_context(session_id=session.session_id, memory_mode=MemoryMode.ON,
                                   prompt="Zebra?")
    rows = manager.store.semantic_index_candidates()
    # Session 7 (ADR-0006): the prompt path never re-embeds (old rows are lexical-only there);
    # the background pass re-indexes them, and a memory's identity never changes.
    assert {row["embedding_model"] for row in rows} == {"old-model"}
    while rebuild_stale_vectors(manager):
        pass
    rows = manager.store.semantic_index_candidates()
    assert {row["memory_id"] for row in rows} == before
    assert {row["embedding_model"] for row in rows} == {"new-model"}


def test_stale_prompt_cannot_reenable_retention(manager):
    session = manager.create_session()
    manager.record_interaction(session_id=session.session_id, memory_mode=MemoryMode.ON,
                               user_prompt="Secret prior conversation zebra",
                               assistant_response="Acknowledged", model_name="test")
    manager.set_session_mode(session.session_id, memory_mode=MemoryMode.OFF)
    context = manager.prepare_prompt_context(session_id=session.session_id,
                                               memory_mode=MemoryMode.ON, prompt="Continue")
    assert manager.get_session(session.session_id).memory_mode == MemoryMode.OFF
    assert "prior conversation zebra" not in context.augmented_prompt


def test_cross_chat_keeps_assistant_outcome_after_a_long_request(manager):
    class Embeddings:
        def embed(self, *args, **kwargs):
            return (0.1,) * 8
    manager.set_embedding_service(Embeddings())
    source = manager.create_session()
    manager.record_interaction(session_id=source.session_id, memory_mode=MemoryMode.ON,
                               user_prompt="Cedar Lantern requirements. " * 100,
                               assistant_response="Chosen filename: cedar-thursday.md; no file created.",
                               model_name="test")
    target = manager.create_session()
    context = manager.prepare_prompt_context(session_id=target.session_id,
                                               memory_mode=MemoryMode.ON, prompt="Cedar Lantern filename?")
    assert "cedar-thursday.md" in context.augmented_prompt
    assert "no file created" in context.augmented_prompt


def test_older_indexed_memory_is_not_hidden_by_newer_unrelated_rows(manager):
    import json
    session = manager.create_session()
    with manager.store._db_connection() as conn:
        rows = [(f"filler-{n}", session.session_id, "task_state", f"filler-{n}",
                 "[0.1]", json.dumps(["unrelated"]), 0.5, n + 2) for n in range(610)]
        rows.append(("old-relevant", session.session_id, "task_state", "old-relevant",
                     "[0.1]", json.dumps(["cedar", "lantern"]), 0.5, 1))
        conn.executemany("INSERT INTO semantic_index (memory_id,session_id,kind,fact_key,"
                         "vector_json,token_set_json,confidence,updated_at) VALUES (?,?,?,?,?,?,?,?)", rows)
    candidates = manager.store.semantic_index_candidates(limit=600, query_tokens=("cedar", "lantern"))
    assert candidates[0]["memory_id"] == "old-relevant"
    assert len(candidates) == 600



def test_original_request_survives_archive_scan_window(manager):
    session = manager.create_session(memory_mode=MemoryMode.EPHEMERAL)
    manager.store.append_message(session.session_id, role="user", content="Original mission: Zebra telescope")
    manager.store.append_message(session.session_id, role="assistant", content="I will inspect the telescope")
    # Populate a realistic long history directly in one encrypted transaction.
    import json
    import uuid
    box = manager.store._session_box(session.session_id)
    rows = []
    for index in range(2, 2004):
        mid = str(uuid.uuid4())
        rows.append((mid, session.session_id, index, "user" if index % 2 == 0 else "assistant",
                     box.encrypt_text(f"Filler discussion {index}", aad=mid.encode()),
                     float(index), 5, json.dumps({})))
    with manager.store._db_connection() as conn:
        conn.executemany("INSERT INTO messages (message_id,session_id,turn_index,role,content_enc,"
                         "created_at,token_estimate,meta_json) VALUES (?,?,?,?,?,?,?,?)", rows)
    prepared = manager.prepare_prompt_context(session_id=session.session_id,
                                               memory_mode=MemoryMode.EPHEMERAL,
                                               prompt="Did you finish the initial task?")
    assert "Original mission: Zebra telescope" in prepared.augmented_prompt


def test_enabling_retention_keeps_temporary_context_without_retroactive_save(manager):
    session = manager.create_session(memory_mode=MemoryMode.OFF)
    manager.record_interaction(session_id=session.session_id, memory_mode=MemoryMode.OFF,
                               user_prompt="Temporary cedar codename", assistant_response="Cedar is green",
                               model_name="test")
    manager.set_session_mode(session.session_id, memory_mode=MemoryMode.EPHEMERAL)
    context = manager.prepare_prompt_context(session_id=session.session_id,
                                               memory_mode=MemoryMode.EPHEMERAL, prompt="What did we discuss?")
    assert "Temporary cedar codename" in context.augmented_prompt
    assert manager.list_session_messages(session.session_id) == []
    restarted = MemoryManager(manager.root_dir)
    context = restarted.prepare_prompt_context(session_id=session.session_id,
                                               memory_mode=MemoryMode.EPHEMERAL, prompt="What did we discuss?")
    assert "Temporary cedar codename" not in context.augmented_prompt
