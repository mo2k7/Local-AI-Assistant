"""Exercise backend TLS provisioning without accessing the owner's machine state."""

import ipaddress
import os
import shlex
import socket
import ssl
import subprocess
from concurrent.futures import ThreadPoolExecutor
from datetime import datetime, timedelta, timezone
from pathlib import Path

import pytest
from cryptography import x509
from cryptography.hazmat.primitives import hashes, serialization
from cryptography.hazmat.primitives.asymmetric import ec
from cryptography.x509.oid import ExtensionOID, NameOID

SCRIPT = Path(__file__).resolve().parents[2] / "scripts/ensure-backend-tls.sh"
FIXTURE_IP = ipaddress.ip_address("100.64.0.77")
FIXTURE_DNS = "fixture.ts.net"


@pytest.fixture
def isolated_helper(tmp_path):
    fake_bin = tmp_path / "bin"
    fake_bin.mkdir()
    tailscale = fake_bin / "tailscale"
    tailscale.write_text(
        "#!/bin/sh\n"
        'if [ "$1" = ip ]; then echo 100.64.0.77; '
        "else printf '{\\n  \"DNSName\": \"fixture.ts.net.\"\\n}\\n'; fi\n"
    )
    tailscale.chmod(0o700)
    ifconfig = fake_bin / "ifconfig"
    ifconfig.write_text("#!/bin/sh\nprintf 'inet 100.64.0.77 netmask 0xffffffff\\n'\n")
    ifconfig.chmod(0o700)

    # The production helper invokes ifconfig by absolute path. Replace that
    # one external discovery command in the temporary copy, not the helper's
    # certificate generation or renewal logic.
    script = SCRIPT.read_text()
    assert script.count("/sbin/ifconfig") == 1
    script = script.replace("/sbin/ifconfig", shlex.quote(str(ifconfig)))
    helper = tmp_path / "ensure-backend-tls.sh"
    helper.write_text(script)

    runtime = tmp_path / "runtime"
    env = {
        "HOME": str(tmp_path),
        "TMPDIR": str(tmp_path),
        "PATH": f"{fake_bin}:/usr/bin:/bin:/usr/sbin:/sbin",
        "AI_AGENT_RUNTIME_DIR": str(runtime),
        "LC_ALL": "C",
    }

    def run():
        result = subprocess.run(
            ["/bin/bash", str(helper)], cwd=tmp_path, env=env, capture_output=True,
            text=True, timeout=30, check=True,
        )
        assert result.stdout.splitlines() == [
            f"TLS_CERT_PATH={runtime / 'tls/server.crt'}",
            f"TLS_KEY_PATH={runtime / 'tls/server.key'}",
        ]
        return runtime / "tls/server.crt", runtime / "tls/server.key"

    return runtime, run


def assert_expected_sans(cert_path):
    cert = x509.load_pem_x509_certificate(cert_path.read_bytes())
    sans = cert.extensions.get_extension_for_oid(ExtensionOID.SUBJECT_ALTERNATIVE_NAME).value
    assert set(sans.get_values_for_type(x509.IPAddress)) >= {
        ipaddress.ip_address("127.0.0.1"), ipaddress.ip_address("::1"), FIXTURE_IP,
    }
    assert set(sans.get_values_for_type(x509.DNSName)) >= {"localhost", FIXTURE_DNS}


def assert_ipv6_tls_identity(cert_path, key_path):
    server_context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
    server_context.load_cert_chain(cert_path, key_path)
    client_context = ssl.create_default_context(cafile=str(cert_path))
    server_socket, client_socket = socket.socketpair()
    server_socket.settimeout(5)
    client_socket.settimeout(5)

    def serve():
        with server_context.wrap_socket(server_socket, server_side=True) as connection:
            assert connection.recv(1) == b"x"

    with ThreadPoolExecutor(max_workers=1) as executor:
        server = executor.submit(serve)
        with client_context.wrap_socket(client_socket, server_hostname="::1") as connection:
            connection.sendall(b"x")
        server.result(timeout=5)


def test_fresh_certificate_covers_loopback_ipv6_and_preserves_pairing_sans(isolated_helper):
    _, run = isolated_helper
    cert_path, key_path = run()
    assert_expected_sans(cert_path)
    assert_ipv6_tls_identity(cert_path, key_path)
    assert os.stat(key_path).st_mode & 0o777 == 0o600


