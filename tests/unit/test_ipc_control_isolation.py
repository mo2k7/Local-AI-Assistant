"""Deterministic same-connection overload and transport lifetime regressions."""
from __future__ import annotations

import asyncio
import json
from unittest.mock import AsyncMock

import pytest
from websockets.asyncio.client import connect
from websockets.protocol import State

from agent_host.ipc.protocol import ResultMessage
from agent_host.ipc.server import ClientConnection, IPCServer


async def _rpc(socket, ident: str, method: str) -> None:
    await socket.send(json.dumps({"jsonrpc": "2.0", "id": ident, "method": method, "params": {}}))


@pytest.mark.anyio
async def test_blocked_history_does_not_starve_same_connection_controls() -> None:
    server = IPCServer(port=0)
    server.MAX_ORDINARY_HANDLERS = 1
    entered, cleanup = asyncio.Event(), asyncio.Event()
    release = asyncio.Event()

    async def history(request, client):
        entered.set()
        try:
            await release.wait()
        finally:
            cleanup.set()

    async def control(request, client):
        await client.send(ResultMessage.create(request.id, "received").to_bytes())

    server.register_handler("session.history", history)
    for method in ("cancel", "tool.confirm", "computer.stop", "shell.done", "ipc.ack",
                   "computer.steer", "computer.feedback"):
        server.register_handler(method, control)
    await server.start()
    try:
        async with connect(server.endpoint_url) as socket:
            await _rpc(socket, "history", "session.history")
            await asyncio.wait_for(entered.wait(), 1)
            for index, method in enumerate(("cancel", "tool.confirm", "computer.stop", "shell.done", "ipc.ack",
                   "computer.steer", "computer.feedback")):
                await _rpc(socket, str(index), method)
                response = json.loads(await asyncio.wait_for(socket.recv(), .3))
                assert response["id"] == str(index)
        await asyncio.wait_for(cleanup.wait(), 1)
    finally:
        release.set()
        await server.stop()


@pytest.mark.anyio
async def test_ordinary_dispatch_is_bounded_and_control_has_reserved_capacity() -> None:
    server = IPCServer(port=0)
    server.MAX_ORDINARY_HANDLERS = 2
    entered: list[str] = []
    running = asyncio.Event()
    release = asyncio.Event()
    cleanup: list[str] = []

    async def blocked(request, client):
        entered.append(request.id)
        if len(entered) == 2:
            running.set()
        try:
            await release.wait()
        finally:
            cleanup.append(request.id)

    async def control(request, client):
        await client.send(ResultMessage.create(request.id, "stopped").to_bytes())

    server.register_handler("session.history", blocked)
    server.register_handler("computer.stop", control)
    await server.start()
    try:
        async with connect(server.endpoint_url) as socket:
            for index in range(2):
                await _rpc(socket, str(index), "session.history")
            await asyncio.wait_for(running.wait(), 1)
            await _rpc(socket, "overflow", "session.history")
            rejected = json.loads(await asyncio.wait_for(socket.recv(), .3))
            assert rejected["id"] == "overflow"
            assert rejected["type"] == "error"
            assert "busy" in json.dumps(rejected).lower()
            await _rpc(socket, "stop", "computer.stop")
            assert json.loads(await asyncio.wait_for(socket.recv(), .3))["id"] == "stop"
            assert entered == ["0", "1"]
    finally:
        release.set()
        await server.stop()
    assert sorted(cleanup) == ["0", "1"]


class _StalledSocket:
    state = State.OPEN

    def __init__(self):
        self.entered = asyncio.Event()
        self.release = asyncio.Event()
        self.sent: list[bytes] = []
        self.close = AsyncMock(side_effect=self._close)

    async def _close(self):
        self.state = State.CLOSED
        self.release.set()

    async def send(self, data):
        self.entered.set()
        await self.release.wait()
        self.sent.append(data)


