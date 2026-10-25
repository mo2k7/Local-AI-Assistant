"""Audit storage must remain private, durable and coherent across launches."""

import json
import fcntl
import multiprocessing
import os
import stat
import time
from datetime import datetime, timezone
from pathlib import Path

import pytest

from agent_host.audit_logger import AuditLogger
from agent_host.contracts.types.errors import AuditLogError


def _writer(path, start, ready, go):
    # Spawned children do not inherit pytest fixtures. Inject a fixture key before
    # constructing any store; never consult the login Keychain in a child either.
    from agent_host.memory import keychain

    keychain.get_or_create_master_key = lambda: keychain.KeyMaterial(b"k" * 32)
    audit = AuditLogger(Path(path), encrypt=False)
    ready.put(start)
    if not go.wait(10):
        raise RuntimeError("fixture start barrier timed out")
    for index in range(start, start + 20):
        audit.log_event("FIXTURE", {"index": index})
        if index % 4 == 0:
            audit.rotate_log(max_size_bytes=1)


def test_independent_processes_append_and_rotate_without_loss(tmp_path):
    context = multiprocessing.get_context("spawn")
    ready, go = context.Queue(), context.Event()
    path = tmp_path / "audit.jsonl"
    workers = [context.Process(target=_writer, args=(str(path), start, ready, go))
               for start in (0, 20)]
    try:
        for worker in workers:
            worker.start()
        assert {ready.get(timeout=15), ready.get(timeout=15)} == {0, 20}
        go.set()
        for worker in workers:
            worker.join(20)
            assert worker.exitcode == 0
        records = []
        for segment in tmp_path.glob("*.jsonl"):
            reader = AuditLogger(segment, encrypt=False)
            assert reader.verify_integrity_chain() == (True, "ok")
            records.extend(reader.read_events())
        assert sorted(record["data"]["index"] for record in records) == list(range(40))
    finally:
        go.set()
        for worker in workers:
            if worker.is_alive():
                worker.terminate()
                worker.join(5)
            worker.close()
        ready.close()
        ready.join_thread()


def test_second_logger_observes_valid_appends_and_archived_rotation(tmp_path):
    path = tmp_path / "audit.jsonl"
    first, second = AuditLogger(path), AuditLogger(path)
    first.log_event("FIRST", {})
    second.log_event("SECOND", {})
    assert first.verify_integrity_chain() == (True, "ok")
    archived = first.rotate_log(max_size_bytes=1)
    assert archived is not None
    second.log_event("THIRD", {})
    assert second.verify_integrity_chain() == (True, "ok")
    assert [row["event"] for row in second.read_events()] == ["THIRD"]
    assert [row["event"] for row in AuditLogger(archived).read_events()] == ["FIRST", "SECOND"]


@pytest.mark.parametrize("replace_inode", [False, True])
def test_valid_prefix_rollback_cannot_be_followed_by_an_append(tmp_path, replace_inode):
    audit = AuditLogger(tmp_path / "audit.log")
    audit.log_event("FIRST", {})
    prefix = audit.log_path.read_bytes()
    audit.log_event("SECOND", {})
    if replace_inode:
        replacement = tmp_path / "replacement"
        replacement.write_bytes(prefix)
        replacement.replace(audit.log_path)
    else:
        audit.log_path.write_bytes(prefix)
    with pytest.raises(AuditLogError):
        audit.log_event("MUST_NOT_APPEND", {})
    assert audit.log_path.read_bytes() == prefix
    assert not audit.verify_integrity_chain()[0]


@pytest.mark.parametrize("link_kind", ["symlink", "hardlink", "parent_symlink"])
def test_audit_does_not_follow_links_or_modify_their_targets(tmp_path, link_kind):
    target = tmp_path / "target"
    target.mkdir(mode=0o755)
    victim = target / "audit.log"
    victim.write_bytes(b"owner fixture data\n")
    victim.chmod(0o644)
    path = tmp_path / "audit.log"
    if link_kind == "symlink":
        path.symlink_to(victim)
    elif link_kind == "hardlink":
        os.link(victim, path)
    else:
        parent = tmp_path / "alias"
        parent.symlink_to(target, target_is_directory=True)
        path = parent / "audit.log"
    with pytest.raises(AuditLogError):
        AuditLogger(path)
    assert victim.read_bytes() == b"owner fixture data\n"
    assert stat.S_IMODE(victim.stat().st_mode) == 0o644
    assert stat.S_IMODE(target.stat().st_mode) == 0o755


