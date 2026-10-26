"""Changing retention while a tool runs must cover its remaining deliveries."""

import asyncio
import json
from pathlib import Path
from types import SimpleNamespace

import pytest

from agent_host import main as main_module
from agent_host.adapters.tools.files import FilesPlugin
from agent_host.config import Config
from agent_host.core.reliability import OutboundMessageQueue
from agent_host.core.services.ipc_bridge import IPCBridge
from agent_host.core.use_cases.manage_session import SessionUseCases
from agent_host.ipc.protocol import IncomingRequest
from agent_host.memory.outbox_journal import MetadataOutboxJournal
from tests.unit.test_memory_session_history_rpc_regression import (
    _DummyClient,
    _DummyReloadManager,
    _FakeServer,
    _continuation_ready_client,
    _wait_for_fake_server,
    _wait_for_request_complete,
)


@pytest.fixture
def anyio_backend():
    return "asyncio"


@pytest.mark.anyio
@pytest.mark.parametrize("restore_on", [False, True])
async def test_off_during_tool_keeps_remaining_card_and_result_volatile(
    monkeypatch, tmp_path, restore_on,
):
    sentinel = "PRIVATE_TOOL_RESULT_AFTER_MODE_CHANGE"
    fixture = tmp_path / "fixture.txt"
    fixture.write_text(sentinel)
    started, release = asyncio.Event(), asyncio.Event()
    original = FilesPlugin.execute_scoped

    async def paused_read(self, arguments, **kwargs):
        started.set()
        await release.wait()
        return await original(self, arguments, **kwargs)

    class Model:
        def __init__(self, **kwargs):
            pass

        def send_prompt_with_tools(self, **kwargs):
            return {"function_call": {"name": "files", "args": {
                "action": "read", "path": str(fixture),
            }}}

        def send_continuation(self, **kwargs):
            return {"text": "The file read completed."}

    monkeypatch.setattr(FilesPlugin, "execute_scoped", paused_read)
    monkeypatch.setattr(main_module, "_preload_plan_mode_nlp_classifier", lambda _: "test")
    monkeypatch.setattr(main_module, "GeminiClient", _continuation_ready_client(Model))
    import agent_host.ipc.server as server_module
    import agent_host.ipc.hot_reload as reload_module

    monkeypatch.setattr(server_module, "IPCServer", _FakeServer)
    monkeypatch.setattr(reload_module, "init_reload_manager", lambda **_: _DummyReloadManager())
    outboxes = []

    class ObservedOutbox(OutboundMessageQueue):
        def __init__(self, *args, **kwargs):
            super().__init__(*args, **kwargs)
            outboxes.append(self)

    monkeypatch.setattr("agent_host.core.reliability.OutboundMessageQueue", ObservedOutbox)
    config = Config(
        gemini_api_key="test", schemas_dir=Path("schemas").resolve(),
        memory_root=tmp_path / "memory", allowed_roots=[tmp_path],
    )
    task = asyncio.create_task(main_module.run_server(
        config=config, host="127.0.0.1", port=8765, verbose=False,
    ))
    try:
        server = await _wait_for_fake_server()
        assert len(outboxes) == 1
        # P0 persists only critical ACK metadata. Seed a harmless retained ACK
        # so this scenario also checks a real durable file beside volatile
        # deliveries, rather than relying on noncritical status persistence.
        outboxes[0].prepare_payload(
            request_id="durable-control", client_address="fixture-client",
            payload_bytes=b'{"id":"durable-control","type":"result","result":{"content":"control"}}',
        )
        client = _DummyClient()
        await server.handlers["session.create"](IncomingRequest(
            id="create", method="session.create", params={"memory_mode": "on"},
        ), client)
        session_id = json.loads(client.sent[-1]["result"]["content"])["session_id"]
        await server.handlers["prompt"](IncomingRequest(
            id="paused-read", method="prompt", params={
                "prompt": "Read the local fixture.", "session_id": session_id,
                "memory_mode": "on",
            },
        ), client)
        await asyncio.wait_for(started.wait(), timeout=5)
        for mode in (["off", "on"] if restore_on else ["off"]):
            await server.handlers["session.set_mode"](IncomingRequest(
                id=f"set-{mode}", method="session.set_mode",
                params={"session_id": session_id, "memory_mode": mode},
            ), client)
        release.set()
        await _wait_for_request_complete(client, "paused-read", timeout_seconds=10)
        cards = [message for message in client.sent
                 if message.get("type") == "tool_call" and sentinel in json.dumps(message)]
        assert cards, "The real read result must still reach its owner"
        assert all(card.get("meta", {}).get("ephemeral") is True for card in cards)
        results = [message for message in client.sent
                   if message.get("id") == "paused-read" and message.get("type") == "result"]
        assert results and all(result["meta"]["ephemeral"] for result in results)
        journals = list((tmp_path / "memory").rglob("ipc_outbox.jsonl"))
        assert journals, "Exercise the actual durable outbox"
        assert all(sentinel not in journal.read_text() for journal in journals)
    finally:
        release.set()
        if _FakeServer.latest:
            _FakeServer.latest.release()
        assert await asyncio.wait_for(task, timeout=5) == main_module.EXIT_SUCCESS


