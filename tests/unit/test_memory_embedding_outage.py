"""An embedding outage must degrade semantic memory, never lose the answer.

Observed live: Google retired the embedding model (404), and
``record_interaction`` raised "Embedding service returned no vector" after
the model had already answered — the whole prompt failed and the user never
saw the response. Transcript persistence and the reply must survive; only
semantic indexing/retrieval is skipped while embeddings are unavailable.
"""

from __future__ import annotations

import base64

from agent_host.memory.manager import MemoryManager
from agent_host.memory.types import MemoryMode


class _FlakyEmbeddings:
    def __init__(self) -> None:
        self.up = True

    def embed(self, *_args, **_kwargs):
        if not self.up:
            raise RuntimeError("Embedding API call failed.")  # e.g. HTTP 404 model retired
        return tuple([0.1] * 8)

    def embed_batch(self, texts, **_kwargs):
        return [self.embed(t) for t in texts]


def _manager(tmp_path, monkeypatch) -> tuple[MemoryManager, _FlakyEmbeddings]:
    monkeypatch.setenv(
        "AI_AGENT_MEMORY_MASTER_KEY_B64", base64.b64encode(b"e" * 32).decode("ascii")
    )
    manager = MemoryManager(tmp_path / "memory")
    service = _FlakyEmbeddings()
    manager.set_embedding_service(service)
    return manager, service


_FACT_PROMPT = "Remember that my name is Sam and I prefer dark mode for every app."


def test_record_interaction_survives_embedding_outage(tmp_path, monkeypatch) -> None:
    manager, service = _manager(tmp_path, monkeypatch)
    session = manager.create_session(memory_mode=MemoryMode.ON)
    service.up = False

    manager.record_interaction(  # must not raise
        session_id=session.session_id,
        memory_mode=MemoryMode.ON,
        user_prompt=_FACT_PROMPT,
        assistant_response="Got it, Sam — dark mode noted.",
        model_name="gemini-test",
    )

    messages = manager.list_session_messages(session.session_id, limit=10)
    assert [m["role"] for m in messages] == ["user", "assistant"]


def test_prompt_context_survives_embedding_outage(tmp_path, monkeypatch) -> None:
    manager, service = _manager(tmp_path, monkeypatch)
    session = manager.create_session(memory_mode=MemoryMode.ON)
    manager.record_interaction(  # embeddings up: semantic memories get indexed
        session_id=session.session_id,
        memory_mode=MemoryMode.ON,
        user_prompt=_FACT_PROMPT,
        assistant_response="Got it, Sam — dark mode noted.",
        model_name="gemini-test",
    )
    service.up = False

    prepared = manager.prepare_prompt_context(  # must not raise
        session_id=session.session_id,
        prompt="what theme do I like?",
        memory_mode=MemoryMode.ON,
    )
    assert "what theme do I like?" in prepared.augmented_prompt
    assert prepared.context_bundle.semantic_hits == ()
