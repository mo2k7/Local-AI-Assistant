"""Integrity verification must account for every on-disk audit record."""

import builtins
import os
from pathlib import Path

import pytest

from agent_host.audit_logger import AuditLogger
from agent_host.memory.crypto import CryptoBox


@pytest.mark.parametrize("record", ["{malformed", "[]", "null", "42", "\"text\""])
def test_unreadable_or_non_object_record_fails_verification(tmp_path: Path, record: str) -> None:
    audit = AuditLogger(tmp_path / "audit.jsonl", encrypt=False)
    audit.log_event("CONTROL", {})
    with audit.log_path.open("a") as stream:
        stream.write(record + "\n")

    valid, reason = audit.verify_integrity_chain()

    assert not valid
    assert "2" in reason
    assert record not in reason


def test_wrong_encryption_key_fails_verification(tmp_path: Path) -> None:
    audit = AuditLogger(tmp_path / "audit.jsonl", encrypt=False)
    audit._crypto_box = CryptoBox(os.urandom(32))
    audit.log_event("CONTROL", {})
    audit._crypto_box = CryptoBox(os.urandom(32))

    valid, reason = audit.verify_integrity_chain()

    assert not valid
    assert "1" in reason


def test_io_failure_is_not_a_valid_empty_log(tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> None:
    audit = AuditLogger(tmp_path / "audit.jsonl", encrypt=False)
    audit.log_event("CONTROL", {})
    real_open = builtins.open

    def denied(path: object, mode: str = "r", *args: object, **kwargs: object):
        if path == audit.log_path and mode == "r":
            raise PermissionError("fixture refusal")
        return real_open(path, mode, *args, **kwargs)

    monkeypatch.setattr(builtins, "open", denied)
    valid, reason = audit.verify_integrity_chain()
    assert not valid
    assert "read" in reason.lower()


def test_invalid_utf8_is_a_verification_failure(tmp_path: Path) -> None:
    audit = AuditLogger(tmp_path / "audit.jsonl", encrypt=False)
    audit.log_path.write_bytes(b"\xff\n")
    assert audit.verify_integrity_chain()[0] is False


def test_display_reader_does_not_log_damaged_contents(tmp_path: Path, caplog: pytest.LogCaptureFixture):
    audit = AuditLogger(tmp_path / "audit.jsonl", encrypt=False)
    secret_fixture = "private-fixture-not-for-diagnostic-logs"
    audit.log_path.write_text("{" + secret_fixture + "\n[]\n")

    assert audit.read_events() == []
    assert secret_fixture not in caplog.text


def test_new_empty_log_and_valid_encrypted_chain_verify(tmp_path: Path) -> None:
    audit = AuditLogger(tmp_path / "audit.jsonl", encrypt=False)
    assert audit.verify_integrity_chain() == (True, "ok")
    audit._crypto_box = CryptoBox(os.urandom(32))
    audit.log_event("FIRST", {})
    audit.log_event("SECOND", {})
    assert audit.verify_integrity_chain() == (True, "ok")


@pytest.mark.parametrize("remaining", [0, 1])
def test_known_tail_cannot_be_removed(tmp_path: Path, remaining: int) -> None:
    audit = AuditLogger(tmp_path / "audit.jsonl", encrypt=False)
    audit.log_event("FIRST", {})
    audit.log_event("SECOND", {})
    lines = audit.log_path.read_text().splitlines(keepends=True)
    audit.log_path.write_text("".join(lines[:remaining]))
    assert audit.verify_integrity_chain()[0] is False


def test_known_file_cannot_disappear(tmp_path: Path) -> None:
    audit = AuditLogger(tmp_path / "audit.jsonl", encrypt=False)
    audit.log_event("FIRST", {})
    audit.log_path.unlink()
    assert audit.verify_integrity_chain()[0] is False
