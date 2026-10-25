"""Offline export supports both generations without modifying audit evidence."""

import hashlib
import json
import stat
from datetime import datetime, timezone

import pytest

from agent_host.audit_logger import AuditLogger
from agent_host.memory.crypto import CryptoBox
from agent_host.memory import keychain
from agent_host.tools.decrypt_audit import main


def _legacy_line(encrypted):
    event = {"timestamp": datetime.now(timezone.utc).isoformat(), "event": "LEGACY", "data": {}}
    tag = hashlib.sha256(("|" + json.dumps(event, sort_keys=True)).encode()).hexdigest()
    line = json.dumps({**event, "integrity": {
        "version": "sha256-chain-v1", "prev_hash": "", "entry_hash": tag,
    }})
    if encrypted:
        line = CryptoBox(b"k" * 32).encrypt_text(line, b"audit-log-entry")
    return line + "\n"


@pytest.mark.parametrize("encrypted", [False, True])
def test_legacy_archive_export_is_read_only(tmp_path, capsys, encrypted):
    path = tmp_path / "archive.jsonl"
    original = _legacy_line(encrypted)
    path.write_text(original)
    path.chmod(0o400)
    main([str(path)])
    output = capsys.readouterr()
    assert json.loads(output.out)["event"] == "LEGACY"
    assert output.err == ""
    assert path.read_text() == original
    assert stat.S_IMODE(path.stat().st_mode) == 0o400
    assert list(tmp_path.iterdir()) == [path]


@pytest.mark.parametrize("existing", ["file", "symlink", "input"])
def test_export_never_truncates_an_existing_destination(tmp_path, existing):
    audit = AuditLogger(tmp_path / "audit.jsonl")
    audit.log_event("FIXTURE", {})
    original = audit.log_path.read_bytes()
    victim = tmp_path / "owner-data"
    victim.write_bytes(b"PRIVATE_OWNER_FIXTURE")
    destination = victim
    if existing == "symlink":
        destination = tmp_path / "alias"
        destination.symlink_to(victim)
    elif existing == "input":
        destination = audit.log_path
    with pytest.raises(SystemExit) as caught:
        main([str(audit.log_path), "--output", str(destination)])
    assert caught.value.code == 1
    assert victim.read_bytes() == b"PRIVATE_OWNER_FIXTURE"
    assert audit.log_path.read_bytes() == original


def test_export_file_is_private_from_creation(tmp_path):
    audit = AuditLogger(tmp_path / "audit.jsonl")
    audit.log_event("FIXTURE", {})
    destination = tmp_path / "export.jsonl"
    main([str(audit.log_path), "--output", str(destination)])
    assert stat.S_IMODE(destination.stat().st_mode) == 0o600
    assert json.loads(destination.read_text())["event"] == "FIXTURE"


def test_corrupt_tail_prevents_export_of_an_apparently_complete_prefix(tmp_path, capsys):
    audit = AuditLogger(tmp_path / "audit.jsonl")
    audit.log_event("FIXTURE", {})
    with audit.log_path.open("ab") as stream:
        stream.write(b"PRIVATE_DAMAGED_FIXTURE\n")
    with pytest.raises(SystemExit) as caught:
        main([str(audit.log_path)])
    assert caught.value.code == 1
    captured = capsys.readouterr()
    assert captured.out == ""
    assert "PRIVATE_DAMAGED_FIXTURE" not in captured.err


def test_export_never_creates_a_missing_keychain_entry(tmp_path, monkeypatch):
    path = tmp_path / "archive.jsonl"
    path.write_text(_legacy_line(True))
    monkeypatch.setattr(keychain, "_load_from_keychain", lambda: None)

    def forbid(*args, **kwargs):
        pytest.fail("Read-only export must not create or replace a Keychain entry")

    monkeypatch.setattr(keychain, "_persist_to_keychain", forbid)
    with pytest.raises(SystemExit) as caught:
        main([str(path)])
    assert caught.value.code == 1


def test_export_preserves_a_valid_json_surrogate_without_encoding_failure(tmp_path):
    audit = AuditLogger(tmp_path / "audit.jsonl")
    audit.log_event("FIXTURE", {"label": "\\ud800".encode().decode("unicode_escape")})
    destination = tmp_path / "export.jsonl"
    main([str(audit.log_path), "--output", str(destination)])
    [original] = audit.read_events()
    assert json.loads(destination.read_text()) == original
