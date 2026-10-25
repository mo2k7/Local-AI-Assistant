"""Retention must not rewrite a chain or discard its forensic evidence."""

from datetime import datetime, timezone
import json
import os
from pathlib import Path

import pytest

from agent_host.audit_logger import AuditLogger
from agent_host.memory.crypto import CryptoBox

OLD = datetime(2000, 1, 1, tzinfo=timezone.utc)


@pytest.mark.parametrize("encrypted", [False, True])
def test_mixed_age_segment_is_preserved_byte_for_byte(tmp_path: Path, encrypted: bool):
    audit = AuditLogger(tmp_path / "audit.jsonl", encrypt=False)
    if encrypted:
        audit._crypto_box = CryptoBox(os.urandom(32))
    audit.log_event("OLD", {}, timestamp=OLD)
    audit.log_event("NEW", {})
    original = audit.log_path.read_bytes()

    assert audit.prune_older_than(days=30) == 0
    assert audit.log_path.read_bytes() == original
    assert audit.verify_integrity_chain() == (True, "ok")


@pytest.mark.parametrize("encrypted", [False, True])
def test_expired_segment_is_archived_unchanged(tmp_path: Path, encrypted: bool):
    audit = AuditLogger(tmp_path / "audit.jsonl", encrypt=False)
    if encrypted:
        audit._crypto_box = CryptoBox(os.urandom(32))
    audit.log_event("OLD-1", {}, timestamp=OLD)
    audit.log_event("OLD-2", {}, timestamp=OLD)
    original = audit.log_path.read_bytes()

    assert audit.prune_older_than(days=30) == 2
    archives = [path for path in tmp_path.iterdir() if path != audit.log_path]
    assert len(archives) == 1
    assert archives[0].read_bytes() == original
    audit.log_event("NEW", {})
    assert audit.verify_integrity_chain() == (True, "ok")
    assert [event["event"] for event in audit.read_events()] == ["NEW"]


@pytest.mark.parametrize("record", ["{broken", "[]", json.dumps({"event": "NO-TIME"}),
                                    json.dumps({"timestamp": "not-a-time"})])
def test_unreadable_or_undated_record_preserves_entire_segment(tmp_path: Path, record: str):
    audit = AuditLogger(tmp_path / "audit.jsonl", encrypt=False)
    audit.log_event("OLD", {}, timestamp=OLD)
    with audit.log_path.open("a") as stream:
        stream.write(record + "\n")
    original = audit.log_path.read_bytes()

    assert audit.prune_older_than(days=30) == 0
    assert audit.log_path.read_bytes() == original


def test_failed_archive_does_not_claim_retention_succeeded(tmp_path: Path, monkeypatch):
    audit = AuditLogger(tmp_path / "audit.jsonl", encrypt=False)
    audit.log_event("OLD", {}, timestamp=OLD)
    original = audit.log_path.read_bytes()
    monkeypatch.setattr(audit, "rotate_log", lambda **_: None)

    assert audit.prune_older_than(days=30) == 0
    assert audit.log_path.read_bytes() == original


def test_disabled_retention_leaves_old_history_unchanged(tmp_path: Path):
    audit = AuditLogger(tmp_path / "audit.jsonl", encrypt=False)
    audit.log_event("OLD", {}, timestamp=OLD)
    original = audit.log_path.read_bytes()
    assert audit.prune_older_than(days=0) == 0
    assert audit.log_path.read_bytes() == original
