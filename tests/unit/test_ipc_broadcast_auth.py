"""P0-D10: only authenticated peers receive lifecycle broadcasts."""

import asyncio
import json
from types import SimpleNamespace

import pytest
from websockets.asyncio.client import connect

from agent_host.ipc.server import IPCServer
from agent_host.core.services.ipc_bridge import IPCBridge


@pytest.mark.asyncio
async def test_broadcast_skips_unauthenticated_client():
    server = IPCServer(host="127.0.0.1", port=0, require_auth=True, auth_token="test-token")
    await server.start()
    try:
        async with connect(server.endpoint_url) as owner:
            async with connect(server.endpoint_url) as stranger:
                await owner.send(json.dumps({
                    "jsonrpc": "2.0", "id": "hello", "method": "auth.hello",
                    "params": {"auth_token": "test-token", "protocol_version": "2.0.0",
                               "client_name": "fixture", "client_pid": 12345},
                }))
                hello = json.loads(await asyncio.wait_for(owner.recv(), 1))
                assert json.loads(hello["result"]["content"])["authenticated"] is True
                await server.broadcast(b"authenticated state\n")
                assert await asyncio.wait_for(owner.recv(), 1) == b"authenticated state\n"
                with pytest.raises(TimeoutError):
                    await asyncio.wait_for(stranger.recv(), 0.05)
    finally:
        await server.stop()


@pytest.mark.asyncio
async def test_broadcast_reaches_all_when_auth_not_required():
    server = IPCServer(host="127.0.0.1", port=0, require_auth=False)
    await server.start()
    try:
        async with connect(server.endpoint_url) as first:
            async with connect(server.endpoint_url) as second:
                await server.broadcast(b"fixture\n")
                assert await asyncio.wait_for(first.recv(), 1) == b"fixture\n"
                assert await asyncio.wait_for(second.recv(), 1) == b"fixture\n"
    finally:
        await server.stop()


@pytest.mark.asyncio
async def test_broadcast_snapshot_survives_disconnect_during_send():
    server = IPCServer(require_auth=True, auth_token="test-token")
    delivered = []

    async def first_send(message):
        delivered.append(("first", message))
        server._clients.pop("first")
        await asyncio.sleep(0)

    async def second_send(message):
        delivered.append(("second", message))

    server._clients = {
        "first": SimpleNamespace(authenticated=True, send=first_send, address="first"),
        "second": SimpleNamespace(authenticated=True, send=second_send, address="second"),
    }
    await server.broadcast(b"state")
    assert delivered == [("first", b"state"), ("second", b"state")]


@pytest.mark.asyncio
async def test_real_closed_connection_is_not_reported_as_delivered():
    server = IPCServer(host="127.0.0.1", port=0)
    await server.start()
    try:
        async with connect(server.endpoint_url) as peer:
            client, = server._clients.values()
            bridge = IPCBridge(server=server, active_tasks={}, cancelled_requests=set())
            assert bridge.client_is_connected(client)
            await peer.close()
            await client.websocket.wait_closed()
            assert not bridge.client_is_connected(client)
            assert not await bridge.send_task_event(
                client=client, request_id="closed", domain="task", action="started",
                payload={}, require_in_flight=False,
            )
            assert bridge._task_seq == {}
            # A close between the bridge's pre-check and write must also fail.
            with pytest.raises(ConnectionError):
                await client.send(b"fixture")
    finally:
        await server.stop()
