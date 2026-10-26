"""Ephemeral, authenticated HTTP/CONNECT proxy with vetted numeric-IP dialing.

TLS stays end-to-end with the renderer's HTTP client. Tunnel bytes are capped
here; that client enforces per-URL policy and refuses redirects before fulfillment.
"""

from __future__ import annotations

import asyncio
import base64
import hmac
import ipaddress
import secrets
import socket
import time
from collections.abc import Awaitable, Callable
from functools import partial
from typing import Any
from urllib.parse import urlsplit, urlunsplit

from agent_host.adapters.tools.browse_web import dns
from agent_host.adapters.tools.browse_web.security import (
    URLSecurityViolation,
    _is_cloud_metadata_ip,
    _is_private_or_reserved_ip,
    _validate_url_structure,
)

Resolver = Callable[[str, int], Awaitable[list[str]]]
Connector = Callable[[str, int], Awaitable[tuple[asyncio.StreamReader, asyncio.StreamWriter]]]
PolicyCheck = Callable[[str], Awaitable[None]]


async def resolve_doh(host: str, port: int) -> list[str]:
    cached = dns._dns_cache.get(host, port)
    if cached:
        return cached  # Every cached address is revalidated by the proxy.
    loop = asyncio.get_running_loop()
    # Use the existing bounded executor, never asyncio's shutdown-waiting pool.
    result = await asyncio.wait_for(
        loop.run_in_executor(dns._dns_cache.executor, dns._doh_resolver.resolve, host, port), 5
    )
    if not result:
        raise URLSecurityViolation("Renderer DNS-over-HTTPS resolution unavailable")
    return result


async def connect_ip(ip: str, port: int) -> tuple[asyncio.StreamReader, asyncio.StreamWriter]:
    family = socket.AF_INET6 if ":" in ip else socket.AF_INET
    return await asyncio.open_connection(ip, port, family=family, flags=socket.AI_NUMERICHOST)


