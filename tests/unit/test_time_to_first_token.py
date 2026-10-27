"""Time to first token: nothing slow between the owner pressing Send and the model request.

Session 6, goal 5. These pin infrastructure overhead only (fake model, no network)."""
from __future__ import annotations

import threading
import time
from types import SimpleNamespace

from agent_host.gemini_client import GeminiClient


def _model(name: str) -> SimpleNamespace:
    return SimpleNamespace(name=f"models/{name}", display_name=name, description="",
                           supported_actions=["generateContent"], input_token_limit=1_000_000,
                           output_token_limit=65_536)


class _Catalog:
    """A provider model list that takes as long as the test says (a slow ``GET /models``)."""

    def __init__(self) -> None:
        self.calls = 0
        self.gate = threading.Event()
        self.gate.set()
        self.names = ["gemini-3-flash-preview", "gemini-3-pro-preview"]

    def list(self, **_kwargs):
        self.calls += 1
        self.gate.wait(5)
        return [_model(name) for name in self.names]


def _client(catalog: _Catalog) -> GeminiClient:
    client = GeminiClient.__new__(GeminiClient)
    client.model_name = ""
    client._cached_models = []
    client._cached_models_expires_at = 0.0
    client._client = SimpleNamespace(models=catalog)
    return client


def test_an_expired_model_catalog_never_blocks_a_prompt():
    catalog = _Catalog()
    client = _client(catalog)
    assert client.resolve_text_model("gemini-3-flash-preview") == "gemini-3-flash-preview"
    assert catalog.calls == 1  # startup validation fetched the list once

    client._cached_models_expires_at = 0.0  # ten minutes later: the cache is stale
    catalog.gate.clear()  # and the provider is slow today
    started = time.perf_counter()
    for _ in range(5):
        assert client.resolve_text_model("gemini-3-flash-preview") == "gemini-3-flash-preview"
    elapsed = time.perf_counter() - started
    assert elapsed < 0.05, f"a stale catalog blocked the request path for {elapsed:.3f}s"

    # One refresh runs off the request path; it updates the cache when the provider answers.
    deadline = time.monotonic() + 2
    while catalog.calls < 2 and time.monotonic() < deadline:
        time.sleep(0.005)
    assert catalog.calls == 2, "exactly one background refresh for the stale cache"
    catalog.names.append("gemini-3.5-flash")
    catalog.gate.set()
    deadline = time.monotonic() + 2
    while client._cached_models_expires_at < time.time() and time.monotonic() < deadline:
        time.sleep(0.005)
    assert "gemini-3.5-flash" in {m["name"] for m in client.list_models()}
    assert catalog.calls == 2


def test_a_cold_catalog_is_fetched_once_on_the_spot():
    """With no list at all (first start) the model must be validated before the request."""
    catalog = _Catalog()
    client = _client(catalog)
    names = {m["name"] for m in client.list_models()}
    assert names == {"gemini-3-flash-preview", "gemini-3-pro-preview"}
    assert catalog.calls == 1
    client.list_models()
    assert catalog.calls == 1, "a fresh catalog is served from the cache"


class _SlowEmbedHTTP:
    """``models.embed_content`` with network latency; deterministic vectors per text."""

    def __init__(self, latency: float) -> None:
        self.latency = latency
        self.calls: list[tuple[str, tuple[str, ...]]] = []
        self.lock = threading.Lock()

    def embed_content(self, *, model, contents, config):
        with self.lock:
            self.calls.append((config["task_type"], tuple(contents)))
        time.sleep(self.latency)
        def vector(text: str) -> list[float]:
            seed = sum(ord(c) for c in text) % 97 + 1
            return [((seed * (i + 3)) % 11) / 10.0 + 0.05 for i in range(768)]
        return SimpleNamespace(embeddings=[SimpleNamespace(values=vector(t)) for t in contents])


def _memory(tmp_path, monkeypatch, http):
    import base64

    from agent_host.memory.embeddings import EmbeddingService
    from agent_host.memory.manager import MemoryManager

    monkeypatch.setenv("AI_AGENT_MEMORY_MASTER_KEY_B64", base64.b64encode(b"t" * 32).decode())
    manager = MemoryManager(tmp_path / "memory")
    manager.set_embedding_service(EmbeddingService(SimpleNamespace(models=http)))
    return manager


def test_memory_context_overlaps_the_query_embedding_with_the_backfill(tmp_path, monkeypatch):
    """The owner's log: two embedding round trips back to back (~0.75 s) before the model
    request. The query's embedding now overlaps the backfill batch: one round trip, and the
    ranking reads the same vector (no third call)."""
    from agent_host.memory.types import MemoryMode

    latency = 0.3
    http = _SlowEmbedHTTP(latency)
    manager = _memory(tmp_path, monkeypatch, http)
    session_id = manager.create_session().session_id
    for request, text, answer in (("r1", "Plan the Lisbon trip", "Booked flights for May"),):
        manager.store.append_message(session_id, role="user", content=text, meta={"request_id": request})
        manager.store.append_message(session_id, role="assistant", content=answer,
                                     meta={"request_id": request})

    started = time.perf_counter()
    prepared = manager.prepare_prompt_context(session_id=session_id, prompt="When do we fly to Lisbon?",
                                              memory_mode=MemoryMode.ON)
    elapsed = time.perf_counter() - started

    kinds = [kind for kind, _ in http.calls]
    assert sorted(kinds) == ["RETRIEVAL_DOCUMENT", "RETRIEVAL_QUERY"], http.calls
    assert elapsed < 2 * latency * 0.85, f"embeddings ran one after the other ({elapsed:.3f}s)"
    assert any("Lisbon" in hit.content for hit in prepared.context_bundle.semantic_hits)


def test_a_stalled_query_embedding_never_holds_the_send(tmp_path, monkeypatch):
    """An embedding service that hangs costs the prompt its semantic recall (as an outage
    already does), never the send: retrieval gives up within its budget."""
    from agent_host.memory import manager as manager_module
    from agent_host.memory.types import MemoryMode

    http = _SlowEmbedHTTP(0.0)
    manager = _memory(tmp_path, monkeypatch, http)
    session_id = manager.create_session().session_id
    manager.store.append_message(session_id, role="user", content="Plan the Lisbon trip",
                                 meta={"request_id": "r1"})
    manager.store.append_message(session_id, role="assistant", content="Booked flights for May",
                                 meta={"request_id": "r1"})
    manager.prepare_prompt_context(session_id=session_id, prompt="warm up", memory_mode=MemoryMode.ON)
    http.latency = 5.0  # the service now hangs
    monkeypatch.setattr(manager_module, "QUERY_EMBEDDING_BUDGET_S", 0.2)
    started = time.perf_counter()
    prepared = manager.prepare_prompt_context(session_id=session_id, prompt="When do we fly?",
                                              memory_mode=MemoryMode.ON)
    elapsed = time.perf_counter() - started
    assert elapsed < 1.0, f"retrieval held the send for {elapsed:.3f}s"
    assert prepared.context_bundle.semantic_hits == ()
    assert prepared.context_bundle.recent_turns, "recent conversation is never dropped"
