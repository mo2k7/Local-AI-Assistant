"""Short-lived, headless WebKit rendering confined to the SSRF proxy on macOS."""

from __future__ import annotations

import asyncio
import functools
import json
import logging
import os
import re
import secrets
import shlex
import sys
import tempfile
import threading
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

logger = logging.getLogger(__name__)

# Shared across the separate event loops used by concurrent extraction workers.
_RENDER_SLOTS = threading.BoundedSemaphore(2)
#: How long cleanup waits for a cancelled driver start before giving it up.
_STARTUP_GIVE_UP_S = 2.0


def _driver_process(manager: Any) -> Any:
    """The Playwright driver's subprocess, reached through its connection's transport
    (Playwright has no public kill; tests pin this path), or None."""
    connection = getattr(manager, "_connection", None)
    transport = getattr(connection, "_transport", None)
    return getattr(transport, "_proc", None)


class RenderError(AdapterError):
    """Rendering failed or exceeded a safety/resource bound."""


# Containment of page egress (honest scope): every HTTP(S) request is routed and
# fetched by our proxy-authenticated client, the browser itself holds no proxy
# credential (unrouted traffic fails closed with a challenge-free 403), and WebSockets are refused by
# route. `sandbox-exec` wraps only the launcher's own process tree: WebKit's
# networking and web-content XPC services are started by launchd and are NOT
# confined by it. So APIs that open sockets directly (WebRTC/STUN/TURN, WebTransport,
# WebSocket, workers) are removed from every page realm by an init script, and a
# capability canary verifies that before each render, failing closed.
_SCRUBBED_GLOBALS: tuple[str, ...] = (
    "RTCPeerConnection", "webkitRTCPeerConnection", "RTCDataChannel", "RTCRtpSender",
    "RTCRtpReceiver", "RTCRtpTransceiver", "RTCIceTransport", "RTCDtlsTransport",
    "RTCSctpTransport", "RTCIceCandidate", "RTCSessionDescription", "RTCCertificate",
    "RTCDTMFSender", "WebTransport", "WebSocket", "WebSocketStream", "SharedWorker", "Worker",
    "ServiceWorker", "ServiceWorkerContainer", "ServiceWorkerRegistration",
)
# Any global whose name looks network-capable is removed too (and is never allowed).
_SCRUBBED_PATTERN = (
    r"^(?:webkit)?RTC|PeerConnection|^WebTransport|^WebSocket|Worker$|^ServiceWorker|Socket$"
)
_ALLOWLIST_PATH = Path(__file__).with_name("webkit_globals.json")


@functools.lru_cache(maxsize=1)
def _allowlist() -> dict[str, Any]:
    data: dict[str, Any] = json.loads(_ALLOWLIST_PATH.read_text())
    return data


def _allowed_globals() -> frozenset[str]:
    """Reviewed page globals of the bundled WebKit (scripts/webkit_globals_allowlist.py)."""
    return frozenset(_allowlist()["window"])


def _allowed_navigator() -> frozenset[str]:
    return frozenset(_allowlist()["navigator"])


def _scrub_script() -> str:
    """Runs before page code in every frame and popup (Playwright init script)."""
    return (
        "(() => {\n"
        f"  const names = new Set({json.dumps(list(_SCRUBBED_GLOBALS))});\n"
        f"  const capable = new RegExp({json.dumps(_SCRUBBED_PATTERN)});\n"
        """  for (const name of Object.getOwnPropertyNames(globalThis)) {
    if (capable.test(name)) names.add(name);
  }
  const lock = (target, name, value) => {
    try {
      Object.defineProperty(target, name, {
        value, writable: false, configurable: false, enumerable: false,
      });
    } catch (error) {}  // The canary reports anything that stays reachable.
  };
  for (const name of names) lock(globalThis, name, undefined);
  if (typeof Navigator === 'function' && 'serviceWorker' in Navigator.prototype) {
    lock(Navigator.prototype, 'serviceWorker', undefined);
  }
  lock(globalThis, 'open', function open() { return null; });
})();
"""
    )


