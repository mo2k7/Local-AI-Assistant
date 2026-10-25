"""Real pip and sandbox egress, with only injected DNS and a loopback package index."""
from __future__ import annotations

import asyncio
import io
import json
import shlex
import ssl
import subprocess
import sys
import threading
import zipfile
from contextlib import contextmanager
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

import pytest

from agent_host.adapters.tools.shell.egress_proxy import EgressProxy
from tests.integration.shell_workload.local_packages import wheel_bytes
from tests.integration.shell_workload.workload import run_one

pytestmark = pytest.mark.e2e_shell


@contextmanager
def local_origin(handler, context=None):
    server = ThreadingHTTPServer(("127.0.0.1", 0), handler)
    thread = None
    try:
        if context is not None:
            server.socket = context.wrap_socket(server.socket, server_side=True)
        thread = threading.Thread(target=server.serve_forever, daemon=True)
        thread.start()
        yield server
    finally:
        if thread is not None:
            server.shutdown()
            thread.join(timeout=2)
        server.server_close()
        assert thread is None or not thread.is_alive()


def test_pip_download_through_host_scoped_proxy_and_direct_network_is_denied(world, monkeypatch):
    project = world.fresh_dir("scoped-network")
    package = "codex_network_probe-1.0-py3-none-any.whl"
    buffer = io.BytesIO(wheel_bytes("codex_network_probe", "downloaded locally"))
    with zipfile.ZipFile(buffer, "a", zipfile.ZIP_STORED) as wheel:
        wheel.writestr("padding.bin", b"p" * (5 * 1024 * 1024))
    payload = buffer.getvalue()
    requests = []

    class Origin(BaseHTTPRequestHandler):
        def do_GET(self):
            requests.append((self.headers.get("Host"), self.path, self.headers.get("Proxy-Authorization")))
            if self.path == f"/{package}":
                body, content_type = payload, "application/octet-stream"
            else:
                body = f'<a href="http://files.pythonhosted.org/{package}">{package}</a>'.encode()
                content_type = "text/html"
            self.send_response(200)
            self.send_header("Content-Type", content_type)
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)

        def log_message(self, *_args):
            pass

    certificate, key, config = project / "ca.pem", project / "fixture.key", project / "tls.conf"
    config.write_text("[req]\ndistinguished_name=dn\nx509_extensions=ext\nprompt=no\n"
                      "[dn]\nCN=pypi.org\n[ext]\nsubjectAltName=DNS:pypi.org\n"
                      "basicConstraints=critical,CA:TRUE\n")
    subprocess.run(["/usr/bin/openssl", "req", "-x509", "-newkey", "rsa:2048", "-nodes",
                    "-keyout", str(key), "-out", str(certificate), "-days", "1", "-config", str(config)],
                   check=True, capture_output=True, timeout=10)
    context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
    context.load_cert_chain(certificate, key)
    with local_origin(Origin) as server, local_origin(Origin, context) as tls:
        handles, dials, lookups = [], [], []
        original = EgressProxy.start

        async def resolve(host, port):
            lookups.append((host, port))
            assert host in {"pypi.org", "files.pythonhosted.org"}
            return ["93.184.215.14"]

        async def connect(ip, port):
            assert ip == "93.184.215.14" and port in {80, 443}
            dials.append((ip, port))
            return await asyncio.open_connection("127.0.0.1", tls.server_port if port == 443 else server.server_port)

        async def start(self, allowed_hosts, *, run_id):
            handle = await original(EgressProxy(resolve=resolve, connect=connect), allowed_hosts, run_id=run_id)
            handles.append(handle)
            return handle

        monkeypatch.setenv("AI_AGENT_SHELL_HOST_SCOPED_NETWORK", "1")
        monkeypatch.setattr(EgressProxy, "start", start)
        chat = world.app.new_chat()
        try:
            run_one(world.app, chat, f"cd {shlex.quote(str(project))}")
            made = run_one(world.app, chat, f"{shlex.quote(sys.executable)} -m venv venv",
                           owner=[("once", False)], timeout=120)
            assert made.response["exit_code"] == 0, made.response
            downloaded = run_one(
                world.app, chat, f"PATH={shlex.quote(str(project / 'venv/bin') + ':/usr/bin:/bin')} "
                "pip --disable-pip-version-check download --no-cache-dir --no-deps "
                "--index-url http://pypi.org/simple/ --trusted-host pypi.org --trusted-host files.pythonhosted.org "
                "--dest downloads codex-network-probe==1.0", owner=[("once", False)], timeout=120,
            )
            assert downloaded.response["exit_code"] == 0, json.dumps({"result": downloaded.response, "lookups": lookups, "dials": dials, "blocked": [h._proxy.blocked for h in handles]})
            assert downloaded.runs[-1]["allow_network"] is True
            assert downloaded.runs[-1]["network_proxy_port"] == handles[0].port
            assert (project / "downloads" / package).read_bytes() == payload
            assert {host for host, _ in lookups} == {"pypi.org", "files.pythonhosted.org"}
            assert len(dials) >= 2
            assert all(auth is None for _, _, auth in requests)
            assert "aia-proxy-" not in downloaded.response["output"]
            assert handles[0].closed
            secure = run_one(world.app, chat, f"curl --fail --cacert ca.pem --output tls.whl https://pypi.org/{package}",
                             owner=[("once", False)])
            assert secure.response["exit_code"] == 0, json.dumps(secure.response)
            assert (project / "tls.whl").read_bytes() == payload
            assert ("pypi.org", 443) in lookups
            count = len(requests)
            denied = run_one(world.app, chat,
                             f"curl --noproxy '*' --max-time 2 http://127.0.0.1:{server.server_port}/health",
                             owner=[("once", False)])
            assert denied.response["exit_code"] != 0, denied.response
            assert "proxy" in denied.response["hint"]
            assert len(requests) == count  # Direct loopback, including the origin, is denied.
            assert all(handle.closed for handle in handles)
            world.record("scoped_network", "download_bytes", len(payload))
            world.record("scoped_network", "download_ms", downloaded.response["duration_ms"])
            world.record("scoped_network", "direct_connection_denied", True)
        finally:
            world.app.delete_chat(chat)
