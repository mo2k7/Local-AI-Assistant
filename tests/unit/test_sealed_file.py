"""WP0.2: bounded, private, atomic encrypted documents; no owner data or Keychain."""

from __future__ import annotations

import json
import os
import stat
import subprocess
import sys
import uuid
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

import pytest

from agent_host.adapters.tools.shell.allow_store import ExactCommandAllowStore
from agent_host.contracts.types.errors import AdapterError
from agent_host.memory.crypto import CryptoBox
from agent_host.memory.private_files import open_directory
from agent_host.memory.sealed_file import SealedDocument

KEY = bytes(range(32))
AAD = b"test-doc:v1"


@pytest.fixture
def path(tmp_path):
    return tmp_path / "private-store" / "document.bin"


@pytest.fixture
def document(path):
    return SealedDocument(path, KEY, AAD, 16_384)


def write_private(path: Path, data: bytes) -> None:
    path.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
    path.write_bytes(data)
    path.chmod(0o600)


def test_missing_file_is_missing(document, caplog):
    loaded = document.load()
    assert (loaded.state, loaded.document, loaded.problem) == ("missing", None, None)
    assert not caplog.records


def test_round_trip(document, path):
    value = {"schema_version": 1, "x": [1], "text": "private \u00e9"}
    document.save(value)
    loaded = document.load()
    assert loaded.state == "ok" and loaded.document == value and loaded.problem is None
    assert document.path == path
    assert b"private" not in path.read_bytes()
    assert stat.S_IMODE(path.stat().st_mode) == 0o600
    assert stat.S_IMODE(path.parent.stat().st_mode) == 0o700


def test_document_is_read_only(document):
    document.save({"x": 1})
    with pytest.raises(TypeError):
        document.load().document["x"] = 2


def test_each_load_observes_revocation_and_tampering(document, path):
    document.save({"allow": True})
    assert document.load().state == "ok"
    path.write_bytes(b"tampered")
    assert document.load().state == "damaged"
    path.unlink()
    assert document.load().state == "missing"


def test_symlink_is_damaged(document, path):
    document.save({"x": 1})
    target = path.with_name("target.bin")
    path.rename(target)
    path.symlink_to(target)
    assert document.load().problem == "unsafe_file"


@pytest.mark.parametrize("kind", ["loose_mode", "directory", "fifo", "foreign_owner"])
def test_unsafe_file_is_damaged(document, path, kind, monkeypatch):
    if kind == "directory":
        path.mkdir(parents=True)
    elif kind == "fifo":
        path.parent.mkdir()
        os.mkfifo(path, 0o600)
    else:
        document.save({"x": 1})
        if kind == "loose_mode":
            path.chmod(0o644)
        else:
            real_uid = os.getuid()
            monkeypatch.setattr(os, "getuid", lambda: real_uid + 1)
    loaded = document.load()
    assert loaded.state == "damaged" and loaded.problem == "unsafe_file"
    assert loaded.document is None


def test_oversize_is_damaged(document, path):
    write_private(path, b"x" * 16_385)
    assert document.load().problem == "too_large"


@pytest.mark.parametrize("change", ["tampered_byte", "other_aad", "other_key", "non_ascii"])
def test_invalid_ciphertext_is_damaged(document, path, change, caplog):
    document.save({"sensitive": "do not log this"})
    if change == "tampered_byte":
        payload = json.loads(path.read_text())
        text = payload["ciphertext"]
        payload["ciphertext"] = ("A" if text[0] != "A" else "B") + text[1:]
        path.write_text(json.dumps(payload))
    elif change == "other_aad":
        document = SealedDocument(path, KEY, b"other:v1", 16_384)
    elif change == "other_key":
        document = SealedDocument(path, bytes(reversed(KEY)), AAD, 16_384)
    else:
        path.write_bytes(b"\xff")
    loaded = document.load()
    assert loaded.state == "damaged" and loaded.problem == "decrypt_failed"
    assert not caplog.records


@pytest.mark.parametrize(("plain", "problem"), [
    ("not json", "not_json"), ("[1]", "not_object"), ("null", "not_object"),
    ('{"x":NaN}', "not_json"),
])
def test_invalid_plaintext_is_damaged(document, path, plain, problem):
    write_private(path, CryptoBox(KEY).encrypt_text(plain, AAD).encode())
    assert document.load().problem == problem


def test_json_parser_resource_error_is_damaged(document, monkeypatch):
    document.save({"x": 1})
    real_loads = json.loads

    def exhausted_parser(value, **kwargs):
        # Only the plaintext parser: CryptoBox must still parse its envelope.
        if "parse_constant" in kwargs:
            raise RecursionError("injected parser resource limit")
        return real_loads(value, **kwargs)

    monkeypatch.setattr(json, "loads", exhausted_parser)
    assert document.load().problem == "not_json"