def test_audit_never_chmods_an_existing_shared_parent(tmp_path):
    tmp_path.chmod(0o755)
    AuditLogger(tmp_path / "audit.log").log_event("FIXTURE", {})
    assert stat.S_IMODE(tmp_path.stat().st_mode) == 0o755
    assert stat.S_IMODE((tmp_path / "audit.log").stat().st_mode) == 0o600


def test_acknowledged_append_is_flushed_and_flush_failure_refuses(tmp_path, monkeypatch):
    audit = AuditLogger(tmp_path / "audit.log")
    synced = []
    real_fsync = os.fsync

    def record_sync(fd):
        synced.append(stat.S_ISREG(os.fstat(fd).st_mode))
        real_fsync(fd)

    monkeypatch.setattr(os, "fsync", record_sync)
    audit.log_event("DURABLE", {})
    assert True in synced

    def fail(_fd):
        raise OSError("fixture flush failure")

    monkeypatch.setattr(os, "fsync", fail)
    with pytest.raises(AuditLogError):
        audit.log_event("NOT_ACKNOWLEDGED", {})


def test_untrusted_extra_keys_are_not_outside_the_integrity_check(tmp_path):
    audit = AuditLogger(tmp_path / "audit.log", encrypt=False)
    audit.log_event("FIXTURE", {})
    event = json.loads(audit.log_path.read_text())
    event["unverified_extra"] = "forged"
    audit.log_path.write_text(json.dumps(event) + "\n")
    assert not audit.verify_integrity_chain()[0]


def test_truncated_record_is_not_accepted_or_extended(tmp_path):
    audit = AuditLogger(tmp_path / "audit.log", encrypt=False)
    audit.log_event("FIXTURE", {})
    audit.log_path.write_bytes(audit.log_path.read_bytes().rstrip(b"\n"))
    original = audit.log_path.read_bytes()
    assert not audit.verify_integrity_chain()[0]
    with pytest.raises(AuditLogError):
        audit.log_event("MUST_NOT_APPEND", {})
    assert audit.log_path.read_bytes() == original


@pytest.mark.parametrize("bad_copy", ["short", "same_size_corruption"])
def test_silent_bad_archive_copy_cannot_destroy_original_history(tmp_path, monkeypatch, bad_copy):
    import shutil

    audit = AuditLogger(tmp_path / "audit.jsonl", encrypt=False)
    audit.log_event("KEEP_ORIGINAL", {})
    original = audit.log_path.read_bytes()

    def wrong_copy(source, destination):
        data = source.read()
        destination.write(data[:-1] if bad_copy == "short" else data.replace(b"KEEP", b"FAKE"))

    monkeypatch.setattr(shutil, "copyfileobj", wrong_copy)
    assert audit.rotate_log(max_size_bytes=1) is None
    assert audit.log_path.read_bytes() == original
    assert list(tmp_path.iterdir()) == [audit.log_path]


def test_reading_an_expired_archive_never_rotates_or_appends_to_it(tmp_path):
    audit = AuditLogger(tmp_path / "audit.jsonl")
    audit.log_event("OLD", {}, timestamp=datetime(2000, 1, 1, tzinfo=timezone.utc))
    archive = audit.rotate_log(max_size_bytes=1)
    assert archive is not None
    original = archive.read_bytes()
    reader = AuditLogger(archive)
    assert archive.read_bytes() == original
    assert reader.verify_integrity_chain() == (True, "ok")
    assert reader.prune_older_than(days=1) == 0
    assert reader.rotate_log(max_size_bytes=1) is None
    with pytest.raises(AuditLogError):
        reader.log_event("MUST_NOT_APPEND", {})
    assert archive.read_bytes() == original


def test_a_forged_rotation_archive_does_not_reset_the_known_tail(tmp_path):
    path = tmp_path / "audit.jsonl"
    first, second = AuditLogger(path), AuditLogger(path)
    first.log_event("KEEP", {})
    second.log_event("KEEP_TOO", {})
    archive = first.rotate_log(max_size_bytes=1)
    assert archive is not None
    archive.write_bytes(b"forged archive\n")
    with pytest.raises(AuditLogError):
        second.log_event("MUST_NOT_APPEND", {})
    assert not path.exists()