def test_fresh_old_certificate_without_ipv6_is_replaced_once(isolated_helper):
    runtime, run = isolated_helper
    tls_dir = runtime / "tls"
    tls_dir.mkdir(parents=True)
    cert_path, key_path = tls_dir / "server.crt", tls_dir / "server.key"
    key = ec.generate_private_key(ec.SECP256R1())
    name = x509.Name([x509.NameAttribute(NameOID.COMMON_NAME, "AIAgentBackend")])
    now = datetime.now(timezone.utc)
    cert = (
        x509.CertificateBuilder().subject_name(name).issuer_name(name)
        .public_key(key.public_key()).serial_number(x509.random_serial_number())
        .not_valid_before(now - timedelta(minutes=1))
        .not_valid_after(now + timedelta(days=365))
        .add_extension(x509.SubjectAlternativeName([
            x509.IPAddress(ipaddress.ip_address("127.0.0.1")), x509.IPAddress(FIXTURE_IP),
            x509.DNSName("localhost"), x509.DNSName(FIXTURE_DNS),
        ]), critical=False).sign(key, hashes.SHA256())
    )
    old_cert = cert.public_bytes(serialization.Encoding.PEM)
    cert_path.write_bytes(old_cert)
    key_path.write_bytes(key.private_bytes(
        serialization.Encoding.PEM, serialization.PrivateFormat.PKCS8,
        serialization.NoEncryption(),
    ))

    run()
    assert cert_path.read_bytes() != old_cert
    assert_expected_sans(cert_path)
    assert_ipv6_tls_identity(cert_path, key_path)
    renewed_cert, renewed_key = cert_path.read_bytes(), key_path.read_bytes()
    run()
    assert cert_path.read_bytes() == renewed_cert
    assert key_path.read_bytes() == renewed_key


def test_malformed_certificate_is_replaced_without_tailscale(isolated_helper):
    runtime, run = isolated_helper
    fake_bin = runtime.parent / "bin"
    (fake_bin / "tailscale").write_text("#!/bin/sh\nexit 1\n")
    (fake_bin / "ifconfig").write_text("#!/bin/sh\nexit 0\n")
    tls_dir = runtime / "tls"
    tls_dir.mkdir(parents=True)
    cert_path, key_path = tls_dir / "server.crt", tls_dir / "server.key"
    cert_path.write_text("not a certificate")
    key_path.write_text("not a private key")

    run()
    cert = x509.load_pem_x509_certificate(cert_path.read_bytes())
    sans = cert.extensions.get_extension_for_oid(ExtensionOID.SUBJECT_ALTERNATIVE_NAME).value
    assert set(sans.get_values_for_type(x509.IPAddress)) == {
        ipaddress.ip_address("127.0.0.1"), ipaddress.ip_address("::1"),
    }
    assert sans.get_values_for_type(x509.DNSName) == ["localhost"]
    assert_ipv6_tls_identity(cert_path, key_path)
    generated_cert, generated_key = cert_path.read_bytes(), key_path.read_bytes()
    run()
    assert cert_path.read_bytes() == generated_cert
    assert key_path.read_bytes() == generated_key


@pytest.mark.parametrize("invalid_key", ["missing", "malformed", "mismatched"])
def test_fresh_certificate_with_invalid_key_is_replaced(isolated_helper, invalid_key):
    _, run = isolated_helper
    cert_path, key_path = run()
    original_cert = cert_path.read_bytes()
    if invalid_key == "missing":
        key_path.unlink()
    elif invalid_key == "malformed":
        key_path.write_text("not a private key")
    else:
        other_key = ec.generate_private_key(ec.SECP256R1())
        key_path.write_bytes(other_key.private_bytes(
            serialization.Encoding.PEM, serialization.PrivateFormat.PKCS8,
            serialization.NoEncryption(),
        ))

    run()
    assert cert_path.read_bytes() != original_cert
    assert_expected_sans(cert_path)
    assert_ipv6_tls_identity(cert_path, key_path)
    assert os.stat(key_path).st_mode & 0o777 == 0o600
    repaired_cert, repaired_key = cert_path.read_bytes(), key_path.read_bytes()
    run()
    assert cert_path.read_bytes() == repaired_cert
    assert key_path.read_bytes() == repaired_key