_CANARY = """([allowed, allowedNavigator, pattern, scrubbed]) => {
  const ok = new Set(allowed), okNavigator = new Set(allowedNavigator);
  const capable = new RegExp(pattern);
  const frame = document.createElement('iframe');
  document.documentElement.appendChild(frame);
  const unexpected = new Set();
  for (const realm of [window, frame.contentWindow]) {
    for (const name of Object.getOwnPropertyNames(realm)) {
      if (/^[0-9]+$/.test(name) || /^__(agent_document_|playwright|pw)/.test(name)) continue;
      let value = null;
      try { value = realm[name]; } catch (error) {}
      if (value === undefined) continue;
      if (!ok.has(name) || capable.test(name)) unexpected.add(name);
    }
    for (const name of scrubbed) {
      try { if (realm[name] !== undefined) unexpected.add(name); } catch (error) {}
    }
    const proto = realm.Navigator && realm.Navigator.prototype;
    for (const name of proto ? Object.getOwnPropertyNames(proto) : []) {
      const descriptor = Object.getOwnPropertyDescriptor(proto, name);
      if ('value' in descriptor && descriptor.value === undefined) continue;
      if (!okNavigator.has(name)) unexpected.add('navigator.' + name);
    }
    try {
      if (realm.navigator.serviceWorker !== undefined) unexpected.add('navigator.serviceWorker');
    } catch (error) {}
  }
  frame.remove();
  return [...unexpected].sort();
}"""


async def _capability_canary(page: Any) -> None:
    """Fail closed if any network-capable or unreviewed global is reachable after the
    init script, in the main frame or a fresh about:blank iframe (e.g. after a WebKit
    upgrade adds an egress API). Runs on the blank page before any URL is loaded.
    Playwright's own route/WebSocket bindings (__playwright*, __pw*) are expected."""
    unexpected = await page.evaluate(
        _CANARY,
        [sorted(_allowed_globals()), sorted(_allowed_navigator()), _SCRUBBED_PATTERN,
         list(_SCRUBBED_GLOBALS)],
    )
    if unexpected:
        names = ", ".join(str(name) for name in unexpected[:20])
        logger.warning("Renderer capability canary failed; static fallback: %s", names)
        raise RenderError(f"Renderer capability canary failed: unexpected globals {names}")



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


async def render_page(url: str, **kwargs: Any) -> RenderedPage:
    """Admit at most two browser lifetimes globally, including their cleanup."""
    if not _RENDER_SLOTS.acquire(blocking=False):
        raise RenderError("JavaScript rendering capacity exhausted; retry later")
    try:
        return await _render_page(url, **kwargs)
    finally:
        _RENDER_SLOTS.release()


async def _render_page(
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
                        if key in {
                            "PATH", "HOME", "TMPDIR", "LANG", "LC_ALL", "USER", "LOGNAME",
                            "CFFIXED_USER_HOME", "__CFPREFERENCES_AVOID_DAEMON",
                        }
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
                    # Capture the source before page scripts run. History API URL
                    # changes preserve this non-writable property; a real document
                    # navigation gets its own value and must have a fetched response.
                    # Then remove direct-egress APIs (see _SCRUBBED_GLOBALS): the OS
                    # sandbox does not confine WebKit's networking process.
                    await context.add_init_script(
                        "Object.defineProperty(window, " + json.dumps(document_key)
                        + ", {value: location.href, writable: false, configurable: false});\n"
                        + _scrub_script()
                    )
                    page = await context.new_page()
                    await _capability_canary(page)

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
                process = _driver_process(manager)
                if process is not None and process.returncode is None:
                    process.kill()
                    try:
                        await asyncio.wait_for(process.wait(), 0.25)
                    except Exception:
                        pass
            if startup is not None:
                if not startup.done():
                    startup.cancel()
                # Bounded: a driver start that ignores its cancellation (wedged on a loaded
                # machine) once made an unbounded wait here hang forever, and with it the
                # event loop's teardown. Give it up after a while instead.
                finished, _ = await asyncio.wait({startup}, timeout=_STARTUP_GIVE_UP_S)
                if finished:
                    await asyncio.gather(startup, return_exceptions=True)  # consume its error
                else:
                    logger.warning("JavaScript rendering: the browser driver didn't stop after "
                                   "%.0f s; abandoned it", _STARTUP_GIVE_UP_S)
