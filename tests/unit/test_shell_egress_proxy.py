"""Host-scoped terminal egress: real loopback sockets and injected public DNS/dialing."""

from __future__ import annotations

import asyncio
import base64
from urllib.parse import urlsplit

import pytest

from agent_host.adapters.tools.shell.classifier import infer_network_hosts
from agent_host.adapters.tools.shell.egress_proxy import EgressProxy, PROXY_ENV_KEYS
from agent_host.adapters.tools.shell.redact import redact

PUBLIC = "93.184.215.14"


async def request(handle, target: str, *, method: str = "GET", authorized: bool = True):
    endpoint = urlsplit(handle.url)
    reader, writer = await asyncio.open_connection("127.0.0.1", endpoint.port)
    credential = base64.b64encode(f"{endpoint.username}:{endpoint.password}".encode()).decode()
    auth = f"Proxy-Authorization: Basic {credential}\r\n" if authorized else ""
    writer.write(f"{method} {target} HTTP/1.1\r\nHost: ignored.test\r\n{auth}\r\n".encode())
    await writer.drain()
    try:
        return await asyncio.wait_for(reader.read(), 2)
    finally:
        writer.close()
        await writer.wait_closed()


@pytest.mark.asyncio
async def test_allowed_host_is_dialed_by_vetted_numeric_ip_and_auth_is_not_forwarded():
    received = []
    dials = []

    async def origin(reader, writer):
        received.append(await reader.readuntil(b"\r\n\r\n"))
        writer.write(b"HTTP/1.1 200 OK\r\nContent-Length: 2\r\nConnection: close\r\n\r\nok")
        await writer.drain()
        writer.close()
        await writer.wait_closed()

    server = await asyncio.start_server(origin, "127.0.0.1", 0)
    port = server.sockets[0].getsockname()[1]

    async def resolve(host, requested_port):
        assert (host, requested_port) == ("pypi.org", 80)
        return [PUBLIC]

    async def connect(ip, requested_port):
        dials.append((ip, requested_port))
        assert ip == PUBLIC
        return await asyncio.open_connection("127.0.0.1", port)

    handle = await EgressProxy(resolve=resolve, connect=connect).start(
        frozenset({"pypi.org"}), run_id="test")
    try:
        response = await request(handle, "http://pypi.org/simple/")
        assert response.endswith(b"\r\n\r\nok")
        assert dials == [(PUBLIC, 80)]
        assert b"Host: pypi.org\r\n" in received[0]
        assert b"proxy-authorization" not in received[0].lower()
        assert urlsplit(handle.url).password.encode() not in received[0]
        assert set(handle.env()) == set(PROXY_ENV_KEYS) == {
            "HTTPS_PROXY", "HTTP_PROXY", "ALL_PROXY", "https_proxy", "http_proxy",
            "npm_config_proxy", "npm_config_https_proxy", "PIP_PROXY",
        }
        assert set(handle.env().values()) == {handle.url}
    finally:
        await handle.close()
        server.close()
        await server.wait_closed()
    with pytest.raises(OSError):
        await asyncio.open_connection("127.0.0.1", urlsplit(handle.url).port)


@pytest.mark.asyncio
@pytest.mark.parametrize("method,target", [
    ("GET", "http://not-approved.test/"),
    ("CONNECT", "not-approved.test:443"),
    ("GET", "http://pypi.org.attacker.test/"),
])
async def test_host_denied_before_dns_even_for_connect(method: str, target: str):
    calls = []

    async def resolve(host, port):
        calls.append((host, port))
        return [PUBLIC]

    handle = await EgressProxy(resolve=resolve).start(frozenset({"pypi.org"}), run_id="blocked")
    try:
        result = await request(handle, target, method=method)
        assert result.startswith(b"HTTP/1.1 403")
        assert calls == []
        assert b"407" not in result and b"proxy-authenticate" not in result.lower()
    finally:
        await handle.close()