@pytest.mark.anyio
async def test_stalled_send_has_deadline_and_never_reports_delivery() -> None:
    socket = _StalledSocket()
    client = ClientConnection(socket, "client", 0)
    client.SEND_TIMEOUT_SECONDS = .03
    with pytest.raises(ConnectionError, match="deadline"):
        await asyncio.wait_for(client.send(b"critical"), .3)
    assert not client.is_connected
    await client.close()
    socket.close.assert_awaited()


@pytest.mark.anyio
async def test_send_is_fifo_and_awaits_actual_transport_delivery() -> None:
    socket = _StalledSocket()
    client = ClientConnection(socket, "client", 0)
    first = asyncio.create_task(client.send(b"first"))
    await socket.entered.wait()
    second = asyncio.create_task(client.send(b"second"))
    await asyncio.sleep(0)
    assert not first.done() and not second.done()
    socket.release.set()
    await asyncio.gather(first, second)
    assert socket.sent == [b"first", b"second"]
    await client.close()


@pytest.mark.anyio
@pytest.mark.parametrize("limit", ["messages", "bytes"])
async def test_writer_refuses_over_budget_and_fails_all_waiters(limit) -> None:
    socket = _StalledSocket()
    client = ClientConnection(socket, "client", 0)
    if limit == "messages":
        client.MAX_OUTBOUND_MESSAGES = 1
    else:
        client.MAX_OUTBOUND_BYTES = 5
    first = asyncio.create_task(client.send(b"first"))
    await socket.entered.wait()
    with pytest.raises(ConnectionError, match="capacity"):
        await client.send(b"second")
    with pytest.raises(ConnectionError, match="capacity"):
        await first
    assert not client.is_connected
    assert client._writer._messages == client._writer._bytes == 0
    await client.close()


@pytest.mark.anyio
async def test_writer_reserves_control_capacity_without_reordering() -> None:
    from agent_host.ipc.flow_control import control_delivery

    socket = _StalledSocket()
    client = ClientConnection(socket, "client", 0)
    client.MAX_OUTBOUND_MESSAGES = 1
    client.MAX_OUTBOUND_BYTES = 5
    first = asyncio.create_task(client.send(b"first"))
    await socket.entered.wait()
    token = control_delivery.set(True)
    try:
        second = asyncio.create_task(client.send(b"control"))
    finally:
        control_delivery.reset(token)
    await asyncio.sleep(0)
    assert not second.done()
    socket.release.set()
    await asyncio.gather(first, second)
    assert socket.sent == [b"first", b"control"]
    await client.close()


@pytest.mark.anyio
async def test_cancelled_queued_send_is_not_delivered_later() -> None:
    socket = _StalledSocket()
    client = ClientConnection(socket, "client", 0)
    first = asyncio.create_task(client.send(b"first"))
    await socket.entered.wait()
    second = asyncio.create_task(client.send(b"cancelled"))
    await asyncio.sleep(0)
    second.cancel()
    with pytest.raises(asyncio.CancelledError):
        await second
    socket.release.set()
    await first
    await asyncio.sleep(0)
    assert socket.sent == [b"first"]
    assert client._writer._messages == client._writer._bytes == 0
    await client.close()


@pytest.mark.anyio
async def test_handler_deadline_cancels_work_and_releases_capacity() -> None:
    server = IPCServer(port=0)
    server.HANDLER_TIMEOUT_SECONDS = .03
    server.MAX_ORDINARY_HANDLERS = 1
    cleanup = asyncio.Event()

    async def blocked(request, client):
        try:
            await asyncio.Event().wait()
        finally:
            cleanup.set()

    async def ready(request, client):
        await client.send(ResultMessage.create(request.id, "ready").to_bytes())

    server.register_handler("session.history", blocked)
    server.register_handler("version", ready)
    await server.start()
    try:
        async with connect(server.endpoint_url) as socket:
            await _rpc(socket, "blocked", "session.history")
            reply = json.loads(await asyncio.wait_for(socket.recv(), .3))
            assert reply["id"] == "blocked"
            assert reply["error"]["data"]["reason"] == "busy"
            assert cleanup.is_set()
            await _rpc(socket, "ready", "version")
            assert json.loads(await asyncio.wait_for(socket.recv(), .3))["id"] == "ready"
    finally:
        await server.stop()
    assert server._handler_tasks == {}