def test_partial_write_is_preserved_and_blocks_further_appends(tmp_path, monkeypatch):
    audit = AuditLogger(tmp_path / "audit.log")
    audit.log_event("FIRST", {})
    prefix = audit.log_path.read_bytes()
    real_write = os.write
    calls = 0

    def fail_mid_record(fd, raw):
        nonlocal calls
        calls += 1
        if calls == 1:
            return real_write(fd, raw[:20])
        raise OSError("fixture partial write")

    with monkeypatch.context() as patch:
        patch.setattr(os, "write", fail_mid_record)
        with pytest.raises(AuditLogError):
            audit.log_event("SECOND", {})
    damaged = audit.log_path.read_bytes()
    assert damaged.startswith(prefix) and len(damaged) == len(prefix) + 20
    assert not audit.verify_integrity_chain()[0]
    with pytest.raises(AuditLogError):
        audit.log_event("THIRD", {})
    assert audit.log_path.read_bytes() == damaged


def test_fifo_is_refused_without_blocking(tmp_path):
    path = tmp_path / "audit.log"
    os.mkfifo(path)
    with pytest.raises(AuditLogError):
        AuditLogger(path)
    assert stat.S_ISFIFO(path.stat().st_mode)


def test_audit_uses_the_canonical_clock(tmp_path):
    class FixtureClock:
        def wall_ms(self):
            return 1792800000123

        def monotonic_ms(self):
            return 1000

    audit = AuditLogger(tmp_path / "audit.log", clock=FixtureClock())
    audit.log_event("FIXTURE", {})
    [record] = audit.read_events()
    assert record["timestamp"] == datetime.fromtimestamp(
        1792800000.123, tz=timezone.utc,
    ).isoformat()


def test_directory_lock_contention_fails_within_a_bound(tmp_path, monkeypatch):
    fd = os.open(tmp_path, os.O_RDONLY | os.O_DIRECTORY)
    try:
        fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
        monkeypatch.setattr(AuditLogger, "_LOCK_TIMEOUT_MS", 20)
        started = time.monotonic()
        with pytest.raises(AuditLogError, match="busy"):
            AuditLogger(tmp_path / "audit.log")
        assert time.monotonic() - started < 1
        assert not (tmp_path / "audit.log").exists()
    finally:
        os.close(fd)


@pytest.mark.parametrize("event,data", [(None, {}), (17, {}), ("FIXTURE", []), ("FIXTURE", None)])
def test_invalid_typed_payload_cannot_poison_a_valid_chain(tmp_path, event, data):
    audit = AuditLogger(tmp_path / "audit.log")
    audit.log_event("VALID", {})
    original = audit.log_path.read_bytes()
    with pytest.raises(AuditLogError):
        audit.log_event(event, data)
    assert audit.log_path.read_bytes() == original
    assert audit.verify_integrity_chain() == (True, "ok")


def test_oversized_on_disk_record_fails_before_any_append(tmp_path):
    from agent_host.memory.audit_codec import MAX_RECORD_BYTES

    audit = AuditLogger(tmp_path / "audit.log")
    audit.log_path.write_bytes(b"x" * (MAX_RECORD_BYTES + 1) + b"\n")
    assert not audit.verify_integrity_chain()[0]
    with pytest.raises(AuditLogError):
        audit.log_event("MUST_NOT_APPEND", {})
    assert audit.log_path.stat().st_size == MAX_RECORD_BYTES + 2


@pytest.mark.parametrize("mode", [0o777, 0o770])
def test_parent_writable_by_other_users_is_refused_without_chmod(tmp_path, mode):
    tmp_path.chmod(mode)
    with pytest.raises(AuditLogError):
        AuditLogger(tmp_path / "audit.log")
    assert stat.S_IMODE(tmp_path.stat().st_mode) == mode
    assert not (tmp_path / "audit.log").exists()


def test_sticky_shared_parent_still_allows_a_private_audit_file(tmp_path):
    tmp_path.chmod(0o1777)
    audit = AuditLogger(tmp_path / "audit.log")
    audit.log_event("FIXTURE", {})
    assert stat.S_IMODE(tmp_path.stat().st_mode) == 0o1777
    assert stat.S_IMODE(audit.log_path.stat().st_mode) == 0o600