@pytest.mark.asyncio
@pytest.mark.parametrize("answers", [
    ["127.0.0.1"], ["::1"], ["169.254.169.254"], ["10.0.0.1"],
    ["::ffff:127.0.0.1"], [PUBLIC, "192.168.1.2"], [],
])
async def test_allowed_host_with_any_private_dns_answer_is_refused(answers):
    dials = []

    async def resolve(_host, _port):
        return answers

    async def connect(ip, port):
        dials.append((ip, port))
        raise AssertionError("private DNS must never reach the connector")

    handle = await EgressProxy(resolve=resolve, connect=connect).start(
        frozenset({"pypi.org"}), run_id="private")
    try:
        assert (await request(handle, "pypi.org:443", method="CONNECT")).startswith(b"HTTP/1.1 403")
        assert not dials
    finally:
        await handle.close()


@pytest.mark.asyncio
async def test_no_credential_returns_403_without_a_password_challenge_or_dns():
    async def forbidden(*_args):
        raise AssertionError("unauthenticated request reached DNS")

    handle = await EgressProxy(resolve=forbidden).start(frozenset({"pypi.org"}), run_id="auth")
    try:
        response = await request(handle, "http://pypi.org/", authorized=False)
        assert response.startswith(b"HTTP/1.1 403")
        assert b"407" not in response and b"proxy-authenticate" not in response.lower()
    finally:
        await handle.close()


@pytest.mark.asyncio
async def test_close_cancels_idle_connections_and_is_idempotent():
    handle = await EgressProxy().start(frozenset({"pypi.org"}), run_id="idle")
    reader, writer = await asyncio.open_connection("127.0.0.1", urlsplit(handle.url).port)
    try:
        await asyncio.wait_for(handle.close(), 1)
        assert await asyncio.wait_for(reader.read(), 1) == b""
        await handle.close()
        assert handle.closed
    finally:
        writer.close()
        await writer.wait_closed()


@pytest.mark.parametrize("command,hosts", [
    ("pip install example", {"pypi.org", "files.pythonhosted.org"}),
    ("uv sync", {"pypi.org", "files.pythonhosted.org"}),
    ("npm ci", {"registry.npmjs.org"}),
    ("pnpm install", {"registry.npmjs.org"}),
    ("yarn install", {"registry.npmjs.org"}),
    ("cargo fetch", {"crates.io", "static.crates.io", "index.crates.io"}),
    ("go mod download", {"proxy.golang.org", "sum.golang.org"}),
    ("brew install example", {"formulae.brew.sh", "ghcr.io"}),
    ("git clone https://example.org/repo.git repo", {"example.org"}),
    ("curl -L https://EXAMPLE.org/path", {"example.org"}),
    ("wget https://example.org/a https://cdn.example.org/b", {"example.org", "cdn.example.org"}),
    ("cd project && pip install example", {"pypi.org", "files.pythonhosted.org"}),
])
def test_network_host_inference_is_exact(command, hosts):
    assert infer_network_hosts(command) == frozenset(hosts)


@pytest.mark.parametrize("command", [
    "ssh example.org uptime", "git fetch origin", "curl $TARGET", "curl $(cat target)",
    "curl https://user:password@example.org/", "curl file:///tmp/x", "python3 -m http.server",
])
def test_unsupported_or_ambiguous_network_scope_is_unknown(command):
    assert infer_network_hosts(command) is None


def test_proxy_password_is_redacted_even_when_printed_without_its_url():
    token = "aia-proxy-" + "a" * 48
    assert token not in redact(token)
    assert token not in redact(f"http://shell:{token}@127.0.0.1:12345")

