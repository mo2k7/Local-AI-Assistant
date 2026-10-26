"""Queued storage workers retain revocation even after request cleanup."""

import asyncio
import base64
import json
import threading
from pathlib import Path

import pytest

from agent_host import main as main_module
from agent_host.config import Config
from agent_host.core.services.runtime_services import RuntimeServices
from agent_host.ipc.protocol import IncomingRequest
from agent_host.memory.manager import MemoryManager
from tests.unit.test_memory_session_history_rpc_regression import (
    _DummyClient, _DummyReloadManager, _FakeServer, _continuation_ready_client,
    _wait_for_fake_server,
)


@pytest.fixture
def anyio_backend():
    return "asyncio"


async def _wait(event):
    async with asyncio.timeout(5):
        while not event.is_set():
            await asyncio.sleep(0.005)


@pytest.mark.anyio
@pytest.mark.parametrize("delayed_operation", ["request", "interaction"])
async def test_revoked_request_cannot_save_when_storage_dispatch_starts_after_close(
    monkeypatch, tmp_path, delayed_operation,
):
    monkeypatch.setenv("AI_AGENT_MEMORY_MASTER_KEY_B64", base64.b64encode(b"q" * 32).decode())
    monkeypatch.setattr(main_module, "_preload_plan_mode_nlp_classifier", lambda _: "test")
    entered, release, closed, finished = (threading.Event() for _ in range(4))
    managers = []
    worker_errors = []
    original_progress = MemoryManager.record_progress
    original_interaction = MemoryManager.record_interaction
    original_blocking = RuntimeServices.run_blocking_with_timeout

    def delayed_call(callback, manager, kwargs):
        entered.set()
        assert release.wait(10), "Test did not release the queued storage worker"
        try:
            callback(manager, **kwargs)
        except BaseException as exc:
            worker_errors.append(exc)
            raise
        finally:
            finished.set()

    def progress(manager, **kwargs):
        if kwargs["event_id"] == "request_closed":
            original_progress(manager, **kwargs)
            managers.append(manager)
            closed.set()
        elif delayed_operation == "request" and kwargs["event_id"] == "request":
            delayed_call(original_progress, manager, kwargs)
        else:
            original_progress(manager, **kwargs)

    def interaction(manager, **kwargs):
        delayed_call(original_interaction, manager, kwargs)

    async def short_storage_timeout(self, **kwargs):
        if kwargs["label"] == ("db.record_progress" if delayed_operation == "request"
                               else "db.record_interaction"):
            kwargs["timeout_seconds"] = 0.5
        return await original_blocking(self, **kwargs)

    class Model:
        def __init__(self, **kwargs):
            pass

        def send_prompt_with_tools(self, **kwargs):
            return {"text": "QUEUED_PRIVATE_ANSWER"}

        def send_continuation(self, **kwargs):
            return {"text": "QUEUED_PRIVATE_ANSWER"}

    monkeypatch.setattr(MemoryManager, "record_progress", progress)
    monkeypatch.setattr(MemoryManager, "record_interaction", interaction)
    monkeypatch.setattr(RuntimeServices, "run_blocking_with_timeout", short_storage_timeout)
    monkeypatch.setattr(main_module, "GeminiClient", _continuation_ready_client(Model))
    import agent_host.ipc.server as server_module
    import agent_host.ipc.hot_reload as reload_module
    monkeypatch.setattr(server_module, "IPCServer", _FakeServer)
    monkeypatch.setattr(reload_module, "init_reload_manager", lambda **_: _DummyReloadManager())
    config = Config(gemini_api_key="test", schemas_dir=Path("schemas").resolve(),
                    memory_root=tmp_path / "memory", allowed_roots=[tmp_path])
    server_task = asyncio.create_task(main_module.run_server(
        config=config, host="127.0.0.1", port=8765, verbose=False,
    ))
    try:
        server = await _wait_for_fake_server()
        client = _DummyClient()
        await server.handlers["session.create"](IncomingRequest(
            id="create", method="session.create", params={"memory_mode": "on"},
        ), client)
        session_id = json.loads(client.sent[-1]["result"]["content"])["session_id"]
        await server.handlers["prompt"](IncomingRequest(
            id="queued", method="prompt", params={"prompt": "Use saved memory only; no tools.",
                                                  "session_id": session_id, "memory_mode": "on"},
        ), client)
        await _wait(entered)
        for mode in ("off", "on"):
            await server.handlers["session.set_mode"](IncomingRequest(
                id=f"set-{mode}", method="session.set_mode",
                params={"session_id": session_id, "memory_mode": mode},
            ), client)
        await _wait(closed)
        manager = managers[0]
        assert manager._request_retention == {}
        release.set()
        await _wait(finished)
        assert worker_errors == []
        assert manager.store.list_messages(session_id) == []
        if delayed_operation == "request":
            assert manager.store.list_progress(session_id) == []
        assert manager._request_retention == {}, "A late worker must not reopen a closed lease"
    finally:
        release.set()
        if _FakeServer.latest:
            _FakeServer.latest.release()
        assert await asyncio.wait_for(server_task, timeout=5) == main_module.EXIT_SUCCESS