@pytest.mark.anyio
async def test_disconnect_awaits_owned_computer_task_and_settles_only_owned_futures() -> None:
    from tests.unit.test_cu_live_ipc import Model, make

    infra, _, _, client = make(Model([]))
    entered, settled = asyncio.Event(), asyncio.Event()

    async def session():
        entered.set()
        try:
            await asyncio.Event().wait()
        finally:
            await asyncio.sleep(0)
            settled.set()

    task = asyncio.create_task(session())
    infra._computer_start_tasks[task] = client.address
    task.add_done_callback(infra._on_computer_start_task_done)
    await entered.wait()
    loop = asyncio.get_running_loop()
    owned_confirmation, other_confirmation = loop.create_future(), loop.create_future()
    owned_capture, other_capture = loop.create_future(), loop.create_future()
    owned_proxy, other_proxy = loop.create_future(), loop.create_future()
    for table, owned, other in (
        (infra._pending_tool_confirmations, owned_confirmation, other_confirmation),
        (infra._pending_screen_captures, owned_capture, other_capture),
        (infra._pending_tool_proxies, owned_proxy, other_proxy),
    ):
        table.update({"owned": (client.address, owned), "other": ("other", other)})
    await infra.handle_client_disconnect(client)
    assert settled.is_set() and task.done()
    assert not infra._computer_start_tasks
    assert owned_confirmation.result() is False
    assert owned_capture.result() is None
    assert owned_proxy.cancelled()
    for other in (other_confirmation, other_capture, other_proxy):
        assert not other.done()
    assert set(infra._pending_tool_confirmations) == {"other"}
    assert set(infra._pending_screen_captures) == {"other"}
    assert set(infra._pending_tool_proxies) == {"other"}


@pytest.mark.anyio
@pytest.mark.parametrize("cancel", [False, True])
async def test_prompt_state_released_after_terminal_delivery(cancel) -> None:
    from types import SimpleNamespace
    from agent_host.contracts.types.domain import MemoryMode
    from tests.unit.test_cu_live_ipc import Model, make

    infra, _, _, client = make(Model([]))
    timeline = []
    entered = asyncio.Event()
    tracked = []

    async def lookup(**kwargs):
        return SimpleNamespace(memory_mode=MemoryMode.ON)

    async def process(*args):
        entered.set()
        try:
            if cancel:
                await asyncio.Event().wait()
        finally:
            await client.send(ResultMessage.create("prompt", "terminal").to_bytes())
            timeline.append("terminal")

    async def release(request_id):
        assert request_id == "prompt"
        await asyncio.sleep(0)
        timeline.append("released")

    infra._runtime = SimpleNamespace(
        extract_correlation_id=lambda _: "correlation", run_blocking_with_timeout=lookup,
        track_prompt_task=lambda request_id, client, task, **kwargs: tracked.append(task),
    )
    infra._memory_manager = SimpleNamespace(get_session=lambda _: None)
    infra._orchestrator = SimpleNamespace(process_prompt=process)
    infra._ipc_bridge = SimpleNamespace(release_request_state=release)
    request = SimpleNamespace(id="prompt", method="prompt", params={
        "prompt": "hello", "session_id": "session-control-test",
    })
    await infra.handle_prompt(request, client)
    await asyncio.wait_for(entered.wait(), 1)
    if cancel:
        tracked[0].cancel()
        with pytest.raises(asyncio.CancelledError):
            await tracked[0]
    else:
        await tracked[0]
    assert timeline == ["terminal", "released"]


