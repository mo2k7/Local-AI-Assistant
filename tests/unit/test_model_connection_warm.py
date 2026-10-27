"""Time to first token on the network: the provider connection is reused and pre-warmed.

Session 6, goal 5. The real google-genai SDK and its httpx client talk to a local mock of the
Gemini API that charges 150 ms for every new connection (the TCP + TLS handshake a far-away
server costs) and counts connections. A prompt sent after a pause must not pay it again.
"""
from __future__ import annotations

import json
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

import pytest

from agent_host.gemini_client import GeminiClient

HANDSHAKE_S = 0.15
MODEL = "gemini-3-flash-preview"


class _MockGemini(ThreadingHTTPServer):
    daemon_threads = True

    def __init__(self) -> None:
        super().__init__(("127.0.0.1", 0), _Handler)
        self.connections = 0
        self.lock = threading.Lock()

    @property
    def url(self) -> str:
        return f"http://127.0.0.1:{self.server_address[1]}"


class _Handler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"  # keep-alive, like the real API

    def setup(self) -> None:
        super().setup()
        with self.server.lock:  # type: ignore[attr-defined]
            self.server.connections += 1  # type: ignore[attr-defined]
        time.sleep(HANDSHAKE_S)  # a new connection costs a handshake

    def log_message(self, *_args) -> None:
        pass

    def _send(self, body: bytes, content_type: str) -> None:
        self.send_response(200)
        self.send_header("Content-Type", content_type)
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def do_GET(self) -> None:  # models.list
        self._send(json.dumps({"models": [{
            "name": f"models/{MODEL}", "displayName": "Gemini 3 Flash",
            "supportedActions": ["generateContent"], "inputTokenLimit": 1_000_000,
            "outputTokenLimit": 65_536}]}).encode(), "application/json")

    def do_POST(self) -> None:  # streamGenerateContent?alt=sse
        length = int(self.headers.get("Content-Length", "0"))
        self.rfile.read(length)
        chunks = [
            {"candidates": [{"content": {"role": "model", "parts": [{"text": "Hello"}]}}]},
            {"candidates": [{"content": {"role": "model", "parts": [{"text": " there."}]},
                             "finishReason": "STOP"}],
             "usageMetadata": {"promptTokenCount": 10, "candidatesTokenCount": 3}},
        ]
        body = b"".join(b"data: " + json.dumps(c).encode() + b"\r\n\r\n" for c in chunks)
        self._send(body, "text/event-stream")


@pytest.fixture
def mock():
    server = _MockGemini()
    thread = threading.Thread(target=server.serve_forever, daemon=True)
    thread.start()
    yield server
    server.shutdown()
    server.server_close()


def _client(mock: _MockGemini) -> GeminiClient:
    client = GeminiClient(api_key="test-key", model_name=MODEL, require_no_training=False,
                          base_url=mock.url)
    client.retry_delay = 0
    return client


def _first_token_seconds(client: GeminiClient) -> float:
    first: list[float] = []
    started = time.perf_counter()

    def on_chunk(kind: str, text: str) -> None:
        if kind == "answer" and not first:
            first.append(time.perf_counter() - started)

    tools = [{"name": "files", "parameters": {"type": "object", "properties": {}}}]
    result = client.send_prompt_with_tools("Say hello", tools, stream_callback=on_chunk)
    assert result["text"] == "Hello there."
    return first[0]


def test_a_prompt_after_a_pause_reuses_the_warm_connection(mock):
    client = _client(mock)
    cold = _first_token_seconds(client)
    assert cold >= HANDSHAKE_S, "the first prompt opens the connection"
    time.sleep(6)  # longer than httpx's default 5 s keep-alive
    warm = _first_token_seconds(client)
    print(f"TTFT network cold={cold * 1000:.1f}ms warm-after-6s={warm * 1000:.1f}ms "
          f"connections={mock.connections}")
    assert mock.connections == 1, "the pause closed the connection; the next prompt paid a handshake"
    assert warm < HANDSHAKE_S / 2


def test_warming_opens_the_connection_before_the_first_prompt(mock):
    client = _client(mock)
    assert client.warm_connection() is True
    assert mock.connections == 1
    assert client.warm_connection() is False, "warming is rate-limited"
    first = _first_token_seconds(client)
    print(f"TTFT network after warm first={first * 1000:.1f}ms")
    assert first < HANDSHAKE_S / 2, "the prompt waited on a handshake the warm-up already paid"
    assert mock.connections == 1


def test_warming_never_raises_when_the_provider_is_down():
    client = GeminiClient(api_key="test-key", model_name=MODEL, require_no_training=False,
                          base_url="http://127.0.0.1:9")  # nothing listens there
    assert client.warm_connection() is False


@pytest.mark.anyio
async def test_the_model_warm_rpc_warms_the_providers_connection(mock):
    """``model.warm`` (UI-only): the app sends it when the owner starts typing."""
    from types import SimpleNamespace

    from agent_host.composition import register_model_warm

    handlers, features, sent = {}, [], []
    server = SimpleNamespace(register_handler=lambda name, fn: handlers.__setitem__(name, fn),
                             advertise_feature=features.append)

    class _Client:
        async def send(self, data: bytes) -> None:
            sent.append(json.loads(data))

    client = _client(mock)
    register_model_warm(server, client)
    assert features == ["model.warm"]
    await handlers["model.warm"](SimpleNamespace(id="warm-1", params={}), _Client())
    assert json.loads(sent[-1]["result"]["content"]) == {"warmed": True}
    assert mock.connections == 1
    await handlers["model.warm"](SimpleNamespace(id="warm-2", params={}), _Client())
    assert json.loads(sent[-1]["result"]["content"]) == {"warmed": False}, "rate-limited"


def test_build_session6_wires_every_session6_rpc_in_one_call(tmp_path):
    """``main`` makes one call (``build_session6``): the usage meter, ``model.warm`` and
    ``prompt.prepare`` are all registered and advertised, and memory gets the speculative recall."""
    from types import SimpleNamespace

    from agent_host.composition import build_session6

    handlers, features, recalls = {}, [], []
    server = SimpleNamespace(register_handler=lambda name, fn: handlers.__setitem__(name, fn),
                             advertise_feature=features.append)
    memory = SimpleNamespace(set_speculative_recall=recalls.append)
    usage = build_session6(config=SimpleNamespace(memory_root=tmp_path / "memory"), server=server,
                           ipc_bridge=SimpleNamespace(), clock=SimpleNamespace(),
                           gemini_client=SimpleNamespace(), memory_manager=memory)
    assert {"usage.summary", "usage.chat", "model.warm", "prompt.prepare"} <= set(handlers)
    assert set(features) == {"usage.live", "model.warm", "prompt.prepare"}
    assert len(recalls) == 1
    assert usage.ledger._store._path == tmp_path / "usage" / "usage.json"
