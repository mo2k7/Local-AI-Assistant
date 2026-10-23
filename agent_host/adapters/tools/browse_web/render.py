"""Short-lived, headless WebKit rendering confined to the SSRF proxy on macOS."""

from __future__ import annotations

import asyncio
import json
import os
import re
import secrets
import shlex
import sys
import tempfile
from contextlib import AsyncExitStack
from dataclasses import dataclass, field
from pathlib import Path
from typing import Any
from urllib.parse import urlsplit

import httpx

from agent_host.adapters.tools.browse_web.ssrf_proxy import (
    Connector,
    PolicyCheck,
    Resolver,
    SSRFProxy,
    connect_ip,
    resolve_doh,
)
from agent_host.contracts.types.errors import AdapterError


class RenderError(AdapterError):
    """Rendering failed or exceeded a safety/resource bound."""


@dataclass(frozen=True)
class RenderedPage:
    html: str
    url: str
    requests: int
    blocked: tuple[str, ...]
    redirects: tuple[dict[str, str], ...] = ()
    status_code: int = 200
    response_headers: dict[str, str] = field(default_factory=dict)


def _http_client(proxy: SSRFProxy) -> httpx.AsyncClient:
    return httpx.AsyncClient(
        proxy=httpx.Proxy(proxy.url, auth=(proxy.username, proxy.password)),
        verify=True,
        trust_env=False,
        follow_redirects=False,
        timeout=10,
        limits=httpx.Limits(max_connections=8, max_keepalive_connections=0),
    )


def should_render(raw_html: str, text: str) -> bool:
    shell = re.search(
        r'<(?:div|main)\b[^>]*\bid=["\'](?:root|app|__next)["\'][^>]*>\s*</', raw_html, re.I
    )
    noscript = re.search(
        r"<noscript\b[^>]*>.*?(?:javascript|enable|browser).*?</noscript>", raw_html, re.I | re.S
    )
    return len(text.strip()) < 200 or bool(shell or noscript)


def _sandbox_launcher(directory: Path, executable: str, port: int) -> Path:
    if sys.platform != "darwin" or not Path("/usr/bin/sandbox-exec").is_file():
        raise RenderError("Safe JavaScript rendering requires the macOS network sandbox")
    if not Path(executable).is_file():
        raise RenderError("WebKit is missing; run poetry run playwright install webkit")
    profile = directory / "network.sb"
    profile.write_text(
        "(version 1)\n(allow default)\n(deny network*)\n"
        f'(allow network-outbound (remote tcp "localhost:{port}"))\n'
    )
    launcher = directory / "webkit-proxy-only"
    launcher.write_text(
        "#!/bin/sh\nexec /usr/bin/sandbox-exec -f "
        + shlex.quote(str(profile))
        + " "
        + shlex.quote(executable)
        + ' "$@"\n'
    )
    launcher.chmod(0o700)
    return launcher


