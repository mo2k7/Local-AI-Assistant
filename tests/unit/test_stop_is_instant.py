"""Stop is instant (Session 6, the owner: "cancellation should be instantaneous or near that").

A model call that never returns on its own (a hung provider request): Stop must end the
prompt within 300 ms, and the provider must be told to stop at once (the cancellation the
call was given is set), so its HTTP request is aborted rather than awaited.
"""
from __future__ import annotations

import asyncio
import json
import threading
import time

import pytest

from tests.unit.test_ipc_regression_flows import (
    _create_session_via_socket,
    _running_server,
    _send_request,
)


@pytest.mark.anyio
async def test_stop_ends_a_hung_model_call_at_once_and_tells_the_provider(monkeypatch, tmp_path):
    entered = threading.Event()
    signals: list[threading.Event] = []

    class _HungModel:
        def __init__(self, **_kwargs: object) -> None:
            pass

        def send_prompt_with_tools(self, **kwargs: object) -> dict[str, object]:
            cancellation = kwargs.get("cancellation")
            assert isinstance(cancellation, threading.Event)
            signals.append(cancellation)
            entered.set()
            cancellation.wait(30)  # a provider request that never returns on its own
            raise RuntimeError("Generation cancelled")

    async with _running_server(monkeypatch, tmp_path, _HungModel) as (reader, writer, _):
        session_id = await _create_session_via_socket(reader, writer)
        await _send_request(writer, {"jsonrpc": "2.0", "id": "req-hung", "method": "prompt",
                                     "params": {"prompt": "Write a long essay",
                                                "model": "gemini-3-flash-preview",
                                                "session_id": session_id}})
        await asyncio.to_thread(entered.wait, 10)
        assert entered.is_set(), "the model call is in flight"

        clicked = time.perf_counter()
        await _send_request(writer, {"jsonrpc": "2.0", "id": "stop-1", "method": "cancel",
                                     "params": {"request_id": "req-hung"}})
        async with asyncio.timeout(10):
            while True:
                message = json.loads((await reader.readline()).decode("utf-8"))
                if message.get("id") == "req-hung" and message.get("type") == "error":
                    break
        cancelled_after = time.perf_counter() - clicked
        provider_told = signals[0].wait(1.0)
        provider_after = time.perf_counter() - clicked

    print(f"STOP click→cancelled {cancelled_after * 1000:.0f} ms, provider told {provider_told} "
          f"({provider_after * 1000:.0f} ms)")
    assert message["error"]["code"] == -32800, message
    assert cancelled_after < 0.3, f"Stop took {cancelled_after * 1000:.0f} ms to end the prompt"
    assert provider_told, "the hung provider call was never told to stop"


class _StallingGemini:
    """A local Gemini API whose stream sends one chunk, then stalls (the model thinking)."""

    def __init__(self) -> None:
        from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

        released = self.released = threading.Event()

        class _Handler(BaseHTTPRequestHandler):
            protocol_version = "HTTP/1.1"

            def log_message(self, *_args) -> None:
                pass

            def do_GET(self) -> None:  # models.list, before the first call
                body = json.dumps({"models": [{
                    "name": "models/gemini-3-flash-preview", "displayName": "Gemini 3 Flash",
                    "supportedActions": ["generateContent"], "inputTokenLimit": 1_000_000,
                    "outputTokenLimit": 65_536}]}).encode()
                self.send_response(200)
                self.send_header("Content-Type", "application/json")
                self.send_header("Content-Length", str(len(body)))
                self.end_headers()
                self.wfile.write(body)

            def do_POST(self) -> None:
                self.rfile.read(int(self.headers.get("Content-Length", "0")))
                self.send_response(200)
                self.send_header("Content-Type", "text/event-stream")
                self.send_header("Transfer-Encoding", "chunked")
                self.end_headers()
                event = b"data: " + json.dumps({"candidates": [{"content": {
                    "role": "model", "parts": [{"text": "Thinking about it"}]}}]}).encode() + b"\r\n\r\n"
                self.wfile.write(b"%x\r\n%s\r\n" % (len(event), event))
                self.wfile.flush()
                released.wait(30)

        self.server = ThreadingHTTPServer(("127.0.0.1", 0), _Handler)
        self.server.daemon_threads = True
        threading.Thread(target=self.server.serve_forever, daemon=True).start()
        self.url = f"http://127.0.0.1:{self.server.server_address[1]}"

    def close(self) -> None:
        self.released.set()
        self.server.shutdown()
        self.server.server_close()


def test_cancelling_aborts_the_providers_http_request_mid_stream(monkeypatch):
    """The real SDK and httpx against a stalled stream: cancelling returns the call within
    300 ms (the read is aborted), not after the provider's next chunk or the HTTP timeout."""
    from agent_host import gemini_client
    from agent_host.contracts.ports.llm_provider import AbortableCancellation
    from agent_host.gemini_client import GeminiClient, GeminiClientError

    monkeypatch.setattr(gemini_client, "http2_available", lambda: False)  # one request per socket
    server = _StallingGemini()
    try:
        client = GeminiClient(api_key="test-key", model_name="gemini-3-flash-preview",
                              require_no_training=False, base_url=server.url)
        client.retry_delay = 0
        cancellation = AbortableCancellation()
        first_chunk = threading.Event()
        outcome: dict[str, object] = {}

        def call() -> None:
            try:
                client.send_prompt_with_tools(
                    "Say hello", [{"name": "files", "parameters": {"type": "object", "properties": {}}}],
                    stream_callback=lambda kind, text: first_chunk.set(), cancellation=cancellation)
                outcome["how"] = "returned"
            except GeminiClientError as error:
                outcome["how"] = str(error)
            outcome["at"] = time.perf_counter()

        worker = threading.Thread(target=call)
        worker.start()
        assert first_chunk.wait(10), "the stream started"
        clicked = time.perf_counter()
        cancellation.set()
        worker.join(5)
        assert not worker.is_alive(), "the call stayed blocked on the stalled stream"
        took = float(outcome["at"]) - clicked
        print(f"STOP provider HTTP aborted in {took * 1000:.0f} ms: {outcome['how']}")
        assert took < 0.3
        assert outcome["how"] == "Generation cancelled"
    finally:
        server.close()