@pytest.mark.parametrize("value", [{"x": float("nan")}, {"x": object()}])
def test_save_refuses_nan_and_non_json(document, path, value):
    document.save({"x": 1})
    before = path.read_bytes()
    with pytest.raises(AdapterError):
        document.save(value)
    assert path.read_bytes() == before


def test_save_over_cap_raises(path):
    document = SealedDocument(path, KEY, AAD, 64)
    with pytest.raises(AdapterError):
        document.save({"x": "too big even after encryption"})
    assert not path.exists()
    assert not path.parent.exists() or not list(path.parent.iterdir())


@pytest.mark.parametrize("operation", ["replace", "fsync"])
def test_precommit_failure_keeps_old_document(document, path, monkeypatch, operation):
    document.save({"version": 1})
    before = path.read_bytes()

    def fail(*args, **kwargs):
        raise OSError("injected write failure")

    with monkeypatch.context() as scoped:
        scoped.setattr(os, operation, fail)
        with pytest.raises(AdapterError):
            document.save({"version": 2})
    assert path.read_bytes() == before
    assert document.load().document == {"version": 1}
    assert list(path.parent.iterdir()) == [path]


def test_crash_before_replace_keeps_old_document(document, path):
    document.save({"version": 1})
    script = """
import os, sys
from pathlib import Path
sys.path.insert(0, sys.argv[2])
from agent_host.memory.sealed_file import SealedDocument
doc = SealedDocument(Path(sys.argv[1]), bytes(range(32)), b'test-doc:v1', 16384)
os.replace = lambda *a, **kw: os._exit(37)
doc.save({'version': 2})
"""
    result = subprocess.run([sys.executable, "-I", "-c", script, str(path),
                             str(Path(__file__).resolve().parents[2])],
                            capture_output=True, timeout=10, check=False)
    assert result.returncode == 37, result.stderr.decode()
    assert document.load().document == {"version": 1}
    document.save({"version": 3})
    assert document.load().document == {"version": 3}


def test_loose_parent_directory_is_tightened(document, path):
    path.parent.mkdir(mode=0o755)
    path.parent.chmod(0o755)
    document.save({"x": 1})
    assert stat.S_IMODE(path.parent.stat().st_mode) == 0o700


def test_concurrent_saves_leave_one_valid_document(document, path):
    def save_many(worker):
        other = SealedDocument(path, KEY, AAD, 16_384)
        for number in range(50):
            other.save({"worker": worker, "number": number})

    with ThreadPoolExecutor(max_workers=8) as pool:
        list(pool.map(save_many, range(8)))
    loaded = document.load()
    assert loaded.state == "ok" and loaded.document["number"] == 49
    assert loaded.document["worker"] in range(8)
    assert list(path.parent.iterdir()) == [path]


@pytest.mark.parametrize(("key", "aad", "cap"), [
    (b"short", AAD, 1000), (KEY, b"", 1000), (KEY, "text", 1000),
    (KEY, AAD, 0), (KEY, AAD, -1), (KEY, AAD, True), (KEY, AAD, 1.5),
])
def test_constructor_validates_key_aad_and_cap(path, key, aad, cap):
    with pytest.raises(ValueError):
        SealedDocument(path, key, aad, cap)


def test_allow_store_file_format_unchanged(path):
    store = ExactCommandAllowStore(path, KEY)
    store.add("ls")
    plain = CryptoBox(KEY).decrypt_text(path.read_text(), b"shell-allow:v1")
    assert json.loads(plain) == {"version": 1, "commands": ["ls"]}
    # A pre-migration file uses the original CryptoBox/AAD/JSON format.
    write_private(path, CryptoBox(KEY).encrypt_text(
        json.dumps({"version": 1, "commands": ["git status"]}, ensure_ascii=True,
                   allow_nan=False), b"shell-allow:v1",
    ).encode())
    assert store.list() == ["git status"]
    store.remove("git status")
    assert store.list() == []


def test_shared_home_parent_is_refused_without_chmod(tmp_path, monkeypatch):
    home = tmp_path / "home"
    home.mkdir(mode=0o755)
    home.chmod(0o755)
    monkeypatch.setenv("HOME", str(home))
    for parent in (home, tmp_path, Path("/"), Path("/tmp"), Path("/private/var")):
        with pytest.raises(ValueError, match="dedicated"):
            SealedDocument(parent / "settings.bin", KEY, AAD, 1000)
    assert stat.S_IMODE(home.stat().st_mode) == 0o755
    assert not (home / "settings.bin").exists()


def test_parent_at_or_above_configured_root_is_refused(tmp_path):
    workspace = tmp_path / "workspace"
    with pytest.raises(ValueError, match="dedicated"):
        SealedDocument(workspace / "settings.bin", KEY, AAD, 1000,
                       shared_roots=(workspace / "project",))
    assert not workspace.exists()


