"""Short-lived, headless WebKit rendering confined to the SSRF proxy on macOS."""

from __future__ import annotations

import asyncio
import os
import re
import shlex
import sys
import tempfile
from dataclasses import dataclass
from pathlib import Path
from typing import Any
from urllib.parse import urlsplit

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
            async with SSRFProxy(
                resolve=resolve, connect=connect, timeout=timeout, policy_check=policy_check
            ) as proxy:
                # Refuse unsafe entry URLs before launching any browser process.
                await proxy.check_url(url)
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
                            "username": proxy.username,
                            "password": proxy.password,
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

                    async def route_request(route: Any) -> None:
                        nonlocal requests
                        try:
                            if requests >= 60 or route.request.method not in {"GET", "HEAD"}:
                                raise RenderError("Renderer request or method budget exceeded")
                            requests += 1
                            previous = route.request.redirected_from
                            if previous is not None:
                                depth = 0
                                current = previous
                                while current is not None:
                                    depth += 1
                                    current = current.redirected_from
                                if not follow_redirects or depth > max_redirects:
                                    raise RenderError("Renderer redirect limit exceeded")
                                redirects.append(
                                    {
                                        "from": previous.url,
                                        "to": route.request.url,
                                        "type": "renderer",
                                    }
                                )
                            await proxy.check_url(route.request.url)
                            await route.continue_(
                                headers={**route.request.headers, "accept-encoding": "identity"}
                            )
                        except Exception as exc:
                            proxy.deny(str(exc))
                            await route.abort("blockedbyclient")

                    async def deny_socket(socket: Any) -> None:
                        proxy.deny("WebSockets are disabled for page extraction")
                        await socket.close(code=1008, reason="Read-only page extraction")

                    await context.route("**/*", route_request)
                    await context.route_web_socket("**/*", deny_socket)
                    # Defense in depth; the OS sandbox also blocks non-proxy UDP/TCP.
                    await context.add_init_script("""
                        for (const key of ['RTCPeerConnection', 'webkitRTCPeerConnection']) {
                            Object.defineProperty(globalThis, key, {value: undefined, configurable: false});
                        }
                    """)
                    page = await context.new_page()

                    async def close_popup(popup: Any) -> None:
                        await popup.close()

                    context.on("page", close_popup)
                    response = await page.goto(url, wait_until="domcontentloaded")
                    if response is None or response.status >= 400:
                        raise RenderError("Rendered navigation was blocked or failed")
                    try:
                        await page.wait_for_load_state("networkidle", timeout=2000)
                    except PlaywrightError:
                        pass  # Bounded settling: long polling must not stall extraction.
                    html = await page.evaluate(
                        "document.documentElement.outerHTML.slice(0, 2000001)"
                    )
                    if not isinstance(html, str) or len(html) > 2_000_000:
                        raise RenderError("Rendered DOM exceeded the 2 MB character limit")
                    final_url = page.url
                    await proxy.check_url(final_url)
                    if final_url != url and not redirects:
                        redirects.append(
                            {"from": url, "to": final_url, "type": "javascript_navigation"}
                        )
                    result = RenderedPage(
                        html, final_url, requests, tuple(proxy.blocked), tuple(redirects)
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