@pytest.mark.asyncio
async def test_retention_tightening_is_session_and_exact_owner_scoped(tmp_path):
    active = {}
    journal = MetadataOutboxJournal(tmp_path / "reliability/outbox.jsonl")
    bridge = IPCBridge(server=None, active_tasks=active, cancelled_requests=set(),
                       outbox=OutboundMessageQueue(journal))
    assert callable(getattr(bridge, "bind_request_session", None))
    client = _DummyClient()
    ready, release = asyncio.Event(), asyncio.Event()

    async def old_request():
        active["reused"] = asyncio.current_task()
        assert bridge.bind_request_session("reused", "private-session")
        sender = bridge.bind_request_sender(client=client, request_id="reused",
                                             require_in_flight=True)
        ready.set()
        await release.wait()
        assert await sender(b'{"id":"reused","type":"result","result":{"content":"private"}}')

    old = asyncio.create_task(old_request())
    await asyncio.wait_for(ready.wait(), timeout=2)
    assert not bridge.bind_request_session("reused", "other-session")
    assert bridge.tighten_session_retention("unrelated-session") == 0
    assert bridge.tighten_session_retention("private-session") == 1
    release.set()
    await old
    assert client.sent[-1]["meta"]["ephemeral"] is True
    active["reused"] = asyncio.current_task()
    assert bridge.bind_request_session("reused", "public-session")
    assert not bridge.bind_request_session("reused", "private-session")
    assert bridge.tighten_session_retention("private-session") == 0
    assert await bridge.send_request_message(
        client=client, request_id="reused", require_in_flight=True,
        payload=b'{"id":"reused","type":"result","result":{"content":"retained"}}',
    )
    assert client.sent[-1]["meta"]["ephemeral"] is False


@pytest.mark.asyncio
async def test_mode_rpc_tightens_before_database_wait_and_includes_newly_bound_owners(
    monkeypatch, tmp_path,
):
    active = {}
    client = _DummyClient()

    async def broadcast(_payload):
        pass

    journal = tmp_path / "reliability/outbox.jsonl"
    bridge = IPCBridge(server=SimpleNamespace(broadcast=broadcast), active_tasks=active,
                       cancelled_requests=set(),
                       outbox=OutboundMessageQueue(MetadataOutboxJournal(journal)))
    monkeypatch.setattr(bridge, "session_payload", lambda _: {"session_id": "session"})
    entered, committed = asyncio.Event(), asyncio.Event()

    async def database(**kwargs):
        entered.set()
        await committed.wait()
        return object()

    use_case = SessionUseCases(memory_manager=SimpleNamespace(set_session_mode=lambda: None),
                               ipc_bridge=bridge, run_blocking=database, db_timeout_seconds=5)

    async def owner(request_id, ready, release):
        active[request_id] = asyncio.current_task()
        assert bridge.bind_request_session(request_id, "session")
        ready.set()
        await release.wait()
        assert await bridge.send_request_message(
            client=client, request_id=request_id, require_in_flight=True,
            payload=json.dumps({"id": request_id, "type": "tool_call",
                                "tool": {"result": request_id}}).encode(),
        )

    before_ready, before_release = asyncio.Event(), asyncio.Event()
    after_ready, after_release = asyncio.Event(), asyncio.Event()
    before = asyncio.create_task(owner("before", before_ready, before_release))
    tasks = [before]
    try:
        await asyncio.wait_for(before_ready.wait(), timeout=2)
        mode_task = asyncio.create_task(use_case.handle_set_mode(IncomingRequest(
            id="mode", method="session.set_mode",
            params={"session_id": "session", "memory_mode": "off"},
        ), client))
        tasks.append(mode_task)
        await asyncio.wait_for(entered.wait(), timeout=2)
        before_release.set()
        await asyncio.wait_for(before, timeout=2)
        assert client.sent[-1]["meta"]["ephemeral"] is True
        after = asyncio.create_task(owner("after", after_ready, after_release))
        tasks.append(after)
        await asyncio.wait_for(after_ready.wait(), timeout=2)
        committed.set()
        await asyncio.wait_for(mode_task, timeout=2)
        after_release.set()
        await asyncio.wait_for(after, timeout=2)
        assert client.sent[-1]["meta"]["ephemeral"] is True
        assert not journal.exists()
    finally:
        for task in tasks:
            if not task.done():
                task.cancel()
        await asyncio.gather(*tasks, return_exceptions=True)
