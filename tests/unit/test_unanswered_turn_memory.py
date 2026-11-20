"""A failed or stopped turn is kept for the owner, but its reply is never remembered.

Owner decision, 2026-10-27: memory extraction skips the host note of a failed turn and the partial
answer of a stopped one (what the owner himself said in that turn still counts), the recovery
backfill never turns them into an outcome memory, and the model's later context shows a marker.
"""

from __future__ import annotations

import base64

import pytest

from agent_host.memory.manager import MemoryManager
from agent_host.memory.types import MemoryMode

FACT = "Remember that my name is Sam and I prefer dark mode for every app."
NOTE = "Couldn't answer: the model service returned an error."
PARTIAL = "Dark mode is set for Mail and Notes; next I was going to change Safari"


class _Embeddings:
    def __init__(self) -> None:
        self.up = True

    def embed(self, *_args, **_kwargs):
        if not self.up:
            raise RuntimeError("Embedding API call failed.")
        return tuple([0.1] * 8)

    def embed_batch(self, texts, **_kwargs):
        return [self.embed(text) for text in texts]


@pytest.fixture
def manager(tmp_path, monkeypatch):
    monkeypatch.setenv("AI_AGENT_MEMORY_MASTER_KEY_B64", base64.b64encode(b"u" * 32).decode())
    manager = MemoryManager(tmp_path / "memory")
    manager.embeddings = _Embeddings()
    manager.set_embedding_service(manager.embeddings)
    return manager


def _record(manager, session, reply, outcome, request_id):
    manager.record_interaction(session_id=session.session_id, memory_mode=session.memory_mode,
                               user_prompt=FACT, assistant_response=reply, model_name="test",
                               request_id=request_id, outcome=outcome)


def _keys(manager, session):
    return {row["fact_key"]: row["content"] for row in manager.list_memories(session.session_id)}


@pytest.mark.parametrize("outcome,reply", [("failed", NOTE), ("stopped", PARTIAL)])
def test_an_unanswered_reply_is_never_remembered_but_the_owners_words_are(
    manager, outcome, reply,
) -> None:
    answered = manager.create_session(memory_mode=MemoryMode.ON)
    _record(manager, answered, "Got it, Sam: dark mode everywhere.", "answered", "req-a")
    unanswered = manager.create_session(memory_mode=MemoryMode.ON)
    _record(manager, unanswered, reply, outcome, "req-u")

    from_owner = {key for key in _keys(manager, answered) if not key.startswith("conversation_")}
    kept = _keys(manager, unanswered)
    assert from_owner, "the fixture's statement must yield the owner's own memories"
    assert set(kept) == from_owner
    assert not any(reply in content for content in kept.values())
    # The turn itself is in his history, marked.
    rows = manager.list_session_messages_page(unanswered.session_id, direction="latest")["messages"]
    assert [(row["role"], row["content"], row.get("outcome")) for row in rows] == [
        ("user", FACT, outcome), ("assistant", reply, outcome)]


def test_the_recovery_backfill_never_remembers_an_unanswered_turn(manager) -> None:
    session = manager.create_session(memory_mode=MemoryMode.ON)
    manager.embeddings.up = False  # nothing indexed at save time: the backfill's case
    _record(manager, session, NOTE, "failed", "req-1")
    manager.embeddings.up = True

    manager._backfill_conversation_memories()
    manager._backfill_conversation_memories()

    assert not any(key.startswith("conversation_") for key in _keys(manager, session))


@pytest.mark.parametrize("outcome,marker", [
    ("failed", "[This request ended with an error before an answer.]"),
    ("stopped", "[The owner stopped this answer before it finished.]"),
])
def test_later_context_shows_the_marker_in_place_of_the_reply(manager, outcome, marker) -> None:
    session = manager.create_session(memory_mode=MemoryMode.ON)
    _record(manager, session, PARTIAL, outcome, "req-1")

    context = manager.prepare_prompt_context(session_id=session.session_id,
                                             memory_mode=MemoryMode.ON, prompt="Try again")
    assert dict(context.context_bundle.recent_turns) == {"user": FACT, "assistant": marker}
    assert PARTIAL not in context.augmented_prompt


def test_a_memory_off_chat_keeps_an_unanswered_turn_once_with_its_marker(manager) -> None:
    session = manager.create_session(memory_mode=MemoryMode.OFF)
    for _ in range(2):  # the failure path and a later save of the same request
        _record(manager, session, NOTE, "failed", "req-1")

    context = manager.prepare_prompt_context(session_id=session.session_id,
                                             memory_mode=MemoryMode.OFF, prompt="Try again")
    assert context.context_bundle.recent_turns == (
        ("user", FACT), ("assistant", "[This request ended with an error before an answer.]"))
    assert manager.list_session_messages(session.session_id) == []


def test_an_unknown_outcome_is_refused(manager) -> None:
    session = manager.create_session(memory_mode=MemoryMode.ON)
    with pytest.raises(ValueError, match="Unknown turn outcome"):
        _record(manager, session, NOTE, "skipped", "req-1")
    assert manager.list_session_messages(session.session_id) == []
