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