class SSRFProxy:
    MAX_CONNECTIONS = 32
    HEADER_TIMEOUT_SECONDS = 2.0

    def __init__(
        self,
        *,
        resolve: Resolver = resolve_doh,
        connect: Connector = connect_ip,
        max_requests: int = 60,
        max_bytes: int = 4 * 1024 * 1024,
        total_bytes: int = 12 * 1024 * 1024,
        timeout: float = 15,
        policy_check: PolicyCheck | None = None,
    ):
        self.resolve = resolve
        self.connect = connect
        self.policy_check = policy_check
        self.max_requests = min(60, max(1, max_requests))
        self.max_bytes = min(4 * 1024 * 1024, max(1, max_bytes))
        self.total_limit = min(12 * 1024 * 1024, max(1, total_bytes))
        self.bytes_used = 0
        self.requests = 0
        self.deadline = time.monotonic() + min(15, timeout)
        self.username = secrets.token_hex(16)
        self.password = secrets.token_hex(24)
        encoded = base64.b64encode(f"{self.username}:{self.password}".encode()).decode()
        self.authorization = f"Basic {encoded}"
        self.url = ""
        self.blocked: list[str] = []
        self._loop: asyncio.AbstractEventLoop | None = None
        self._listener: socket.socket | None = None
        self._listener_error: Exception | None = None
        self._tasks: set[asyncio.Task[Any]] = set()

    async def __aenter__(self) -> SSRFProxy:
        if self._listener is not None:
            raise RuntimeError("Proxy is already running")
        self._loop = asyncio.get_running_loop()
        self._listener_error = None
        listener = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
        try:
            listener.setblocking(False)
            listener.bind(("127.0.0.1", 0))
            listener.listen(100)
            port = listener.getsockname()[1]
            self._listener = listener
            self._loop.add_reader(listener.fileno(), self._accept_ready)
        except BaseException:
            if self._listener is listener:
                self._close_listener()
            else:
                listener.close()
            raise
        self.url = f"http://127.0.0.1:{port}"
        return self

    def _close_listener(self) -> None:
        listener, self._listener = self._listener, None
        if listener is None:
            return
        try:
            if self._loop is not None and listener.fileno() >= 0:
                self._loop.remove_reader(listener.fileno())
        finally:
            listener.close()

    def _accept_ready(self) -> None:
        listener, loop = self._listener, self._loop
        if listener is None or loop is None:
            return
        # Accept and register ownership in the same event-loop turn. asyncio's
        # Server can otherwise close between accept and transport registration.
        for _ in range(100):
            try:
                connection, _address = listener.accept()
            except (BlockingIOError, InterruptedError):
                return
            except OSError as exc:
                self._listener_error = exc
                self._close_listener()
                return
            # Register the bound before scheduling: unauthenticated slow peers
            # must not create a task/socket for every accepted connection.
            if len(self._tasks) >= self.MAX_CONNECTIONS:
                connection.close()
                continue
            try:
                connection.setblocking(False)
                coroutine = self._serve_connection(connection)
                try:
                    task = loop.create_task(coroutine)
                except BaseException:
                    coroutine.close()
                    raise
            except Exception as exc:
                connection.close()
                self._listener_error = exc
                self._close_listener()
                return
            except BaseException:
                connection.close()
                self._close_listener()
                raise
            self._tasks.add(task)
            task.add_done_callback(partial(self._connection_finished, connection=connection))

    def _connection_finished(self, task: asyncio.Task[Any], connection: socket.socket) -> None:
        # A cancelled task might never start its coroutine, so its finally block
        # alone cannot own cleanup of the accepted socket.
        connection.close()
        self._tasks.discard(task)
        if not task.cancelled() and (error := task.exception()) is not None:
            assert self._loop is not None
            self._loop.call_exception_handler({
                "message": "SSRF proxy client failed", "exception": error, "task": task,
            })

    async def _serve_connection(self, connection: socket.socket) -> None:
        reader, writer = await asyncio.open_connection(sock=connection, limit=16384)
        await self._handle(reader, writer)

    async def __aexit__(self, *_: object) -> None:
        self._close_listener()
        tasks = tuple(self._tasks)
        for task in tasks:
            task.cancel()
        await asyncio.gather(*tasks, return_exceptions=True)
        error, self._listener_error = self._listener_error, None
        if error is not None:
            raise error

    def deny(self, reason: str) -> None:
        if len(self.blocked) < 60:
            self.blocked.append(reason[:300])

    async def check_url(self, url: str, *, policy: bool = True) -> tuple[str, int, list[str]]:
        if any(ord(char) < 32 or ord(char) == 127 for char in url) or "\\" in url:
            raise URLSecurityViolation("Invalid URL characters")
        scheme, host, _path, port = _validate_url_structure(url)
        port = port or (443 if scheme == "https" else 80)
        try:
            literal = ipaddress.ip_address(host)
        except ValueError:
            ips = await self.resolve(host, port)
        else:
            ips = [str(literal)]
        if not ips:
            raise URLSecurityViolation("DNS returned no addresses")
        for ip in ips:
            if (
                _is_private_or_reserved_ip(ip)
                or _is_cloud_metadata_ip(ip)
                or not ipaddress.ip_address(ip).is_global
            ):
                raise URLSecurityViolation("Private, reserved or metadata address blocked")
        if policy and self.policy_check:
            await self.policy_check(url)
        return host, port, list(dict.fromkeys(ips))

    async def _relay(
        self, reader: asyncio.StreamReader, writer: asyncio.StreamWriter, used: list[int]
    ) -> None:
        while chunk := await reader.read(65536):
            remaining = min(self.max_bytes - used[0], self.total_limit - self.bytes_used)
            if remaining <= 0:
                raise URLSecurityViolation("Rendered response exceeded byte budget")
            sent = chunk[:remaining]
            used[0] += len(sent)
            self.bytes_used += len(sent)
            writer.write(sent)
            await writer.drain()
            if len(sent) != len(chunk):
                raise URLSecurityViolation("Rendered response exceeded byte budget")

    async def _handle(self, reader: asyncio.StreamReader, writer: asyncio.StreamWriter) -> None:
        upstream: asyncio.StreamWriter | None = None
        replied = False
        try:
            async with asyncio.timeout(max(0.01, self.deadline - time.monotonic())):
                header = await asyncio.wait_for(
                    reader.readuntil(b"\r\n\r\n"), timeout=self.HEADER_TIMEOUT_SECONDS,
                )
                if len(header) > 16384:
                    raise URLSecurityViolation("Proxy headers too large")
                lines = header.decode("ascii").split("\r\n")
                method, target, version = lines[0].split(" ")
                if version not in {"HTTP/1.0", "HTTP/1.1"}:
                    raise URLSecurityViolation("Unsupported proxy protocol")
                headers: dict[str, str] = {}
                for line in lines[1:]:
                    if not line:
                        continue
                    key, value = line.split(":", 1)
                    key = key.lower()
                    if key in headers or not key or any(c.isspace() for c in key):
                        raise URLSecurityViolation("Ambiguous proxy headers")
                    headers[key] = value.strip()
                if not hmac.compare_digest(
                    headers.get("proxy-authorization", ""), self.authorization
                ):
                    # 403 without a challenge, never 407 + Proxy-Authenticate: WebKit answers
                    # a challenge by showing the owner a system proxy-password dialog. Only the
                    # retrieval client holds the credential, and it sends it pre-emptively.
                    writer.write(
                        b"HTTP/1.1 403 Forbidden\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
                    )
                    replied = True
                    await writer.drain()
                    return
                self.requests += 1
                if self.requests > self.max_requests:
                    raise URLSecurityViolation("Renderer request budget exceeded")
                if method not in {"GET", "HEAD", "CONNECT"}:
                    raise URLSecurityViolation("Renderer permits retrieval requests only")
                if "transfer-encoding" in headers or headers.get("content-length", "0") != "0":
                    raise URLSecurityViolation("Proxy request bodies are forbidden")
                url = "https://" + target if method == "CONNECT" else target
                parsed = urlsplit(url)
                if (method == "CONNECT" and (parsed.path or parsed.query or parsed.fragment)) or (
                    method != "CONNECT" and parsed.scheme != "http"
                ):
                    raise URLSecurityViolation("Invalid proxy request target")
                host, port, ips = await self.check_url(url, policy=method != "CONNECT")
                # CONNECT has no path; the credential-owning HTTP client checks
                # each full URL and refuses redirects. WebKit has no credential.
                # Never call open_connection with the hostname a second time.
                remote, upstream = await asyncio.wait_for(self.connect(ips[0], port), 5)
                assert upstream is not None
                used = [0]
                if method == "CONNECT":
                    writer.write(b"HTTP/1.1 200 Connection Established\r\n\r\n")
                    replied = True
                    await writer.drain()
                    relays = [
                        asyncio.create_task(self._relay(reader, upstream, used)),
                        asyncio.create_task(self._relay(remote, writer, used)),
                    ]
                    try:
                        done, _ = await asyncio.wait(relays, return_when=asyncio.FIRST_COMPLETED)
                        for relay in done:
                            relay.result()
                    finally:
                        for relay in relays:
                            relay.cancel()
                        await asyncio.gather(*relays, return_exceptions=True)
                else:
                    authority = f"[{host}]" if ":" in host else host
                    if port != 80:
                        authority += f":{port}"
                    path = urlunsplit(("", "", parsed.path or "/", parsed.query, ""))
                    outgoing = [
                        f"{method} {path} HTTP/1.1",
                        f"Host: {authority}",
                        "Connection: close",
                        "Accept-Encoding: identity",
                    ]
                    connection_tokens = {
                        s.strip().lower() for s in headers.get("connection", "").split(",")
                    }
                    excluded = {
                        "host",
                        "connection",
                        "proxy-connection",
                        "proxy-authorization",
                        "accept-encoding",
                        "keep-alive",
                        "upgrade",
                        "te",
                        "trailer",
                    } | connection_tokens
                    outgoing.extend(
                        f"{key}: {value}" for key, value in headers.items() if key not in excluded
                    )
                    upstream.write(("\r\n".join(outgoing) + "\r\n\r\n").encode("ascii"))
                    await upstream.drain()
                    replied = True
                    await self._relay(remote, writer, used)
        except (
            URLSecurityViolation,
            ValueError,
            UnicodeError,
            TimeoutError,
            OSError,
            asyncio.LimitOverrunError,
        ) as exc:
            self.deny(str(exc))
            if not replied:
                writer.write(
                    b"HTTP/1.1 403 Forbidden\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
                )
                try:
                    await writer.drain()
                except OSError:
                    pass
        except asyncio.IncompleteReadError:
            pass
        finally:
            if upstream:
                upstream.close()
            writer.close()
            try:
                await writer.wait_closed()
            except OSError:
                pass