@pytest.mark.anyio
async def test_slow_peer_does_not_delay_healthy_broadcast_delivery() -> None:
    slow, healthy = _StalledSocket(), _StalledSocket()
    healthy.release.set()
    server = IPCServer()
    server._clients = {
        "slow": ClientConnection(slow, "slow", 0, authenticated=True),
        "healthy": ClientConnection(healthy, "healthy", 0, authenticated=True),
    }
    broadcast = asyncio.create_task(server.broadcast(b"state"))
    try:
        await slow.entered.wait()
        await asyncio.wait_for(healthy.entered.wait(), .1)
        assert healthy.sent == [b"state"]
        assert not broadcast.done()
    finally:
        slow.release.set()
        await broadcast
        for client in server._clients.values():
            await client.close()


@pytest.mark.anyio
async def test_busy_response_backpressure_does_not_block_reading_stop() -> None:
    socket = _StalledSocket()
    socket.remote_address = ("127.0.0.1", 12345)
    incoming = asyncio.Queue()
    socket.recv = incoming.get
    server = IPCServer()
    server._running = True
    server.MAX_ORDINARY_HANDLERS = 1
    entered, stopped = asyncio.Event(), asyncio.Event()

    async def blocked(request, client):
        entered.set()
        await asyncio.Event().wait()

    async def stop(request, client):
        stopped.set()

    server.register_handler("session.history", blocked)
    server.register_handler("computer.stop", stop)
    connected = asyncio.create_task(server._handle_client(socket))
    try:
        await incoming.put(json.dumps({"id": "blocked", "method": "session.history"}))
        await asyncio.wait_for(entered.wait(), 1)
        await incoming.put(json.dumps({"id": "overflow", "method": "session.history"}))
        await asyncio.wait_for(socket.entered.wait(), 1)
        await incoming.put(json.dumps({"id": "stop", "method": "computer.stop"}))
        await asyncio.wait_for(stopped.wait(), .1)
    finally:
        socket.release.set()
        await incoming.put(None)
        await connected


@pytest.mark.anyio
async def test_owner_chat_admission_is_global_and_precedes_database_await() -> None:
    from types import SimpleNamespace
    from agent_host.contracts.types.domain import MemoryMode
    from tests.unit.test_cu_live_ipc import Client, Model, make

    from agent_host.core.tool_scheduler import ConcurrencyGovernor, GovernorConfig

    infra, _, _, first = make(Model([]))
    second, third = Client("second"), Client("third")
    infra.MAX_ACTIVE_PROMPTS = 2
    # The owner's chats are admitted on the governor: limit 1, no owner reserve here.
    infra.chat_admission.bind(ConcurrencyGovernor(GovernorConfig(baseline=1, floor=1,
                                                                 owner_reserve=0)))
    lookup_started = asyncio.Event()
    lookup_release = asyncio.Event()
    process_started = asyncio.Event()
    tracked = []
    calls = []

    async def lookup(**kwargs):
        calls.append(kwargs["request_id"])
        lookup_started.set()
        await lookup_release.wait()
        return SimpleNamespace(memory_mode=MemoryMode.ON)

    async def process(*args):
        process_started.set()
        await asyncio.Event().wait()

    infra._runtime = SimpleNamespace(
        extract_correlation_id=lambda _: "correlation", run_blocking_with_timeout=lookup,
        track_prompt_task=lambda request_id, client, task, **kwargs: tracked.append(task),
    )
    infra._memory_manager = SimpleNamespace(get_session=lambda _: None)
    infra._orchestrator = SimpleNamespace(process_prompt=process)

    def request(ident):
        return SimpleNamespace(id=ident, method="prompt", params={
            "prompt": "hello", "session_id": f"session-{ident}",
        })

    preparing = asyncio.create_task(infra.handle_prompt(request("first"), first))
    await lookup_started.wait()
    # Same-connection admission fails while the first request is still at DB await.
    refused = asyncio.create_task(infra.handle_prompt(request("same-owner"), first))
    try:
        await asyncio.wait_for(asyncio.shield(refused), .1)
        assert first.sent[-1]["error"]["data"]["reason"] == "busy"
        assert calls == ["first"]
        # The owner's chats share one governor across connections (no per-socket cap).
        await infra.handle_prompt(request("second"), second)
        assert second.sent[-1]["error"]["data"]["reason"] == "busy"
        lookup_release.set()
        await preparing
        await process_started.wait()
        assert len(tracked) == 1
        # Admission is held for the active prompt after its handler returns.
        await infra.handle_prompt(request("still-full"), third)
        assert third.sent[-1]["error"]["data"]["reason"] == "busy"
    finally:
        lookup_release.set()
        refused.cancel()
        await asyncio.gather(preparing, refused, return_exceptions=True)
        for task in tracked:
            task.cancel()
        await asyncio.gather(*tracked, return_exceptions=True)
    await asyncio.sleep(0)
    assert infra._prompt_admissions == {}


