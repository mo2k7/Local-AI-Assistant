"""A15: two listeners, distinct credentials, no remote authority after revocation."""

import asyncio
import ipaddress
import json
import ssl
from datetime import datetime, timedelta, timezone

import pytest
from cryptography import x509
from cryptography.hazmat.primitives import hashes, serialization
from cryptography.hazmat.primitives.asymmetric import ec
from cryptography.x509.oid import NameOID
from websockets.asyncio.client import connect
from websockets.exceptions import ConnectionClosed

from agent_host.ipc.protocol import PROTOCOL_VERSION, ResultMessage
from agent_host.ipc.server import IPCServer

LOCAL = "fixture-local-" + "l" * 32
PAIR = "fixture-pair-" + "p" * 32


@pytest.fixture
def tls(tmp_path):
    key = ec.generate_private_key(ec.SECP256R1())
    name = x509.Name([x509.NameAttribute(NameOID.COMMON_NAME, "127.0.0.1")])
    now = datetime.now(timezone.utc)
    cert = (x509.CertificateBuilder().subject_name(name).issuer_name(name)
            .public_key(key.public_key()).serial_number(x509.random_serial_number())
            .not_valid_before(now - timedelta(minutes=1))
            .not_valid_after(now + timedelta(days=1))
            .add_extension(x509.SubjectAlternativeName([
                x509.IPAddress(ipaddress.ip_address("127.0.0.1")),
            ]), critical=False).sign(key, hashes.SHA256()))
    cert_file, key_file = tmp_path / "cert.pem", tmp_path / "key.pem"
    cert_file.write_bytes(cert.public_bytes(serialization.Encoding.PEM))
    key_file.write_bytes(key.private_bytes(serialization.Encoding.PEM,
                                         serialization.PrivateFormat.PKCS8,
                                         serialization.NoEncryption()))
    server = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
    server.minimum_version = ssl.TLSVersion.TLSv1_2
    server.load_cert_chain(cert_file, key_file)
    client = ssl.create_default_context(cafile=str(cert_file))
    return server, client


async def hello(socket, token=None, rotation=None):
    params = {"client_name": "fixture", "client_pid": 123,
              "protocol_version": PROTOCOL_VERSION}
    if token is not None:
        params["auth_token"] = token
    if rotation is not None:
        params["rotation_token"] = rotation
    await socket.send(json.dumps({"id": "hello", "method": "auth.hello", "params": params}))
    return json.loads(await asyncio.wait_for(socket.recv(), 2))


def content(reply):
    return json.loads(reply["result"]["content"])


async def start_pairing(server, tls):
    await server.enable_pairing(token=PAIR, ssl_context=tls[0], host="127.0.0.1", port=0)
    assert server.pairing_endpoint_url is not None
    return server.pairing_endpoint_url


@pytest.mark.parametrize("host", ["0.0.0.0", "192.168.1.2", "100.64.0.1", "::", "public.example"])
def test_primary_listener_rejects_non_loopback_bind(host):
    with pytest.raises(ValueError, match="loopback"):
        IPCServer(host=host, auth_token=LOCAL, require_auth=True)


def test_default_host_is_not_taken_from_inherited_environment(monkeypatch):
    # The default is a literal, not an import-time security switch.
    import ast
    from pathlib import Path

    tree = ast.parse(Path("agent_host/ipc/server.py").read_text())
    cls = next(n for n in tree.body if isinstance(n, ast.ClassDef) and n.name == "IPCServer")
    value = next(n.value for n in cls.body if isinstance(n, ast.Assign)
                 and any(getattr(t, "id", None) == "DEFAULT_HOST" for t in n.targets))
    assert isinstance(value, ast.Constant) and value.value == "127.0.0.1"


@pytest.mark.asyncio
async def test_default_start_has_only_local_listener():
    server = IPCServer(port=0, require_auth=True, auth_token=LOCAL)
    await server.start()
    try:
        assert server.endpoint_url.startswith("ws://127.0.0.1:")
        assert server.pairing_endpoint_url is None
        assert not server.pairing_enabled
    finally:
        await server.stop()


@pytest.mark.asyncio
async def test_pairing_requires_tls_and_authentication(tls):
    server = IPCServer(port=0, auth_token=LOCAL, require_auth=True)
    await server.start()
    try:
        with pytest.raises(ValueError, match="TLS"):
            await server.enable_pairing(token=PAIR, ssl_context=None, port=0)
        with pytest.raises(ValueError, match="separate"):
            await server.enable_pairing(token=LOCAL, ssl_context=tls[0], port=0)
        assert not server.pairing_enabled
    finally:
        await server.stop()
    unauthenticated = IPCServer(port=0)
    await unauthenticated.start()
    try:
        with pytest.raises(ValueError, match="auth"):
            await start_pairing(unauthenticated, tls)
    finally:
        await unauthenticated.stop()


@pytest.mark.asyncio
async def test_credentials_and_rotation_tokens_cannot_cross_listeners(tls):
    server = IPCServer(port=0, auth_token=LOCAL, require_auth=True)
    await server.start()
    try:
        remote = await start_pairing(server, tls)
        async with connect(server.endpoint_url) as local, connect(remote, ssl=tls[1]) as paired:
            local_result = content(await hello(local, LOCAL))
            paired_result = content(await hello(paired, PAIR))
            assert local_result["authenticated"] is True
            assert paired_result["authenticated"] is True
            clients = list(server._clients.values())
            assert sum(c.is_local_owner for c in clients) == 1
            assert all(c.peer_is_loopback for c in clients)  # Listener, not just IP, defines realm.
            for url, context, token, rotation in [
                (remote, tls[1], LOCAL, None), (server.endpoint_url, None, PAIR, None),
                (remote, tls[1], None, local_result["rotation_token"]),
                (server.endpoint_url, None, None, paired_result["rotation_token"]),
            ]:
                async with connect(url, ssl=context) as wrong:
                    assert "error" in await hello(wrong, token, rotation)
            assert len(server._active_rotation_tokens) == 2
    finally:
        await server.stop()


