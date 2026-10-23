"""WebRTC and other direct-egress APIs are removed from every page realm (Ruling 66).

`sandbox-exec` confines only the Playwright driver and its direct children: WebKit's
networking runs in an XPC service started by launchd, outside the profile. The
reviewer showed a page could send STUN to a non-proxy loopback port once the JS
removal was neutralised. These tests drive real headless WebKit against local
origins and real loopback listeners; they never contact a public site.
"""

import asyncio
import json
import re
from contextlib import asynccontextmanager

import pytest

from agent_host.adapters.tools.browse_web import render as render_module
from agent_host.adapters.tools.browse_web.render import RenderError, render_page

PUBLIC_IP = "93.184.216.34"


@asynccontextmanager
async def page_origin(pages: dict[str, str]):
    async def serve(reader, writer):
        try:
            request = await reader.readuntil(b"\r\n\r\n")
            path = request.split(b" ")[1].decode().split("?")[0]
            body = pages.get(path, "<html><body>Local test response</body></html>").encode()
            writer.write(
                b"HTTP/1.1 200 OK\r\nContent-Type: text/html\r\nContent-Length: "
                + str(len(body)).encode() + b"\r\nConnection: close\r\n\r\n" + body
            )
            await writer.drain()
        except (ConnectionError, asyncio.IncompleteReadError):
            pass
        finally:
            writer.close()

    server = await asyncio.start_server(serve, "127.0.0.1", 0)
    port = server.sockets[0].getsockname()[1]

    async def resolve(host, _port):
        assert host == "public.test", "Test must never resolve an external domain"
        return [PUBLIC_IP]

    async def dial(ip, _port):
        assert ip == PUBLIC_IP
        return await asyncio.open_connection("127.0.0.1", port)

    try:
        yield resolve, dial
    finally:
        server.close()
        await server.wait_closed()


@asynccontextmanager
async def loopback_listeners():
    """A UDP (STUN) and a TCP (TURN) listener that record anything that arrives."""
    received: list[tuple[str, bytes]] = []

    class Udp(asyncio.DatagramProtocol):
        def datagram_received(self, data, addr):
            received.append(("udp", data[:20]))

    loop = asyncio.get_running_loop()
    transport, _ = await loop.create_datagram_endpoint(Udp, local_addr=("127.0.0.1", 0))

    async def on_tcp(reader, writer):
        try:
            data = await asyncio.wait_for(reader.read(64), 2)
        except Exception:
            data = b""
        received.append(("tcp", data[:20]))
        writer.close()

    tcp = await asyncio.start_server(on_tcp, "127.0.0.1", 0)
    try:
        yield transport.get_extra_info("sockname")[1], tcp.sockets[0].getsockname()[1], received
    finally:
        transport.close()
        tcp.close()
        await tcp.wait_closed()


def _webrtc_page(udp: int, tcp: int) -> str:
    """Tries WebRTC from the main frame, sync about:blank/srcdoc iframes, a nested frame,
    frames[i], document.write, a popup and delete/reassign tricks; logs what it reached."""
    servers = json.dumps([
        {"urls": f"stun:127.0.0.1:{udp}"},
        {"urls": f"turn:127.0.0.1:{tcp}?transport=tcp", "username": "u", "credential": "p"},
    ])
    return """<html><body><div id=out></div><script>
const log = m => document.getElementById('out').textContent += m + ' | ';
const realms = [['main', window]];
const blank = document.createElement('iframe'); document.body.appendChild(blank);
realms.push(['blank', blank.contentWindow], ['frames0', frames[0]]);
const srcdoc = document.createElement('iframe'); srcdoc.srcdoc = '<b>x</b>';
document.body.appendChild(srcdoc); realms.push(['srcdoc', srcdoc.contentWindow]);
const nested = blank.contentDocument.createElement('iframe');
blank.contentDocument.body.appendChild(nested); realms.push(['nested', nested.contentWindow]);
const written = document.createElement('iframe'); document.body.appendChild(written);
written.contentDocument.write('<p>w</p>'); realms.push(['written', written.contentWindow]);
let popup = null; try { popup = window.open(''); } catch (e) {}
if (popup) realms.push(['popup', popup]);
try { delete window.RTCPeerConnection; } catch (e) {}
try { window.RTCPeerConnection = function () {}; } catch (e) {}
for (const [label, w] of realms) {
  let C = null;
  for (const name of ['RTCPeerConnection', 'webkitRTCPeerConnection']) {
    try { C = C || w[name]; } catch (e) {}
  }
  if (typeof C !== 'function' || !/RTCPeerConnection$/.test(C.name)) {
    log(label + ':none'); continue;
  }
  log(label + ':FOUND');
  try {
    const pc = new C({iceServers: %s});
    pc.createDataChannel('x');
    pc.createOffer().then(o => pc.setLocalDescription(o)).catch(() => {});
  } catch (e) { log(label + ':ctor-error'); }
}
</script></body></html>""" % servers