@pytest.mark.asyncio
async def test_connect_tunnel_is_opaque_bidirectional_and_close_revokes_active_connection():
    finished = asyncio.Event()

    async def echo(reader, writer):
        try:
            while data := await reader.read(1024):
                writer.write(data)
                await writer.drain()
        finally:
            writer.close()
            await writer.wait_closed()
            finished.set()

    origin = await asyncio.start_server(echo, "127.0.0.1", 0)

    async def resolve(host, port):
        assert (host, port) == ("pypi.org", 443)
        return [PUBLIC]

    async def connect(ip, port):
        assert (ip, port) == (PUBLIC, 443)
        return await asyncio.open_connection("127.0.0.1", origin.sockets[0].getsockname()[1])

    handle = await EgressProxy(resolve=resolve, connect=connect).start(frozenset({"pypi.org"}), run_id="tunnel")
    reader, writer = await asyncio.open_connection("127.0.0.1", handle.port)
    endpoint = urlsplit(handle.url)
    auth = base64.b64encode(f"{endpoint.username}:{endpoint.password}".encode()).decode()
    try:
        writer.write(f"CONNECT pypi.org:443 HTTP/1.1\r\nProxy-Authorization: Basic {auth}\r\n\r\n".encode())
        await writer.drain()
        assert b"200 Connection Established" in await asyncio.wait_for(reader.readuntil(b"\r\n\r\n"), 1)
        writer.write(b"opaque tunnel payload")
        await writer.drain()
        assert await asyncio.wait_for(reader.readexactly(21), 1) == b"opaque tunnel payload"
        await handle.close()
        assert await asyncio.wait_for(reader.read(), 1) == b""
        await asyncio.wait_for(finished.wait(), 1)
        assert not handle._proxy._tasks
    finally:
        await handle.close()
        writer.close()
        await writer.wait_closed()
        origin.close()
        await origin.wait_closed()


@pytest.mark.asyncio
async def test_dns_is_revalidated_for_each_connection_not_cached_as_a_scope_grant():
    answers = iter([[PUBLIC], ["127.0.0.1"]])
    dials = []

    async def resolve(*args):
        return next(answers)

    async def connect(ip, port):
        dials.append((ip, port))
        raise OSError("test connector refuses, without making any external connection")

    handle = await EgressProxy(resolve=resolve, connect=connect).start(frozenset({"pypi.org"}), run_id="rebind")
    try:
        assert (await request(handle, "http://pypi.org/first")).startswith(b"HTTP/1.1 403")
        assert (await request(handle, "http://pypi.org/second")).startswith(b"HTTP/1.1 403")
        assert dials == [(PUBLIC, 80)]
    finally:
        await handle.close()

@pytest.mark.asyncio
async def test_ipv6_loopback_at_same_port_is_reserved_for_the_capability_lifetime():
    # Seatbelt accepts only localhost, not 127.0.0.1, and permits ::1 on that port too.
    # Reserve it so an unrelated IPv6 service cannot occupy the kernel-allowed endpoint.
    import socket
    handle = await EgressProxy().start(frozenset({"pypi.org"}), run_id="dual-loopback")
    try:
        with socket.socket(socket.AF_INET6, socket.SOCK_STREAM) as other:
            with pytest.raises(OSError):
                other.bind(("::1", handle.port))
    finally:
        await handle.close()
    with socket.socket(socket.AF_INET6, socket.SOCK_STREAM) as after:
        after.bind(("::1", handle.port))

@pytest.mark.asyncio
async def test_ipv6_reservation_failure_closes_the_already_created_ipv4_listener(monkeypatch):
    from agent_host.adapters.tools.shell import egress_proxy as module
    entered = []
    enter = module._ScopedProxy.__aenter__
    real_socket = module.socket.socket

    async def record(self):
        result = await enter(self)
        entered.append(self)
        return result

    def fail_ipv6(family=module.socket.AF_INET, *args, **kwargs):
        if family == module.socket.AF_INET6:
            raise OSError("test IPv6 unavailable")
        return real_socket(family, *args, **kwargs)

    monkeypatch.setattr(module._ScopedProxy, "__aenter__", record)
    monkeypatch.setattr(module.socket, "socket", fail_ipv6)
    try:
        with pytest.raises(OSError):
            await EgressProxy().start(frozenset({"pypi.org"}), run_id="ipv6-failure")
        assert entered[0]._listener is None
        assert not entered[0]._tasks
    finally:
        for proxy in entered:
            await proxy.__aexit__(None, None, None)
