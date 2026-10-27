"""HTTP/2 to the model provider (Session 6, time to first token).

With the optional ``h2`` package installed, the provider client speaks HTTP/2, so concurrent
model calls (several chats answering at once) share one connection instead of each opening
its own TCP + TLS handshake. Without ``h2`` the same keep-alive pool speaks HTTP/1.1: a missing
optional package must never break a model call (httpx raises ImportError on ``http2=True``
without it).
"""
from __future__ import annotations

import importlib.util
import socket
import threading
from concurrent.futures import ThreadPoolExecutor

import httpx
import pytest

from agent_host import gemini_client
from agent_host.gemini_client import GeminiClient, http_client_args
from tests.unit.test_model_connection_warm import _MockGemini, _first_token_seconds


def test_http2_is_on_exactly_when_h2_can_be_imported(monkeypatch):
    real_find_spec = importlib.util.find_spec

    def find_spec(name, *args, **kwargs):
        if name == "h2":
            return installed
        return real_find_spec(name, *args, **kwargs)

    monkeypatch.setattr(gemini_client.importlib.util, "find_spec", find_spec)
    installed = None
    assert http_client_args(240.0)["http2"] is False
    installed = object()
    assert http_client_args(240.0)["http2"] is True
    limits = http_client_args(240.0)["limits"]
    assert limits.keepalive_expiry == 240.0 and limits.max_keepalive_connections == 32


def test_without_h2_a_model_call_speaks_http1_on_the_same_pool(monkeypatch):
    """The real SDK and httpx against a local HTTP/1.1 mock of the API, with ``h2`` hidden:
    the client builds (no ImportError) and a streamed prompt completes over HTTP/1.1."""
    monkeypatch.setattr(gemini_client, "http2_available", lambda: False)
    versions: list[str] = []
    mock = _MockGemini()
    thread = threading.Thread(target=mock.serve_forever, daemon=True)
    thread.start()
    try:
        client = GeminiClient(api_key="test-key", model_name="gemini-3-flash-preview",
                              require_no_training=False, base_url=mock.url)
        client.retry_delay = 0
        _first_token_seconds(client)
        _first_token_seconds(client)
        with httpx.Client(**http_client_args(240.0)) as raw:
            versions.append(raw.get(mock.url + "/v1beta/models").http_version)
    finally:
        mock.shutdown()
        mock.server_close()
    assert versions == ["HTTP/1.1"]
    assert mock.connections == 2, "the SDK's calls reused one connection; the raw client its own"


class _H2Server:
    """A minimal HTTP/2 server (prior knowledge, cleartext) that counts connections and
    streams, built on the ``h2`` package itself."""

    def __init__(self) -> None:
        from h2.config import H2Configuration
        from h2.connection import H2Connection
        from h2.events import RequestReceived

        self._config, self._connection, self._request = H2Configuration, H2Connection, RequestReceived
        self.sock = socket.socket()
        self.sock.bind(("127.0.0.1", 0))
        self.sock.listen()
        self.connections = 0
        self.streams = 0
        self.lock = threading.Lock()
        threading.Thread(target=self._accept, daemon=True).start()

    @property
    def url(self) -> str:
        return f"http://127.0.0.1:{self.sock.getsockname()[1]}"

    def _accept(self) -> None:
        while True:
            try:
                conn, _ = self.sock.accept()
            except OSError:
                return
            with self.lock:
                self.connections += 1
            threading.Thread(target=self._serve, args=(conn,), daemon=True).start()

    def _serve(self, conn: socket.socket) -> None:
        h2 = self._connection(config=self._config(client_side=False))
        h2.initiate_connection()
        conn.sendall(h2.data_to_send())
        with conn:
            while data := conn.recv(65535):
                for event in h2.receive_data(data):
                    if isinstance(event, self._request):
                        with self.lock:
                            self.streams += 1
                        body = b'{"ok": true}'
                        h2.send_headers(event.stream_id, [
                            (":status", "200"), ("content-type", "application/json"),
                            ("content-length", str(len(body)))])
                        h2.send_data(event.stream_id, body, end_stream=True)
                if out := h2.data_to_send():
                    conn.sendall(out)

    def close(self) -> None:
        self.sock.close()


def test_with_h2_concurrent_calls_share_one_http2_connection():
    """Runs only where ``h2`` is installed (reported as skipped otherwise, never as passed).
    Over TLS the provider negotiates HTTP/2 by ALPN; locally the server speaks it by prior
    knowledge, so the client adds ``http1=False`` to the production arguments."""
    pytest.importorskip("h2")
    server = _H2Server()
    try:
        args = http_client_args(240.0)
        assert args["http2"] is True
        with httpx.Client(**args, http1=False) as client:
            first = client.get(server.url + "/warm")
            with ThreadPoolExecutor(4) as pool:
                replies = list(pool.map(lambda i: client.get(f"{server.url}/call/{i}"), range(4)))
    finally:
        server.close()
    assert first.http_version == "HTTP/2"
    assert all(r.status_code == 200 and r.http_version == "HTTP/2" for r in replies)
    assert server.streams == 5
    assert server.connections == 1, "concurrent calls opened their own connections"
