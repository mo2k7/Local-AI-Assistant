"""A16/H5: default encryption, keyed integrity and lossless legacy migration."""

import hashlib
import hmac
import json
import os
import stat
from datetime import datetime, timezone

import pytest

from agent_host.audit_logger import AuditLogger
from agent_host.contracts.types.errors import AuditLogError
from agent_host.memory.crypto import CryptoBox
from agent_host.memory.keychain import KeychainError

MASTER = b"k" * 32  # conftest injects this key; never a production Keychain call.
SEALED_FORMAT = "audit-sealed-v2"
HMAC_VERSION = "hmac-sha256-chain-v2"
AAD = b"audit-log-entry:v2"


def purpose(name):
    return hmac.digest(MASTER, f"{name}-key:v1".encode(), "sha256")


def digest(raw):
    return "sha256:" + hashlib.sha256(raw).hexdigest()[:32]


def legacy_event():
    event = {"timestamp": datetime.now(timezone.utc).isoformat(),
             "event": "LEGACY", "data": {"count": 7}}
    tag = hashlib.sha256(("|" + json.dumps(event, sort_keys=True)).encode()).hexdigest()
    return {**event, "integrity": {"version": "sha256-chain-v1", "prev_hash": "", "entry_hash": tag}}


@pytest.mark.parametrize("flag", [None, "", "1", "true", "typo"])
def test_encryption_is_the_fail_closed_default(monkeypatch, tmp_path, flag):
    if flag is None:
        monkeypatch.delenv("AI_AGENT_AUDIT_ENCRYPT", raising=False)
    else:
        monkeypatch.setenv("AI_AGENT_AUDIT_ENCRYPT", flag)
    audit = AuditLogger(tmp_path / "audit.log")
    audit.log_event("FIXTURE_EVENT", {"count": 1})
    raw = audit.log_path.read_text()
    assert "FIXTURE_EVENT" not in raw
    assert json.loads(raw)["format"] == SEALED_FORMAT
    assert audit.read_events()[0]["event"] == "FIXTURE_EVENT"
    assert audit.verify_integrity_chain() == (True, "ok")


def test_explicit_plaintext_opt_out_keeps_keyed_integrity(monkeypatch, tmp_path):
    monkeypatch.setenv("AI_AGENT_AUDIT_ENCRYPT", "0")
    audit = AuditLogger(tmp_path / "audit.log")
    audit.log_event("FIXTURE_EVENT", {"count": 1})
    event = json.loads(audit.log_path.read_text())
    assert event["event"] == "FIXTURE_EVENT"
    assert event["integrity"]["version"] == HMAC_VERSION


def test_encryption_uses_a_distinct_purpose_key_and_versioned_aad(tmp_path):
    audit = AuditLogger(tmp_path / "audit.log", encrypt=True)
    audit.log_event("FIXTURE_EVENT", {"count": 1})
    raw = audit.log_path.read_text().strip()
    value = json.loads(CryptoBox(purpose("audit-log")).decrypt_text(raw, AAD))
    assert value["event"] == "FIXTURE_EVENT"
    from cryptography.exceptions import InvalidTag

    for key, aad in [(MASTER, AAD), (purpose("audit-chain"), AAD),
                     (purpose("audit-log"), b"audit-log-entry")]:
        with pytest.raises(InvalidTag):
            CryptoBox(key).decrypt_text(raw, aad)


def test_each_record_uses_full_hmac_with_separate_chain_key(tmp_path):
    audit = AuditLogger(tmp_path / "audit.log", encrypt=False)
    audit.log_event("FIRST", {"count": 1})
    audit.log_event("SECOND", {"count": 2})
    previous = ""
    for line in audit.log_path.read_text().splitlines():
        event = json.loads(line)
        integrity = event.pop("integrity")
        expected = hmac.digest(purpose("audit-chain"),
                               (previous + "|" + json.dumps(event, sort_keys=True)).encode(),
                               "sha256").hex()
        assert integrity == {"version": HMAC_VERSION, "prev_hash": previous,
                             "entry_hash": expected}
        assert len(expected) == 64  # Internal authentication tags aren't truncated data digests.
        previous = expected


def test_recomputing_public_sha256_cannot_forge_a_chain_after_restart(tmp_path):
    path = tmp_path / "audit.log"
    audit = AuditLogger(path, encrypt=False)
    audit.log_event("FIRST", {"count": 1})
    event = json.loads(path.read_text())
    integrity = event.pop("integrity")
    event["data"]["count"] = 99
    integrity["entry_hash"] = hashlib.sha256(
        ("|" + json.dumps(event, sort_keys=True)).encode(),
    ).hexdigest()
    path.write_text(json.dumps({**event, "integrity": integrity}) + "\n")
    try:
        reopened = AuditLogger(path, encrypt=False)
    except AuditLogError:
        return  # Refusing startup is also a fail-closed outcome.
    assert not reopened.verify_integrity_chain()[0]