@pytest.mark.asyncio
async def test_revoke_closes_paired_clients_rotations_and_listener_but_keeps_local(tls):
    server = IPCServer(port=0, auth_token=LOCAL, require_auth=True)

    async def ping(request, client):
        await client.send(ResultMessage.create(request.id, "pong").to_bytes())

    server.register_handler("ping", ping)
    await server.start()
    try:
        remote = await start_pairing(server, tls)
        async with connect(server.endpoint_url) as local, connect(remote, ssl=tls[1]) as paired:
            await hello(local, LOCAL)
            rotation = content(await hello(paired, PAIR))["rotation_token"]
            await asyncio.wait_for(server.disable_pairing(), 3)
            assert not server.pairing_enabled
            assert server.pairing_endpoint_url is None
            assert rotation not in server._active_rotation_tokens
            with pytest.raises(ConnectionClosed):
                await asyncio.wait_for(paired.recv(), 2)
            await local.send(json.dumps({"id": "ping", "method": "ping", "params": {}}))
            assert json.loads(await asyncio.wait_for(local.recv(), 2))["result"]["content"] == "pong"
            new_remote = await start_pairing(server, tls)
            async with connect(new_remote, ssl=tls[1]) as stale:
                assert "error" in await hello(stale, rotation=rotation)
    finally:
        await server.stop()


@pytest.mark.asyncio
async def test_remote_connections_never_expose_pairing_management_features(tls):
    server = IPCServer(port=0, auth_token=LOCAL, require_auth=True)

    async def forbidden(request, client):
        pytest.fail("Remote caller reached owner-only handler")

    server.register_handler("pairing.status", forbidden)
    server.register_handler("pairing.set_enabled", forbidden)
    server.register_handler("pairing.revoke", forbidden)
    server.advertise_feature("pairing.manage")
    await server.start()
    try:
        remote = await start_pairing(server, tls)
        async with connect(remote, ssl=tls[1]) as paired:
            result = content(await hello(paired, PAIR))
            assert not any(f.startswith("pairing.") for f in result["features"])
            await paired.send(json.dumps({"id": "attack", "method": "pairing.status", "params": {}}))
            result = json.loads(await asyncio.wait_for(paired.recv(), 2))
            assert result["error"]["data"]["reason"] == "owner_auth_required"
    finally:
        await server.stop()


@pytest.mark.asyncio
async def test_revoked_client_cannot_emit_delayed_result(tls):
    server = IPCServer(port=0, auth_token=LOCAL, require_auth=True)
    await server.start()
    try:
        remote = await start_pairing(server, tls)
        async with connect(remote, ssl=tls[1]) as paired:
            await hello(paired, PAIR)
            client = next(iter(server._clients.values()))
            # Simulate a slow WebSocket close: the right to send must end first.
            listener = server._pairing_server
            server._pairing_server = None
            try:
                await server.disable_pairing()
                assert not client.is_connected
                with pytest.raises(ConnectionError, match="revoked"):
                    await client.send(b"private delayed result")
            finally:
                listener.close()
                await listener.wait_closed()
    finally:
        await server.stop()


def test_protocol_trace_never_persists_auth_or_pairing_secrets(monkeypatch, tmp_path):
    monkeypatch.setenv("AI_AGENT_DEBUG_PROTOCOL_TRACE", "1")
    server = IPCServer(require_auth=True, auth_token=LOCAL)
    server._trace_path = tmp_path / "trace.jsonl"
    for payload in [
        ResultMessage.create("auth", json.dumps({"rotation_token": PAIR})).to_bytes(),
        ResultMessage.create("pair", json.dumps({"token": PAIR, "enabled": True})).to_bytes(),
        json.dumps({"id": "auth", "method": "auth.hello",
                    "params": {"auth_token": LOCAL}}).encode(),
        b'{"id":"truncated","auth_token":"' + LOCAL.encode(),
    ]:
        server._trace_message("out", "fixture", payload)
    log = server._trace_path.read_text()
    assert PAIR not in log
    assert LOCAL not in log


@pytest.mark.asyncio
async def test_revoke_while_listener_is_being_created_never_reopens_it(monkeypatch, tls):
    import agent_host.ipc.server as module

    server = IPCServer(port=0, auth_token=LOCAL, require_auth=True)
    await server.start()
    original = module.serve
    started, release = asyncio.Event(), asyncio.Event()

    async def delayed(*args, **kwargs):
        result = await original(*args, **kwargs)
        started.set()
        await release.wait()
        return result

    monkeypatch.setattr(module, "serve", delayed)
    opening = asyncio.create_task(start_pairing(server, tls))
    try:
        await asyncio.wait_for(started.wait(), 2)
        await server.disable_pairing()
        release.set()
        with pytest.raises(RuntimeError, match="revoked"):
            await asyncio.wait_for(opening, 2)
        assert not server.pairing_enabled
        assert server.pairing_endpoint_url is None
    finally:
        release.set()
        await asyncio.gather(opening, return_exceptions=True)
        await server.stop()
