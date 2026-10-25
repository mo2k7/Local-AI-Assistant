"""Local sockets only; test exact shutdown ownership boundaries."""

import asyncio
import socket
from urllib.parse import urlsplit

import pytest

from agent_host.adapters.tools.browse_web.ssrf_proxy import SSRFProxy


@pytest.mark.asyncio
async def test_idle_connections_close_even_with_immediate_exit():
    for _ in range(50):
        proxy = await SSRFProxy().__aenter__()
        endpoint = urlsplit(proxy.url)
        reader, writer = await asyncio.open_connection(endpoint.hostname, endpoint.port)
        try:
            await asyncio.wait_for(proxy.__aexit__(None, None, None), 0.5)
            assert await asyncio.wait_for(reader.read(), 0.5) == b""
            assert not proxy._tasks
        finally:
            writer.close()
            await writer.wait_closed()


@pytest.mark.asyncio
async def test_accepted_socket_closes_when_task_cancelled_before_stream_registration(monkeypatch):
    proxy = await SSRFProxy().__aenter__()
    entered = asyncio.Event()
    accepted = []

    async def hold(connection):
        accepted.append(connection)
        entered.set()
        await asyncio.Event().wait()

    monkeypatch.setattr(proxy, "_serve_connection", hold, raising=False)
    endpoint = urlsplit(proxy.url)
    reader, writer = await asyncio.open_connection(endpoint.hostname, endpoint.port)
    try:
        await asyncio.wait_for(entered.wait(), 1)
        await asyncio.wait_for(proxy.__aexit__(None, None, None), 0.5)
        assert accepted[0].fileno() == -1
        assert await asyncio.wait_for(reader.read(), 0.5) == b""
        assert not proxy._tasks
    finally:
        writer.close()
        await writer.wait_closed()
        await proxy.__aexit__(None, None, None)


@pytest.mark.asyncio
async def test_accepted_socket_closes_when_task_cancelled_before_coroutine_start(monkeypatch):
    proxy = await SSRFProxy().__aenter__()
    endpoint = urlsplit(proxy.url)
    client = socket.socket()
    client.setblocking(False)
    loop = asyncio.get_running_loop()
    called = []

    async def must_not_start(connection):
        called.append(connection)
        await asyncio.Event().wait()

    try:
        # Let the client connect with the proxy's accept callback temporarily removed.
        loop.remove_reader(proxy._listener.fileno())
        await loop.sock_connect(client, (endpoint.hostname, endpoint.port))
        monkeypatch.setattr(proxy, "_serve_connection", must_not_start, raising=False)
        # Accept and cancel in the same turn, before the new coroutine can begin.
        proxy._accept_ready()
        assert len(proxy._tasks) == 1
        await proxy.__aexit__(None, None, None)
        assert await asyncio.wait_for(loop.sock_recv(client, 1), 0.5) == b""
        assert not called and not proxy._tasks
    finally:
        client.close()
        await proxy.__aexit__(None, None, None)


@pytest.mark.asyncio
async def test_listener_registration_failure_closes_the_bound_socket(monkeypatch):
    from agent_host.adapters.tools.browse_web import ssrf_proxy as module

    real_socket = socket.socket
    opened = []

    class RecordingSocket(real_socket):
        def __init__(self, *args, **kwargs):
            super().__init__(*args, **kwargs)
            opened.append(self)

    def failed_registration(*_args, **_kwargs):
        raise RuntimeError("fixture registration failure")

    loop = asyncio.get_running_loop()
    proxy = SSRFProxy()
    try:
        with monkeypatch.context() as patch:
            patch.setattr(module.socket, "socket", RecordingSocket)
            patch.setattr(loop, "add_reader", failed_registration)
            with pytest.raises(RuntimeError, match="fixture registration failure"):
                await proxy.__aenter__()
        assert opened and all(sock.fileno() == -1 for sock in opened)
        assert proxy._listener is None
    finally:
        await proxy.__aexit__(None, None, None)


@pytest.mark.asyncio
async def test_client_task_creation_failure_closes_socket_and_listener(monkeypatch):
    proxy = await SSRFProxy().__aenter__()
    endpoint = urlsplit(proxy.url)
    client = socket.socket()
    client.setblocking(False)
    loop = asyncio.get_running_loop()

    def failed_task(*_args, **_kwargs):
        raise RuntimeError("fixture task creation failure")

    try:
        loop.remove_reader(proxy._listener.fileno())
        await loop.sock_connect(client, (endpoint.hostname, endpoint.port))
        with monkeypatch.context() as patch:
            patch.setattr(loop, "create_task", failed_task)
            proxy._accept_ready()
        assert proxy._listener is None
        with pytest.raises(RuntimeError, match="fixture task creation failure"):
            await proxy.__aexit__(None, None, None)
        assert await asyncio.wait_for(loop.sock_recv(client, 1), 0.5) == b""
        assert not proxy._tasks
    finally:
        client.close()
        await proxy.__aexit__(None, None, None)