@pytest.mark.parametrize("encrypted", [False, True])
def test_legacy_segment_is_archived_unchanged_read_only_and_anchored(tmp_path, encrypted):
    path = tmp_path / "audit.log"
    old_line = json.dumps(legacy_event())
    if encrypted:
        old_line = CryptoBox(MASTER).encrypt_text(old_line, b"audit-log-entry")
    original = (old_line + "\n").encode()
    path.write_bytes(original)
    path.chmod(0o600)
    audit = AuditLogger(path)
    archives = list(tmp_path.glob("audit.*.jsonl"))
    assert len(archives) == 1
    assert archives[0].read_bytes() == original
    assert stat.S_IMODE(archives[0].stat().st_mode) == 0o400
    assert stat.S_IMODE(path.stat().st_mode) == 0o600
    [anchor] = audit.read_events()
    assert anchor["event"] == "audit_migrated"
    assert anchor["data"]["source_digest"] == digest(original)
    assert anchor["data"]["source_bytes"] == len(original)
    assert anchor["data"]["records"] == 1
    legacy_tag = json.loads(old_line)["integrity"]["entry_hash"] if not encrypted else (
        json.loads(CryptoBox(MASTER).decrypt_text(old_line, b"audit-log-entry"))
        ["integrity"]["entry_hash"]
    )
    assert anchor["data"]["source_final_hash"] == "sha256:" + legacy_tag[:32]
    assert "LEGACY" not in json.dumps(anchor)
    assert audit.verify_integrity_chain() == (True, "ok")
    audit.log_event("NEW", {"count": 8})
    assert [event["event"] for event in audit.read_events()] == ["audit_migrated", "NEW"]
    reopened = AuditLogger(path)
    assert reopened.verify_integrity_chain() == (True, "ok")
    assert len(list(tmp_path.glob("audit.*.jsonl"))) == 1
    assert archives[0].read_bytes() == original


@pytest.mark.parametrize("failure", ["fsync", "replace", "encrypt"])
def test_migration_failure_before_commit_preserves_the_original(tmp_path, monkeypatch, failure):
    path = tmp_path / "audit.log"
    original = (json.dumps(legacy_event()) + "\n").encode()
    path.write_bytes(original)
    path.chmod(0o600)

    def fail(*args, **kwargs):
        raise OSError("fixture migration failure")

    if failure == "encrypt":
        monkeypatch.setattr(CryptoBox, "encrypt_text", fail)
    else:
        monkeypatch.setattr(os, failure, fail)
    with pytest.raises(AuditLogError):
        AuditLogger(path)
    assert path.read_bytes() == original
    assert not list(tmp_path.glob("audit.*.jsonl"))


def test_key_failure_never_creates_a_plaintext_fallback(tmp_path, monkeypatch):
    def unavailable():
        raise KeychainError("fixture Keychain unavailable")

    monkeypatch.setattr("agent_host.memory.keychain.get_or_create_master_key", unavailable)
    path = tmp_path / "new-private-dir" / "audit.log"
    with pytest.raises(KeychainError):
        AuditLogger(path)
    assert not path.parent.exists()


def test_plaintext_opt_out_does_not_bypass_the_hmac_key_requirement(tmp_path, monkeypatch):
    def unavailable():
        raise KeychainError("fixture Keychain unavailable")

    monkeypatch.setattr("agent_host.memory.keychain.get_or_create_master_key", unavailable)
    with pytest.raises(KeychainError):
        AuditLogger(tmp_path / "audit.log", encrypt=False)


@pytest.mark.parametrize("producer", ["cli_shell", "chat_shell", "computer_use"])
def test_digest_survives_redaction_through_real_log_event(tmp_path, producer):
    secret = "PRIVATE_FIXTURE_COMMAND_OR_TEXT"
    audit = AuditLogger(tmp_path / "audit.log", encrypt=False)
    if producer == "cli_shell":
        audit.log_tool_call("shell", {"action": "run", "command": secret})
        actual = audit.read_events()[0]["data"]["arguments"]["command_sha256"]
    elif producer == "chat_shell":
        from agent_host.adapters.tools.shell.plugin import _sha256

        audit.log_event("shell_decision", {"command_sha256": _sha256(secret)})
        actual = audit.read_events()[0]["data"]["command_sha256"]
    else:
        from agent_host.core.handlers.infrastructure import _audit_text_fields

        audit.log_event("computer_action", _audit_text_fields("text", secret, include_text=False))
        actual = audit.read_events()[0]["data"]["text_sha256"]
    assert actual == digest(secret.encode())
    assert secret not in json.dumps(audit.read_events())


@pytest.mark.parametrize("damaged", ["corrupt", "wrong_key", "unchained", "future_version"])
def test_unknown_or_damaged_history_is_never_migrated_or_repaired(tmp_path, damaged):
    path = tmp_path / "audit.log"
    event = legacy_event()
    if damaged == "corrupt":
        event["data"]["count"] = 99
    elif damaged == "unchained":
        event.pop("integrity")
    elif damaged == "future_version":
        event["integrity"]["version"] = "unrecognized-future-version"
    line = json.dumps(event)
    if damaged == "wrong_key":
        line = CryptoBox(b"z" * 32).encrypt_text(line, b"audit-log-entry")
    original = (line + "\n").encode()
    path.write_bytes(original)
    with pytest.raises(AuditLogError):
        AuditLogger(path)
    assert path.read_bytes() == original
    assert list(tmp_path.iterdir()) == [path]