def test_parent_link_is_never_followed_after_construction(document, path, tmp_path):
    document.save({"version": 1})
    held = path.parent.with_name("original-store")
    path.parent.rename(held)
    other = tmp_path / "unrelated"
    other.mkdir(mode=0o755)
    other.chmod(0o755)
    path.parent.symlink_to(other, target_is_directory=True)
    assert document.load().state == "damaged"
    with pytest.raises(AdapterError):
        document.save({"version": 2})
    assert not list(other.iterdir())
    assert stat.S_IMODE(other.stat().st_mode) == 0o755
    original = SealedDocument(held / path.name, KEY, AAD, 16_384)
    assert original.load().document == {"version": 1}


def test_replaced_parent_does_not_redirect_atomic_save(document, path, tmp_path, monkeypatch):
    document.save({"version": 1})
    before = path.read_bytes()
    held = path.parent.with_name("original-store")
    other = tmp_path / "unrelated"
    other.mkdir()
    real_replace = os.replace
    swapped = []

    def swap_before_replace(*args, **kwargs):
        path.parent.rename(held)
        path.parent.symlink_to(other, target_is_directory=True)
        swapped.append(True)
        return real_replace(*args, **kwargs)

    monkeypatch.setattr(os, "replace", swap_before_replace)
    document.save({"version": 2})
    assert swapped and not list(other.iterdir())
    assert (held / path.name).read_bytes() != before
    assert SealedDocument(held / path.name, KEY, AAD, 16_384).load().document == {"version": 2}


@pytest.mark.parametrize("error_type", [OSError, FileNotFoundError])
def test_load_read_failure_is_typed(document, monkeypatch, error_type):
    document.save({"x": 1})

    def fail(*args, **kwargs):
        raise error_type("injected read failure")

    monkeypatch.setattr(os, "fdopen", fail)
    assert document.load().problem == "io_error"


@pytest.mark.parametrize("target", ["file", "directory"])
def test_load_close_failure_is_typed(document, path, monkeypatch, target):
    document.save({"x": 1})
    inode = (path if target == "file" else path.parent).stat().st_ino
    real_close = os.close
    failed = []

    def fail_once(descriptor):
        hit = os.fstat(descriptor).st_ino == inode and not failed
        real_close(descriptor)
        if hit:
            failed.append(True)
            raise OSError("injected close failure")

    with monkeypatch.context() as scoped:
        scoped.setattr(os, "close", fail_once)
        loaded = document.load()
    assert failed and loaded.state == "damaged" and loaded.problem == "io_error"


def test_save_close_failure_is_wrapped(document, path, monkeypatch):
    document.save({"version": 1})
    inode = path.parent.stat().st_ino
    real_close = os.close
    failed = []

    def fail_once(descriptor):
        hit = os.fstat(descriptor).st_ino == inode and not failed
        real_close(descriptor)
        if hit:
            failed.append(True)
            raise OSError("injected close failure")

    with monkeypatch.context() as scoped:
        scoped.setattr(os, "close", fail_once)
        with pytest.raises(AdapterError):
            document.save({"version": 2})
    assert failed and document.load().document == {"version": 2}
    assert list(path.parent.iterdir()) == [path]


def test_exclusive_temp_collision_does_not_delete_unowned_file(document, path, monkeypatch):
    document.save({"version": 1})
    before = path.read_bytes()
    fixed = uuid.UUID(int=42)
    pending = path.with_name(".pending-" + fixed.hex)
    pending.write_bytes(b"belongs to another writer")
    monkeypatch.setattr(uuid, "uuid4", lambda: fixed)
    with pytest.raises(AdapterError):
        document.save({"version": 2})
    assert pending.read_bytes() == b"belongs to another writer"
    assert path.read_bytes() == before


def test_read_limit_holds_when_file_grows_after_stat(document, path, monkeypatch):
    write_private(path, b"x" * 16_385)
    inode = path.stat().st_ino
    real_fstat = os.fstat

    def earlier_stat(descriptor):
        info = real_fstat(descriptor)
        if info.st_ino == inode:
            fields = list(info)
            fields[6] = 1  # st_size before a racing writer appended to the file.
            return os.stat_result(fields)
        return info

    monkeypatch.setattr(os, "fstat", earlier_stat)
    assert document.load().problem == "too_large"


def test_parent_walk_closes_child_if_previous_close_fails(path, monkeypatch):
    path.parent.mkdir()
    real_open, real_close = os.open, os.close
    opened, closed = [], []

    def track_open(*args, **kwargs):
        fd = real_open(*args, **kwargs)
        opened.append(fd)
        return fd

    def fail_first_close(fd):
        real_close(fd)
        closed.append(fd)
        if len(closed) == 1:
            raise OSError("injected parent close failure")

    with monkeypatch.context() as scoped:
        scoped.setattr(os, "open", track_open)
        scoped.setattr(os, "close", fail_first_close)
        with pytest.raises(OSError):
            open_directory(path.parent)
    assert set(opened) == set(closed)
