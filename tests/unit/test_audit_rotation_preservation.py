"""Rotation preserves immutable segments even under collisions and failures."""

from concurrent.futures import ThreadPoolExecutor
from datetime import datetime, timezone
import json
import os
from pathlib import Path
import shutil
import stat

import pytest

from agent_host.audit_logger import AuditLogger


def test_same_second_rotations_preserve_every_segment(tmp_path: Path):
    class FrozenClock:
        def wall_ms(self):
            return int(datetime(2026, 10, 23, tzinfo=timezone.utc).timestamp() * 1000)

        def monotonic_ms(self):
            return 1000

    audit = AuditLogger(tmp_path / "audit.jsonl", encrypt=False, clock=FrozenClock())
    audit.log_event("FIRST", {})
    original = audit.log_path.read_bytes()
    first = audit.rotate_log(max_size_bytes=1)
    assert first is not None
    audit.log_event("SECOND", {})
    second = audit.rotate_log(max_size_bytes=1)

    assert second is not None and second != first
    assert first.read_bytes() == original
    assert stat.S_IMODE(first.stat().st_mode) == 0o600
    assert stat.S_IMODE(second.stat().st_mode) == 0o600
    for archive in (first, second):
        assert AuditLogger(archive, encrypt=False).verify_integrity_chain() == (True, "ok")


def test_append_after_rotation_starts_a_valid_segment(tmp_path: Path):
    audit = AuditLogger(tmp_path / "audit.jsonl", encrypt=False)
    audit.log_event("OLD", {})
    archive = audit.rotate_log(max_size_bytes=1)
    assert archive is not None
    audit.log_event("NEW", {})
    assert audit.verify_integrity_chain() == (True, "ok")
    assert [record["event"] for record in audit.read_events()] == ["NEW"]


def test_notification_failure_cannot_remove_the_committed_archive(tmp_path: Path, monkeypatch):
    audit = AuditLogger(tmp_path / "audit.jsonl", encrypt=False)
    audit.log_event("PRESERVE", {})
    original = audit.log_path.read_bytes()

    def fail_notification(*args, **kwargs):
        raise OSError("fixture diagnostic handler failure")

    with monkeypatch.context() as patch:
        patch.setattr("agent_host.audit_logger.logger.info", fail_notification)
        with pytest.raises(OSError, match="diagnostic handler"):
            audit.rotate_log(max_size_bytes=1)

    archives = list(tmp_path.glob("*.jsonl"))
    assert len(archives) == 1 and archives[0] != audit.log_path
    assert archives[0].read_bytes() == original
    assert AuditLogger(archives[0], encrypt=False).verify_integrity_chain() == (True, "ok")
    audit.log_event("NEW", {})
    assert audit.verify_integrity_chain() == (True, "ok")
    assert [record["event"] for record in audit.read_events()] == ["NEW"]


@pytest.mark.parametrize("failure", ["copy", "fsync", "unlink"])
def test_failed_rotation_preserves_the_active_file(tmp_path: Path, monkeypatch, failure: str):
    audit = AuditLogger(tmp_path / "audit.jsonl", encrypt=False)
    audit.log_event("PRESERVE", {})
    original = audit.log_path.read_bytes()
    original_unlink = os.unlink

    def fail_copy(source, destination, *args, **kwargs):
        destination.write(b"partial")
        raise OSError("fixture copy failure")

    def fail_fsync(_fd):
        raise OSError("fixture flush failure")

    def fail_active_unlink(path, *args, **kwargs):
        if Path(path) == audit.log_path or (
            path == audit.log_path.name and kwargs.get("dir_fd") is not None
        ):
            raise OSError("fixture unlink failure")
        return original_unlink(path, *args, **kwargs)

    if failure == "copy":
        monkeypatch.setattr(shutil, "copyfileobj", fail_copy)
    elif failure == "fsync":
        monkeypatch.setattr(os, "fsync", fail_fsync)
    else:
        monkeypatch.setattr(os, "unlink", fail_active_unlink)

    assert audit.rotate_log(max_size_bytes=1) is None
    assert audit.log_path.read_bytes() == original
    assert list(tmp_path.iterdir()) == [audit.log_path]
    assert audit.verify_integrity_chain() == (True, "ok")


def test_concurrent_writes_and_rotation_lose_no_events(tmp_path: Path):
    audit = AuditLogger(tmp_path / "audit.jsonl", encrypt=False)

    def write_batch(start: int):
        for index in range(start, start + 25):
            audit.log_event("FIXTURE", {"index": index})

    def rotate():
        for _ in range(25):
            audit.rotate_log(max_size_bytes=1)

    with ThreadPoolExecutor(max_workers=3) as pool:
        tasks = [pool.submit(write_batch, 0), pool.submit(write_batch, 25), pool.submit(rotate)]
        for task in tasks:
            task.result(timeout=10)

    records = [json.loads(line) for path in tmp_path.glob("*.jsonl")
               for line in path.read_text().splitlines()]
    assert sorted(record["data"]["index"] for record in records) == list(range(50))
    assert audit.verify_integrity_chain() == (True, "ok")


def test_archive_and_directory_are_flushed_before_removing_active(tmp_path: Path, monkeypatch):
    audit = AuditLogger(tmp_path / "audit.jsonl", encrypt=False)
    audit.log_event("PRESERVE", {})
    synced = []
    original_fsync, original_unlink = os.fsync, os.unlink

    def record_sync(fd):
        synced.append("directory" if stat.S_ISDIR(os.fstat(fd).st_mode) else "file")
        return original_fsync(fd)

    def check_unlink(path, *args, **kwargs):
        if Path(path) == audit.log_path or (
            path == audit.log_path.name and kwargs.get("dir_fd") is not None
        ):
            assert synced == ["file", "directory"]
        return original_unlink(path, *args, **kwargs)

    monkeypatch.setattr(os, "fsync", record_sync)
    monkeypatch.setattr(os, "unlink", check_unlink)
    assert audit.rotate_log(max_size_bytes=1) is not None
