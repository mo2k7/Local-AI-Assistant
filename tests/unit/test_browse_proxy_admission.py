"""Slow unauthenticated peers cannot retain unlimited renderer proxy sockets."""

import asyncio
from urllib.parse import urlsplit

import pytest

from agent_host.adapters.tools.browse_web.ssrf_proxy import SSRFProxy


@pytest.mark.asyncio
async def test_proxy_caps_accepted_connections(monkeypatch):
    monkeypatch.setattr(SSRFProxy, "MAX_CONNECTIONS", 2, raising=False)
    connections = []
    async with SSRFProxy() as proxy:
        port = urlsplit(proxy.url).port
        for _ in range(6):
            connections.append(await asyncio.open_connection("127.0.0.1", port))
        for _ in range(20):
            await asyncio.sleep(0)
        try:
            assert len(proxy._tasks) <= 2
            assert await asyncio.wait_for(connections[-1][0].read(), 0.5) == b""
        finally:
            for _, writer in connections:
                writer.close()
                await writer.wait_closed()
    assert not proxy._tasks


@pytest.mark.asyncio
async def test_partial_proxy_headers_expire_before_render_deadline(monkeypatch):
    monkeypatch.setattr(SSRFProxy, "HEADER_TIMEOUT_SECONDS", 0.03, raising=False)
    async with SSRFProxy(timeout=10) as proxy:
        reader, writer = await asyncio.open_connection("127.0.0.1", urlsplit(proxy.url).port)
        writer.write(b"GET http://example.test/ HTTP/1.1\r\n")
        await writer.drain()
        try:
            response = await asyncio.wait_for(reader.read(), 0.5)
            assert response.startswith(b"HTTP/1.1 403 Forbidden")
            assert proxy.requests == 0
        finally:
            writer.close()
            await writer.wait_closed()
