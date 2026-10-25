"""Per-run authenticated egress, reusing browse_web's DNS and SSRF transport.

The native sandbox permits only this loopback port. The proxy checks exact hosts
before DNS, including CONNECT, then the shared implementation vets every address
and dials a numeric IP. CONNECT is opaque end-to-end TLS, not HTTP/SNI inspection.
"""

from __future__ import annotations

import asyncio
import base64
import math
import re
import secrets
import socket
from typing import Any
from urllib.parse import urlsplit

from agent_host.adapters.tools.browse_web.security import (
    URLSecurityViolation,
    _validate_url_structure,
)
from agent_host.adapters.tools.browse_web.ssrf_proxy import (
    Connector,
    Resolver,
    SSRFProxy,
    connect_ip,
    resolve_doh,
)

PROXY_ENV_KEYS = (
    "HTTPS_PROXY", "HTTP_PROXY", "ALL_PROXY", "https_proxy", "http_proxy",
    "npm_config_proxy", "npm_config_https_proxy", "PIP_PROXY",
)
PROXY_TOKEN_PREFIX = "aia-proxy-"
MAX_HOSTS = 32
MAX_REQUESTS = 512
MAX_CONNECTION_BYTES = 128 * 1024 * 1024
MAX_TOTAL_BYTES = 512 * 1024 * 1024
CONNECTION_TIMEOUT_S = 120
_HOST = re.compile(r"[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?(?:\.[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?)*")


def normalise_host(host: str) -> str:
    """Exact ASCII DNS name, no wildcard, credentials, URL, or ambiguous spelling."""
    name = host.lower().removesuffix(".")
    if len(name) > 253 or _HOST.fullmatch(name) is None:
        raise ValueError("Unsupported network hostname")
    return name


class _ScopedProxy(SSRFProxy):
    def __init__(self, hosts: frozenset[str], *, resolve: Resolver, connect: Connector):
        super().__init__(resolve=resolve, connect=connect)
        self.hosts = hosts
        # Package downloads have separate, bounded budgets. Browser defaults stay intact.
        self.max_requests = MAX_REQUESTS
        self.max_bytes = MAX_CONNECTION_BYTES
        self.total_limit = MAX_TOTAL_BYTES
        self.deadline = math.inf  # Lifetime is owned by the run/job; each connection is timed below.
        self.username = "shell"
        self.password = PROXY_TOKEN_PREFIX + secrets.token_hex(24)
        self.authorization = "Basic " + base64.b64encode(
            f"{self.username}:{self.password}".encode()).decode()
        self._paused = False

    async def check_url(self, url: str, *, policy: bool = True) -> tuple[str, int, list[str]]:
        # The base renderer proxy skips its per-URL policy for CONNECT. Host scope must
        # run unconditionally and before even consulting DNS for an unapproved host.
        _, host, _, _ = _validate_url_structure(url)
        if normalise_host(host) not in self.hosts:
            raise URLSecurityViolation("Destination host was not approved")
        return await super().check_url(url, policy=policy)

    async def _handle(self, reader: asyncio.StreamReader, writer: asyncio.StreamWriter) -> None:
        try:
            async with asyncio.timeout(CONNECTION_TIMEOUT_S):
                await super()._handle(reader, writer)
        except TimeoutError:
            self.deny("Proxy connection time budget exceeded")

    def _pause(self) -> None:
        if not self._paused and self._listener is not None and self._loop is not None:
            self._loop.remove_reader(self._listener.fileno())
            self._paused = True

    def _accept_ready(self) -> None:
        # The reused accept loop accepts at most 100 per turn. Pausing at 32 bounds
        # registered connections to 131, including unauthenticated/idle clients.
        if len(self._tasks) >= 32:
            self._pause()
            return
        super()._accept_ready()
        if len(self._tasks) >= 32:
            self._pause()

    def _connection_finished(self, task: asyncio.Task[Any], connection: socket.socket) -> None:
        super()._connection_finished(task, connection)
        if self._paused and len(self._tasks) < 32 and self._listener is not None:
            assert self._loop is not None
            try:
                self._loop.add_reader(self._listener.fileno(), self._accept_ready)
                self._paused = False
            except Exception as exc:
                self._listener_error = exc
                self._close_listener()


class ProxyHandle:
    """No secret-bearing repr. Closing the listener is synchronous; close drains clients."""

    def __init__(self, proxy: _ScopedProxy, run_id: str, ipv6_reservation: socket.socket):
        self._proxy = proxy
        self._ipv6_reservation = ipv6_reservation
        self.run_id = run_id
        endpoint = urlsplit(proxy.url)
        assert endpoint.port is not None
        self.port = endpoint.port
        self.url = f"http://shell:{proxy.password}@127.0.0.1:{self.port}"
        self.closed = False

    def env(self) -> dict[str, str]:
        return dict.fromkeys(PROXY_ENV_KEYS, self.url)

    @property
    def blocked(self) -> bool:
        return bool(self._proxy.blocked)

    def close_now(self) -> None:
        self.closed = True
        self._proxy._close_listener()
        self._ipv6_reservation.close()
        for task in tuple(self._proxy._tasks):
            task.cancel()

    async def close(self) -> None:
        self.close_now()
        await self._proxy.__aexit__(None, None, None)


class EgressProxy:
    """Factory; injected resolver/connector are for local-origin tests only."""

    def __init__(self, *, resolve: Resolver = resolve_doh, connect: Connector = connect_ip):
        self.resolve = resolve
        self.connect = connect

    async def start(self, allowed_hosts: frozenset[str], *, run_id: str) -> ProxyHandle:
        if not allowed_hosts or len(allowed_hosts) > MAX_HOSTS:
            raise ValueError("A bounded, nonempty host scope is required")
        hosts = frozenset(normalise_host(host) for host in allowed_hosts)
        proxy = _ScopedProxy(hosts, resolve=self.resolve, connect=self.connect)
        await proxy.__aenter__()
        reservation: socket.socket | None = None
        try:
            reservation = socket.socket(socket.AF_INET6, socket.SOCK_STREAM)
            # Seatbelt's localhost rule also allows ::1. Reserve without listening:
            # only the authenticated IPv4 endpoint can accept connections at this port.
            reservation.setsockopt(socket.IPPROTO_IPV6, socket.IPV6_V6ONLY, 1)
            reservation.bind(("::1", urlsplit(proxy.url).port))
            return ProxyHandle(proxy, run_id, reservation)
        except BaseException:
            if reservation is not None:
                reservation.close()
            await proxy.__aexit__(None, None, None)
            raise