@pytest.mark.anyio
@pytest.mark.parametrize("disconnect,suppress", [(False, False), (False, True), (True, False)])
async def test_stop_during_prompt_database_preparation_never_starts_model(disconnect, suppress) -> None:
    from types import SimpleNamespace
    from agent_host.contracts.types.domain import MemoryMode
    from tests.unit.test_cu_live_ipc import Client, Model, make

    infra, _, _, client = make(Model([]))
    entered, release = asyncio.Event(), asyncio.Event()
    started, terminals = [], []

    async def lookup(**kwargs):
        entered.set()
        try:
            await release.wait()
        except asyncio.CancelledError:
            if not suppress:
                raise
            await release.wait()
        return SimpleNamespace(memory_mode=MemoryMode.ON)

    async def process(*args):
        started.append(True)

    async def terminal(**kwargs):
        terminals.append(kwargs["request_id"])

    infra._runtime = SimpleNamespace(
        extract_correlation_id=lambda _: "correlation", run_blocking_with_timeout=lookup,
        track_prompt_task=lambda *args, **kwargs: None,
        cancel_requests_for_client=lambda _: 0,
    )
    infra._memory_manager = SimpleNamespace(get_session=lambda _: None)
    infra._orchestrator = SimpleNamespace(process_prompt=process)
    infra._ipc_bridge = SimpleNamespace(send_request_error=terminal)
    request = SimpleNamespace(id="preparing", method="prompt", params={
        "prompt": "hello", "session_id": "session-control-test",
    })
    preparing = asyncio.create_task(infra.handle_prompt(request, client))
    await entered.wait()
    try:
        # Both clients must lose duplicate-ID admission while DB preparation is
        # held; neither can replace its ownership or create a second DB job.
        for duplicate_client in (client, Client("stranger")):
            await asyncio.wait_for(infra.handle_prompt(request, duplicate_client), .1)
            assert "already in progress" in duplicate_client.sent[-1]["error"]["message"]
            assert infra._preparing_prompts["preparing"] == (client.address, preparing)
        if disconnect:
            await infra.handle_client_disconnect(client)
        else:
            await infra.handle_cancel(SimpleNamespace(id="cancel", params={
                "request_id": "preparing",
            }), client)
            assert terminals == ["preparing"]
            await infra.handle_cancel(SimpleNamespace(id="cancel-again", params={
                "request_id": "preparing",
            }), client)
            assert terminals == ["preparing"]
        release.set()
        await asyncio.gather(preparing, return_exceptions=True)
        await asyncio.sleep(0)
        assert started == []
        assert infra._prompt_admissions == {}
        assert infra._preparing_prompts == {}
    finally:
        release.set()
        preparing.cancel()
        await asyncio.gather(preparing, return_exceptions=True)


def test_steering_dispatch_priority_does_not_change_general_rate_budget():
    from agent_host.ipc.server import _SlidingWindowRateLimiter
    limiter = _SlidingWindowRateLimiter(max_requests=30, window_seconds=10)
    for method in ("computer.steer", "computer.feedback", "computer.future_test"):
        assert limiter.limits(method) == ("general", 30, 10)
    assert all(limiter.check("owner", "computer.steer") for _ in range(30))
    assert not limiter.check("owner", "computer.steer")
    assert not limiter.check("owner", "computer.feedback")
    assert limiter.check("owner", "computer.stop")
    assert "computer.future_test" not in IPCServer.CONTROL_METHODS