def test_explicit_encryption_mode_changes_archive_instead_of_mixing_formats(tmp_path):
    path = tmp_path / "audit.log"
    first = AuditLogger(path)
    first.log_event("FIRST", {})
    first_bytes = path.read_bytes()
    plain = AuditLogger(path, encrypt=False)
    assert plain.verify_integrity_chain() == (True, "ok")
    assert json.loads(path.read_text())["event"] == "audit_migrated"
    plain.log_event("SECOND", {})
    second_bytes = path.read_bytes()
    encrypted = AuditLogger(path)
    assert json.loads(path.read_text())["format"] == SEALED_FORMAT
    assert encrypted.verify_integrity_chain() == (True, "ok")
    assert {archive.read_bytes() for archive in tmp_path.glob("audit.*.jsonl")} == {
        first_bytes, second_bytes,
    }


def test_failure_after_migration_commit_never_deletes_the_only_archive(tmp_path, monkeypatch):
    path = tmp_path / "audit.log"
    original = (json.dumps(legacy_event()) + "\n").encode()
    path.write_bytes(original)
    committed = False
    real_replace, real_fsync = os.replace, os.fsync

    def commit(*args, **kwargs):
        nonlocal committed
        real_replace(*args, **kwargs)
        committed = True

    def fail_after_commit(fd):
        if committed:
            raise OSError("fixture final directory flush failure")
        real_fsync(fd)

    with monkeypatch.context() as patch:
        patch.setattr(os, "replace", commit)
        patch.setattr(os, "fsync", fail_after_commit)
        with pytest.raises(AuditLogError):
            AuditLogger(path)
    [archive] = list(tmp_path.glob("audit.*.jsonl"))
    assert archive.read_bytes() == original
    assert stat.S_IMODE(archive.stat().st_mode) == 0o400
    assert AuditLogger(path).verify_integrity_chain() == (True, "ok")
    assert len(list(tmp_path.glob("audit.*.jsonl"))) == 1


def test_raw_secret_looking_hex_is_not_reinterpreted_as_an_audit_digest(tmp_path):
    audit = AuditLogger(tmp_path / "audit.log")
    secret = "12abcdef" * 8
    audit.log_event("FIXTURE", {"raw_hex": secret, "safe_digest": digest(b"fixture")})
    [event] = audit.read_events()
    assert event["data"]["raw_hex"] == "[REDACTED_HEX]"
    assert event["data"]["safe_digest"] == digest(b"fixture")
    assert secret[:32] not in json.dumps(event)


@pytest.mark.parametrize("migrate", [False, True])
def test_source_disappearing_during_copy_keeps_the_verified_archive(tmp_path, monkeypatch, migrate):
    import shutil

    path = tmp_path / "audit.log"
    if migrate:
        path.write_text(json.dumps(legacy_event()) + "\n")
    else:
        audit = AuditLogger(path)
        audit.log_event("KEEP", {})
    original = path.read_bytes()
    real_copy = shutil.copyfileobj

    def copy_then_remove_source(source, destination):
        real_copy(source, destination)
        path.unlink()  # Fixture-only concurrent removal, after copying every byte.

    monkeypatch.setattr(shutil, "copyfileobj", copy_then_remove_source)
    if migrate:
        with pytest.raises(AuditLogError):
            AuditLogger(path)
    else:
        assert audit.rotate_log(max_size_bytes=1) is None
    assert not path.exists()
    [archive] = list(tmp_path.glob("audit.*.jsonl"))
    assert archive.read_bytes() == original


@pytest.mark.parametrize("migrate", [False, True])
def test_archive_flush_failure_keeps_the_copy_when_source_has_disappeared(
    tmp_path, monkeypatch, migrate,
):
    import shutil

    path = tmp_path / "audit.log"
    if migrate:
        path.write_text(json.dumps(legacy_event()) + "\n")
    else:
        audit = AuditLogger(path)
        audit.log_event("KEEP", {})
    original = path.read_bytes()
    real_copy = shutil.copyfileobj

    def copy_then_remove_source(source, destination):
        real_copy(source, destination)
        path.unlink()

    def fail_flush(_fd):
        raise OSError("fixture archive flush failure")

    monkeypatch.setattr(shutil, "copyfileobj", copy_then_remove_source)
    monkeypatch.setattr(os, "fsync", fail_flush)
    if migrate:
        with pytest.raises(AuditLogError):
            AuditLogger(path)
    else:
        assert audit.rotate_log(max_size_bytes=1) is None
    assert not path.exists()
    [archive] = list(tmp_path.glob("audit.*.jsonl"))
    assert archive.read_bytes() == original
