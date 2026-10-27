"""ADR-0006: embedding generations. A memory embedded by another generation is never compared
with today's vectors and never re-embedded on the prompt path: it is lexical-only for that
prompt and re-embedded by a bounded background pass, once. When embeddings are down or slow,
recall still works lexically, after the same scope and governance filters. The real
MemoryManager and store."""

from __future__ import annotations

import base64
from types import SimpleNamespace

import pytest

from agent_host.memory.embeddings import EmbeddingService
from agent_host.memory.generations import rebuild_stale_vectors
from agent_host.memory.manager import MemoryManager
from agent_host.memory.types import MemoryMode


class _Embed:
    def __init__(self) -> None:
        self.texts: list[str] = []
        self.down = False

    def embed_content(self, *, model, contents, config):
        if self.down:
            raise ConnectionError("embeddings are down")
        self.texts += list(contents)
        return SimpleNamespace(embeddings=[SimpleNamespace(values=[0.5] * 768) for _ in contents])


@pytest.fixture
def world(tmp_path, monkeypatch):
    monkeypatch.setenv("AI_AGENT_MEMORY_MASTER_KEY_B64", base64.b64encode(b"g" * 32).decode())
    manager = MemoryManager(tmp_path / "memory")
    embed = _Embed()
    manager.set_embedding_service(EmbeddingService(SimpleNamespace(models=embed)))
    session = manager.create_session(title="Trips").session_id
    for line in ("I prefer metric units for every trip plan.",
                 "My passport number is in the travel folder, renewed in March.",
                 "I always fly with Lufthansa when I can."):
        manager.record_interaction(session_id=session, memory_mode=MemoryMode.ON,
                                   user_prompt=line, assistant_response="Noted.", model_name="m")
    rows = manager.store.semantic_index_candidates(limit=50)
    assert len(rows) >= 3
    return manager, embed, session, [row["memory_id"] for row in rows]


def _age(manager, ids, label="text-embedding-004"):
    for memory_id in ids:                         # as if embedded by an older generation
        manager.store.replace_semantic_vector(memory_id, vector=(0.1,) * 768, model=label)


def test_another_generations_rows_are_lexical_only_and_never_embedded_on_the_prompt_path(world):
    manager, embed, session, ids = world
    _age(manager, ids)
    embed.texts.clear()
    hits = manager._retrieve_semantic_hits(session_id=session, query="metric units for trips")
    assert all(text == "metric units for trips" for text in embed.texts)   # only the query
    assert any("metric units" in hit.content for hit in hits)              # found lexically


def test_the_background_pass_reembeds_stale_rows_in_bounded_batches_once(world):
    manager, embed, _session, ids = world
    _age(manager, ids)
    embed.texts.clear()
    done = []
    while (count := rebuild_stale_vectors(manager, max_rows=2)):
        done.append(count)
    assert done and all(count <= 2 for count in done) and sum(done) == len(ids)
    sent = list(embed.texts)
    assert rebuild_stale_vectors(manager, max_rows=2) == 0                  # nothing twice
    assert embed.texts == sent
    rows = manager.store.semantic_index_candidates(limit=50)
    assert {row["embedding_model"] for row in rows} == {"gemini-embedding-001"}


def test_a_secret_looking_memory_is_never_sent_again_and_doesnt_block_the_pass(world):
    manager, embed, session, ids = world
    manager.record_interaction(session_id=session, memory_mode=MemoryMode.ON,
                               user_prompt="My API key is sk-live-4f9a8b7c6d5e4f3a2b1c0d9e8f7a6b5c",
                               assistant_response="Noted.", model_name="m")
    every = [row["memory_id"] for row in manager.store.semantic_index_candidates(limit=50)]
    _age(manager, every)
    embed.texts.clear()
    while rebuild_stale_vectors(manager, max_rows=1):
        pass
    assert not any("sk-live" in text for text in embed.texts)
    assert manager.store.stale_semantic_ids(model="gemini-embedding-001", limit=50) == []


def test_with_embeddings_down_recall_still_works_lexically_after_the_same_filters(world):
    manager, embed, session, ids = world
    embed.down = True
    manager._embedding_service._cache.clear()
    hits = manager._retrieve_semantic_hits(session_id=session, query="Lufthansa flights")
    assert hits and "Lufthansa" in hits[0].content                         # ranked by words
    assert manager._retrieve_semantic_hits(session_id=session, query="zebra quantum") == []
    lufthansa = next(h.memory_id for h in hits if "Lufthansa" in h.content)
    manager.set_recall_governor(lambda _scope, _session: frozenset({lufthansa}))
    again = manager._retrieve_semantic_hits(session_id=session, query="Lufthansa flights")
    assert lufthansa not in {h.memory_id for h in again}                   # forgotten stays out


def test_the_background_pass_runs_off_the_loop_and_stops_with_the_services(world):
    import asyncio

    from agent_host.composition import MemoryArchServices, _wire_reembedding

    manager, embed, _session, ids = world
    _age(manager, ids)

    async def scenario():
        services = MemoryArchServices(store=None, gemini_client=None)
        _wire_reembedding(services, manager, batch=2, busy_s=0.01, idle_s=0.01)
        for _ in range(200):
            if not manager.store.stale_semantic_ids(model="gemini-embedding-001", limit=5):
                break
            await asyncio.sleep(0.02)
        await services.stop()
        return services.reembed

    assert asyncio.run(scenario()) is None
    assert manager.store.stale_semantic_ids(model="gemini-embedding-001", limit=5) == []


def test_the_pass_never_sends_a_forgotten_memory_or_one_whose_chat_turned_memory_off(world):
    """The same gates recall applies before anything leaves the Mac (security review)."""
    manager, embed, session, ids = world
    other = manager.create_session(title="Private").session_id
    manager.record_interaction(session_id=other, memory_mode=MemoryMode.ON,
                               user_prompt="I keep my diary notes in the blue notebook.",
                               assistant_response="Noted.", model_name="m")
    manager.set_session_mode(other, memory_mode=MemoryMode.OFF)
    every = [row["memory_id"] for row in manager.store.semantic_index_candidates(limit=50)]
    _age(manager, every)
    forgotten = next(r.memory_id for r in manager.store.load_records_by_ids(ids)
                     if "Lufthansa" in r.content)
    manager.set_recall_governor(lambda _scope, _session: frozenset({forgotten}))
    manager._embedding_service._cache.clear()            # every send is a real request
    embed.texts.clear()
    while rebuild_stale_vectors(manager, max_rows=2):
        pass
    assert not any("Lufthansa" in t or "diary" in t for t in embed.texts)
    assert any("metric units" in t for t in embed.texts)                   # the rest re-embedded
    assert manager.store.stale_semantic_ids(model="gemini-embedding-001", limit=50) == []


def test_if_governance_cant_be_read_nothing_is_sent(world):
    manager, embed, _session, ids = world
    _age(manager, ids)

    def broken(_scope, _session):
        raise RuntimeError("knowledge store unavailable")

    manager.set_recall_governor(broken)
    embed.texts.clear()
    assert rebuild_stale_vectors(manager, max_rows=10) == 0
    assert embed.texts == [] and manager.store.stale_semantic_ids(
        model="gemini-embedding-001", limit=50)                             # still stale: later