@pytest.mark.asyncio
async def test_page_cannot_send_stun_or_turn_to_loopback_from_any_realm() -> None:
    async with loopback_listeners() as (udp, tcp, received):
        async with page_origin({"/": _webrtc_page(udp, tcp)}) as (resolve, dial):
            result = await render_page("http://public.test/", resolve=resolve, connect=dial)
        await asyncio.sleep(1.5)  # ICE gathering would have sent by now.
    log = re.search(r'<div id="out">(.*?)</div>', result.html, re.S).group(1)
    assert received == [] and "FOUND" not in log, (received, log)
    for label in ("main", "blank", "frames0", "srcdoc", "nested", "written"):
        assert f"{label}:none" in log, log


@pytest.mark.asyncio
async def test_removed_globals_are_undefined_non_writable_non_configurable() -> None:
    page = """<html><body><div id=out></div><script>
const f = document.createElement('iframe'); document.body.appendChild(f);
const report = {};
for (const [label, w] of [['main', window], ['frame', f.contentWindow]]) {
  for (const name of ['RTCPeerConnection', 'webkitRTCPeerConnection', 'RTCDataChannel',
                      'RTCRtpSender', 'WebSocket', 'SharedWorker', 'Worker', 'WebTransport']) {
    const d = Object.getOwnPropertyDescriptor(w, name);
    report[label + '.' + name] = d ? [typeof d.value, d.writable, d.configurable] : 'missing';
  }
  report[label + '.serviceWorker'] = typeof w.navigator.serviceWorker;
  report[label + '.open'] = String(w.open && w.open(''));
}
document.getElementById('out').textContent = JSON.stringify(report);
</script></body></html>"""
    async with page_origin({"/": page}) as (resolve, dial):
        result = await render_page("http://public.test/", resolve=resolve, connect=dial)
    report = json.loads(
        re.search(r'<div id="out">(.*?)</div>', result.html, re.S).group(1).replace("&quot;", '"')
    )
    for key, value in report.items():
        if key.endswith(".serviceWorker"):
            assert value == "undefined", key
        elif key.endswith(".open"):
            assert value == "null", key
        else:
            assert value == ["undefined", False, False], (key, value)


@pytest.mark.asyncio
async def test_canary_refuses_render_when_a_capable_global_survives(
    monkeypatch: pytest.MonkeyPatch, caplog: pytest.LogCaptureFixture
) -> None:
    """A WebKit change that defeats the removal fails closed before any page loads."""
    monkeypatch.setattr(
        render_module, "_SCRUBBED_GLOBALS",
        tuple(name for name in render_module._SCRUBBED_GLOBALS if name != "WebSocket"),
    )
    monkeypatch.setattr(render_module, "_SCRUBBED_PATTERN", r"^(webkit)?RTC")
    hits: list[str] = []

    async def resolve(host, _port):
        hits.append(host)
        return [PUBLIC_IP]

    async def dial(ip, _port):
        raise AssertionError("the page must not be fetched after a failed canary")

    with pytest.raises(RenderError, match="WebSocket"):
        await render_page("http://public.test/", resolve=resolve, connect=dial)
    assert "capability canary" in caplog.text


@pytest.mark.asyncio
async def test_canary_refuses_render_on_an_unreviewed_new_global(
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    """A global missing from the reviewed allowlist (a new WebKit API) refuses render."""
    allowed = set(render_module._allowed_globals())
    allowed.discard("Intl")
    monkeypatch.setattr(render_module, "_allowed_globals", lambda: frozenset(allowed))

    async def dial(ip, _port):
        raise AssertionError("the page must not be fetched after a failed canary")

    async def resolve(host, _port):
        return [PUBLIC_IP]

    with pytest.raises(RenderError, match="Intl"):
        await render_page("http://public.test/", resolve=resolve, connect=dial)


@pytest.mark.asyncio
async def test_neutralised_removal_is_caught_before_any_packet(
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    """With the JS removal disabled entirely, the canary refuses and nothing is sent."""
    monkeypatch.setattr(render_module, "_SCRUBBED_GLOBALS", ())
    monkeypatch.setattr(render_module, "_SCRUBBED_PATTERN", r"(?!)")
    async with loopback_listeners() as (udp, tcp, received):
        async with page_origin({"/": _webrtc_page(udp, tcp)}) as (resolve, dial):
            with pytest.raises(RenderError, match="RTCPeerConnection"):
                await render_page("http://public.test/", resolve=resolve, connect=dial)
        await asyncio.sleep(1.0)
    assert received == []


def test_allowlist_contains_no_network_capable_global() -> None:
    capable = re.compile(render_module._SCRUBBED_PATTERN)
    allowed = render_module._allowed_globals()
    assert len(allowed) > 500
    assert not [name for name in allowed if capable.search(name)]
    assert not set(render_module._SCRUBBED_GLOBALS) & allowed


def test_sandbox_claims_are_honest() -> None:
    """Docs must not claim the OS sandbox blocks WebKit's non-proxy UDP/TCP."""
    from pathlib import Path

    repo = Path(__file__).resolve().parents[2]
    readme = (repo / "README.md").read_text()
    assert "restricts browser connections to that proxy" not in readme
    assert "the OS sandbox also blocks non-proxy UDP/TCP" not in Path(
        render_module.__file__
    ).read_text()