async def render_page(
    url: str,
    *,
    resolve: Resolver = resolve_doh,
    connect: Connector = connect_ip,
    timeout: float = 15,
    policy_check: PolicyCheck | None = None,
    headers: dict[str, str] | None = None,
    follow_redirects: bool = True,
    max_redirects: int = 5,
) -> RenderedPage:
    from playwright.async_api import Error as PlaywrightError, async_playwright

    browser: Any = None
    driver: Any = None
    manager: Any = None
    startup: asyncio.Task[Any] | None = None
    try:
        async with asyncio.timeout(min(15, max(0.01, timeout))):
            async with (
                SSRFProxy(resolve=resolve, connect=connect, timeout=timeout,
                          policy_check=policy_check) as proxy,
                AsyncExitStack() as resources,
            ):
                # Refuse unsafe entry URLs before launching any browser process.
                await proxy.check_url(url)
                client = await resources.enter_async_context(_http_client(proxy))
                with tempfile.TemporaryDirectory(prefix="ai-agent-render-") as temp:
                    manager = async_playwright()
                    startup = asyncio.create_task(manager.start())
                    driver = await asyncio.shield(startup)
                    port = urlsplit(proxy.url).port
                    assert port is not None
                    executable = _sandbox_launcher(Path(temp), driver.webkit.executable_path, port)
                    # Pass only OS/runtime configuration, never API keys or app secrets.
                    environment = {
                        key: value
                        for key, value in os.environ.items()
                        if key in {"PATH", "HOME", "TMPDIR", "LANG", "LC_ALL", "USER", "LOGNAME"}
                    }
                    browser = await driver.webkit.launch(
                        headless=True,
                        executable_path=str(executable),
                        proxy={
                            "server": proxy.url,
                            "bypass": "",
                        },
                        env=environment,
                    )
                    context = await browser.new_context(
                        accept_downloads=False,
                        service_workers="block",
                        permissions=[],
                        ignore_https_errors=False,
                        extra_http_headers=headers or {},
                    )
                    requests = 0
                    redirects: list[dict[str, str]] = []
                    documents: dict[str, tuple[int, dict[str, str]]] = {}
                    navigation_urls: list[str] = []
                    robot_headers: list[str] = []
                    fatal_errors: list[str] = []
                    body_bytes = 0

                    async def route_request(route: Any) -> None:
                        nonlocal requests, body_bytes
                        try:
                            if fatal_errors:
                                raise RenderError(fatal_errors[0])
                            if requests >= 60 or route.request.method not in {"GET", "HEAD"}:
                                raise RenderError("Renderer request or method budget exceeded")
                            requests += 1
                            target = route.request.url
                            navigation = (route.request.is_navigation_request()
                                          and route.request.frame == page.main_frame)
                            if navigation and navigation_urls:
                                if not follow_redirects or len(redirects) >= max_redirects:
                                    raise RenderError("Renderer redirect limit exceeded")
                                redirects.append(
                                    {"from": navigation_urls[-1], "to": target,
                                     "type": "javascript_navigation"}
                                )
                            await proxy.check_url(target)
                            # WebKit does NOT intercept redirected requests. Own the
                            # retrieval and refuse redirects before the browser sees
                            # them. Browser processes deliberately have no proxy
                            # credential, so any unintercepted traffic fails closed.
                            request_headers = {
                                key: value for key, value in route.request.headers.items()
                                if key.lower() not in {
                                    "host", "connection", "content-length", "proxy-authorization",
                                    "transfer-encoding", "cookie", "authorization",
                                }
                            }
                            request_headers["accept-encoding"] = "identity"
                            async with client.stream(route.request.method, target,
                                                     headers=request_headers) as fetched:
                                if 300 <= fetched.status_code < 400:
                                    reason = "Renderer HTTP redirects require static-page fallback"
                                    fatal_errors.append(reason)
                                    raise RenderError(reason)
                                if fetched.headers.get("content-encoding", "identity").lower() not in {
                                    "", "identity"
                                }:
                                    # Do not let decompression in Python or WebKit
                                    # turn a small wire response into an unbounded one.
                                    raise RenderError("Renderer refuses compressed responses")
                                data = bytearray()
                                async for chunk in fetched.aiter_raw(65536):
                                    body_bytes += len(chunk)
                                    if len(data) + len(chunk) > 4 * 1024**2 or body_bytes > 12 * 1024**2:
                                        raise RenderError("Rendered response exceeded byte budget")
                                    data.extend(chunk)
                                response_headers = dict(fetched.headers)
                                if navigation:
                                    navigation_urls.append(target)
                                    documents[target] = (fetched.status_code, response_headers)
                                    if response_headers.get("x-robots-tag"):
                                        robot_headers.append(response_headers["x-robots-tag"])
                                # HTTPX has removed transfer framing. Preserve MIME,
                                # CSP, CORS and crawler directives; recompute length.
                                for key in ("transfer-encoding", "content-encoding",
                                            "content-length", "connection", "set-cookie"):
                                    response_headers.pop(key, None)
                                await route.fulfill(status=fetched.status_code,
                                                    headers=response_headers, body=bytes(data))
                        except Exception as exc:
                            proxy.deny(str(exc))
                            try:
                                await route.abort("blockedbyclient")
                            except PlaywrightError:
                                pass  # The page may have closed during cancellation.

                    async def deny_socket(socket: Any) -> None:
                        proxy.deny("WebSockets are disabled for page extraction")
                        await socket.close(code=1008, reason="Read-only page extraction")

                    await context.route("**/*", route_request)
                    await context.route_web_socket("**/*", deny_socket)
                    document_key = "__agent_document_" + secrets.token_hex(16)
                    # Defense in depth; the OS sandbox also blocks non-proxy UDP/TCP.
                    # Capture the source before page scripts run. History API URL
                    # changes preserve this non-writable property; a real document
                    # navigation gets its own value and must have a fetched response.
                    await context.add_init_script(
                        "Object.defineProperty(window, " + json.dumps(document_key)
                        + ", {value: location.href, writable: false, configurable: false});"
                        + """
                        for (const key of ['RTCPeerConnection', 'webkitRTCPeerConnection']) {
                            Object.defineProperty(globalThis, key, {value: undefined, configurable: false});
                        }
                    """)
                    page = await context.new_page()

                    async def close_popup(popup: Any) -> None:
                        await popup.close()

                    context.on("page", close_popup)
                    try:
                        response = await page.goto(url, wait_until="domcontentloaded")
                    except PlaywrightError:
                        if fatal_errors:
                            raise RenderError(fatal_errors[0]) from None
                        raise
                    if response is None or response.status >= 400:
                        raise RenderError("Rendered navigation was blocked or failed")
                    try:
                        await page.wait_for_load_state("networkidle", timeout=2000)
                    except PlaywrightError:
                        pass  # Bounded settling: long polling must not stall extraction.
                    if fatal_errors:
                        raise RenderError(fatal_errors[0])
                    snapshot = await page.evaluate(
                        "key => ({html: document.documentElement.outerHTML.slice(0, 2000001),"
                        "url: location.href, source: window[key]})", document_key
                    )
                    html = snapshot.get("html")
                    if not isinstance(html, str) or len(html) > 2_000_000:
                        raise RenderError("Rendered DOM exceeded the 2 MB character limit")
                    final_url = str(snapshot.get("url", ""))
                    await proxy.check_url(final_url)
                    source_url = str(snapshot.get("source", "")).split("#", 1)[0]
                    document = documents.get(source_url)
                    if document is None or document[0] >= 400:
                        raise RenderError("Final rendered navigation was blocked or failed")
                    if final_url.split("#", 1)[0] != source_url:
                        redirects.append({"from": source_url, "to": final_url,
                                          "type": "same_document_navigation"})
                    status_code, response_headers = document
                    response_headers = dict(response_headers)
                    if robot_headers:
                        response_headers["x-robots-tag"] = ", ".join(robot_headers)
                    result = RenderedPage(
                        html, final_url, requests, tuple(proxy.blocked), tuple(redirects),
                        status_code, response_headers,
                    )
                    await browser.close()
                    browser = None
                    await driver.stop()
                    driver = None
                    return result
    except TimeoutError as exc:
        raise RenderError("JavaScript rendering timed out") from exc
    except RenderError:
        raise
    except Exception as exc:
        raise RenderError(f"JavaScript rendering failed: {type(exc).__name__}") from exc
    finally:
        # Cleanup also runs after cancellation; the proxy rejects late traffic.
        if browser is not None:
            try:
                await asyncio.wait_for(browser.close(), 1)
            except Exception:
                pass
        if manager is not None:
            # Cancellation may occur while start() is awaiting driver initialization,
            # before `driver` is assigned. Own the manager from before that await.
            if startup is not None and not startup.done():
                try:
                    await asyncio.wait_for(asyncio.shield(startup), 0.75)
                except Exception:
                    pass
            try:
                await asyncio.wait_for(manager.__aexit__(None, None, None), 0.75)
            except Exception:
                # Last-resort cleanup for a broken startup/pipe. Playwright does not
                # expose the driver process publicly; only this failure path uses
                # its transport handle, never another request's process.
                connection = getattr(manager, "_connection", None)
                transport = getattr(connection, "_transport", None)
                process = getattr(transport, "_proc", None)
                if process is not None and process.returncode is None:
                    process.kill()
                    try:
                        await asyncio.wait_for(process.wait(), 0.25)
                    except Exception:
                        pass
            if startup is not None:
                if not startup.done():
                    startup.cancel()
                await asyncio.gather(startup, return_exceptions=True)
