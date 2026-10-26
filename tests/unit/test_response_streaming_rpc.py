"""Real orchestrator/provider callbacks must reach IPC before completion."""
import asyncio
import base64
import json
import threading
from pathlib import Path

import pytest

from agent_host import main as main_module
from agent_host.config import Config
from agent_host.ipc.protocol import IncomingRequest
from tests.unit.test_memory_session_history_rpc_regression import (
    _DummyClient, _DummyReloadManager, _FakeServer, _continuation_ready_client,
    _wait_for_fake_server, _wait_for_request_complete,
)


@pytest.fixture
def anyio_backend():
    return "asyncio"


@pytest.mark.anyio
@pytest.mark.parametrize("interrupt", [False, True])
@pytest.mark.parametrize("summaries", [False, True])
async def test_provider_chunks_arrive_before_completion(monkeypatch, tmp_path, interrupt, summaries):
    monkeypatch.setenv("AI_AGENT_MEMORY_MASTER_KEY_B64", base64.b64encode(b"s" * 32).decode())
    monkeypatch.setattr(main_module, "_preload_plan_mode_nlp_classifier", lambda _: "test")
    release = threading.Event()
    first_sent = threading.Event()
    state = {"calls": 0}

    class Model:
        def __init__(self, **kwargs):
            pass

        def send_prompt_with_tools(self, **kwargs):
            state["calls"] += 1
            callback = kwargs.get("stream_callback")
            if callback:
                callback("thought_summary", "Checking the saved context.")
                callback("answer", "Cedar Lantern launches ")
                first_sent.set()
                assert release.wait(5), "IPC test did not receive the first provider chunk"
                if interrupt:
                    raise RuntimeError("Controlled interruption after partial text")
                callback("answer", "Thursday.")
            return {"text": "Cedar Lantern launches Thursday."}

        def send_continuation(self, **kwargs):
            state["calls"] += 1
            return {"text": "Cedar Lantern launches Thursday."}

    monkeypatch.setattr(main_module, "GeminiClient", _continuation_ready_client(Model))
    import agent_host.ipc.server as server_module
    import agent_host.ipc.hot_reload as reload_module
    monkeypatch.setattr(server_module, "IPCServer", _FakeServer)
    monkeypatch.setattr(reload_module, "init_reload_manager", lambda **_: _DummyReloadManager())
    config = Config(gemini_api_key="test", schemas_dir=Path("schemas").resolve(),
                    memory_root=tmp_path / "memory", allowed_roots=[tmp_path])
    task = asyncio.create_task(main_module.run_server(config=config, host="127.0.0.1", port=8765, verbose=False))
    try:
        server = await _wait_for_fake_server()
        client = _DummyClient()
        await server.handlers["session.create"](IncomingRequest(
            id="create", method="session.create", params={"memory_mode": "on"}), client)
        sid = json.loads(client.sent[-1]["result"]["content"])["session_id"]
        await server.handlers["prompt"](IncomingRequest(id="stream-test", method="prompt", params={
            "prompt": "What did we decide? Use saved memory only; do not use tools.",
            "session_id": sid, "memory_mode": "on", "thought_summaries": summaries}), client)
        for _ in range(100):
            if first_sent.is_set():
                break
            await asyncio.sleep(0.01)
        assert first_sent.is_set(), "Provider never received its streaming callback"
        chunks = [m for m in client.sent if m.get("type") == "stream"]
        assert "".join(m.get("delta", "") for m in chunks) == "Cedar Lantern launches "
        assert not any(m.get("done") for m in chunks)
        assert any(m.get("type") == "thought" for m in client.sent) == summaries
        release.set()
        await _wait_for_request_complete(client, "stream-test", timeout_seconds=10)
        assert state["calls"] == 1, "A memory-only answer must not get a second model audit"
        chunks = [m for m in client.sent if m.get("type") == "stream"]
        expected = "Cedar Lantern launches " if interrupt else "Cedar Lantern launches Thursday."
        assert "".join(m.get("delta", "") for m in chunks) == expected
        assert not any("Checking the saved" in m.get("delta", "") for m in chunks)
        if not interrupt:
            final = next(m for m in client.sent if m.get("type") == "result" and m.get("id") == "stream-test")
            assert final["result"]["usage"]["model_calls"] == 0
            assert "tokens_in" not in final["result"]["usage"]
        if interrupt:
            assert any(m.get("error") for m in client.sent)
            assert not any(m.get("done") for m in chunks)
    finally:
        release.set()
        if _FakeServer.latest:
            _FakeServer.latest.release()
        assert await asyncio.wait_for(task, timeout=5) == main_module.EXIT_SUCCESS
