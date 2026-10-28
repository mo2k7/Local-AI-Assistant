"""M3 (spec §5 L3, §9.2, §20; ADR-0012): L3 governs the existing long-term memory in the prompt
path. The real MemoryManager (Session 4's scopes, Session 6's recall), KnowledgeService and
arch.db; only the embedding HTTP call is a stand-in.

- What the owner forgot (or superseded, or a revoked scope) is never recalled, from the next
  prompt on (no cache delay).
- A past request is history: recalled as before (labelled as reported), never an owner
  preference or a task choice.
- Every existing memory gets a governance sidecar with exactly its recorded provenance,
  once (migration is idempotent), and new memories are adopted as they are saved.
"""

from __future__ import annotations

import base64
import threading
from types import SimpleNamespace

import pytest

from agent_host.adapters.storage.arch_store import ArchStore
from agent_host.contracts.types.memory_arch import RecordKind, TrustClass
from agent_host.core.knowledge.knowledge import LEGACY_PREFIX, KnowledgeService
from agent_host.memory.embeddings import EmbeddingService
from agent_host.memory.manager import MemoryManager
from agent_host.memory.types import MemoryMode

PREFERENCE = "I prefer metric units for every trip plan."
TASK = "Please organize my Downloads folder by file type."


class _Embed:
    def __init__(self) -> None:
        self.lock = threading.Lock()

    def embed_content(self, *, model, contents, config):
        return SimpleNamespace(embeddings=[SimpleNamespace(values=[0.5] * 768) for _ in contents])


@pytest.fixture
def world(tmp_path, monkeypatch):
    from agent_host.composition import govern_recall

    monkeypatch.setenv("AI_AGENT_MEMORY_MASTER_KEY_B64", base64.b64encode(b"g" * 32).decode())
    manager = MemoryManager(tmp_path / "memory")
    manager.set_embedding_service(EmbeddingService(SimpleNamespace(models=_Embed())))
    store = ArchStore(tmp_path / "arch", key=b"k" * 32)
    knowledge = KnowledgeService(store, store, legacy=manager)
    govern_recall(manager, knowledge)
    return manager, knowledge


def _recalled(manager: MemoryManager, session_id: str, prompt: str) -> str:
    text = manager.prepare_prompt_context(session_id=session_id, prompt=prompt,
                                          memory_mode=MemoryMode.ON).augmented_prompt
    if "[CROSS_SESSION_MEMORY]" not in text:
        return ""
    return text.split("[CROSS_SESSION_MEMORY]", 1)[1].split("[/CROSS_SESSION_MEMORY]", 1)[0]


def _say(manager: MemoryManager, session_id: str, prompt: str) -> None:
    manager.record_interaction(session_id=session_id, memory_mode=MemoryMode.ON,
                               user_prompt=prompt, assistant_response="Noted.", model_name="m")


def test_a_memory_the_owner_forgot_is_never_recalled_again(world):
    manager, knowledge = world
    earlier = manager.create_session(title="Trips").session_id
    _say(manager, earlier, PREFERENCE)
    chat = manager.create_session(title="Lisbon").session_id
    memory_id = next(m.memory_id for m in manager.store.list_session_memories(earlier)
                     if "metric" in m.content and m.kind.value == "preference")
    marker = f"memory={memory_id[:8]}"
    assert marker in _recalled(manager, chat, "Plan the trip in metric units")
    knowledge.forget(LEGACY_PREFIX + memory_id, scopes=("general",))
    # The very next prompt: that memory is gone (the exchange it came from is another memory;
    # offering to forget it too is the inspector's job, M10).
    assert marker not in _recalled(manager, chat, "Plan the trip in metric units")
    knowledge.undo_forget(LEGACY_PREFIX + memory_id, scopes=("general",))
    assert marker in _recalled(manager, chat, "Plan the trip in metric units")   # undo works


def test_a_past_request_is_history_never_a_preference(world):
    manager, knowledge = world
    first = manager.create_session(title="Cleanup").session_id
    _say(manager, first, TASK)
    other = manager.create_session(title="Something else").session_id
    assert "organize my Downloads" in _recalled(manager, other, "organize Downloads by type")
    kinds = {v.record.kind for v in knowledge.listing(scope="general")}
    assert RecordKind.OWNER_PREFERENCE not in kinds and RecordKind.TASK_CHOICE not in kinds


def test_every_existing_memory_is_adopted_once_with_its_recorded_provenance(tmp_path,
                                                                             monkeypatch):
    from agent_host.composition import adopt_legacy_memories

    monkeypatch.setenv("AI_AGENT_MEMORY_MASTER_KEY_B64", base64.b64encode(b"g" * 32).decode())
    manager = MemoryManager(tmp_path / "memory")      # memories made before Session 7
    manager.set_embedding_service(EmbeddingService(SimpleNamespace(models=_Embed())))
    session = manager.create_session(title="Trips").session_id
    _say(manager, session, PREFERENCE)
    _say(manager, session, TASK)
    legacy = manager.store.list_session_memories(session)
    assert legacy
    store = ArchStore(tmp_path / "arch", key=b"k" * 32)
    knowledge = KnowledgeService(store, store, legacy=manager)
    assert adopt_legacy_memories(manager, knowledge) == len(legacy)
    assert adopt_legacy_memories(manager, knowledge) == 0           # idempotent
    views = {v.record.record_id: v.record for v in knowledge.listing(scope="general")}
    for memory in legacy:
        record = views[LEGACY_PREFIX + memory.memory_id]
        assert record.provenance.session_id == session
        assert record.provenance.message_id == memory.source_message_id
        if memory.kind.value == "preference":
            assert record.kind == RecordKind.OWNER_PREFERENCE
            assert record.trust == TrustClass.OWNER_STATED          # "user_stated" in its flags
        if memory.kind.value == "task_state":
            assert record.kind == RecordKind.INFERRED_NOTE      # history, never a preference


def test_new_memories_are_adopted_as_they_are_saved(world):
    manager, knowledge = world
    session = manager.create_session(title="Trips").session_id
    _say(manager, session, PREFERENCE)
    adopted = {v.record.record_id for v in knowledge.listing(scope="general")}
    assert {LEGACY_PREFIX + m.memory_id
            for m in manager.store.list_session_memories(session)} <= adopted
