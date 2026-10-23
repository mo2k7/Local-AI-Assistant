"""Exact-command allow store for the sandboxed shell tool (Task S2).

Hermetic: a fixed in-test key, ``tmp_path`` files, no Keychain.
"""

from __future__ import annotations

import json
import logging
import os
import stat
from pathlib import Path

import pytest

from agent_host.adapters.tools.shell import allow_store
from agent_host.adapters.tools.shell.allow_store import ExactCommandAllowStore
from agent_host.contracts.types.errors import AdapterError
from agent_host.memory.crypto import CryptoBox

KEY = bytes(range(32))
OTHER_KEY = bytes(range(1, 33))


@pytest.fixture
def path(tmp_path: Path) -> Path:
    return tmp_path / "shell" / "allow.bin"


@pytest.fixture
def store(path: Path) -> ExactCommandAllowStore:
    return ExactCommandAllowStore(path, KEY)


def _seal(plaintext: str, *, key: bytes = KEY, aad: bytes | None = None) -> bytes:
    """Encrypt ``plaintext`` the way the store does (valid ciphertext, arbitrary content)."""
    box = CryptoBox(key)
    return box.encrypt_text(plaintext, allow_store._AAD if aad is None else aad).encode()


def _write_private(path: Path, data: bytes) -> None:
    path.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
    path.write_bytes(data)
    path.chmod(0o600)


def test_exact_match_only(store: ExactCommandAllowStore) -> None:
    store.add("git push")

    assert store.is_allowed("git push")
    assert not store.is_allowed("git push origin main")
    assert not store.is_allowed("git")
    assert not store.is_allowed("git  push")
    assert not store.is_allowed("GIT PUSH")
    assert not store.is_allowed("git push;")
    assert not store.is_allowed("git push\nrm -rf ~")
    assert not store.is_allowed("")

    # The approval is for exactly that string, not a prefix of a longer one.
    store.add("git push origin main")
    assert store.is_allowed("git push origin main")
    assert not store.is_allowed("git push origin")


def test_surrounding_whitespace_only_is_ignored(store: ExactCommandAllowStore) -> None:
    store.add("  ls -la \n")

    assert store.list() == ["ls -la"]
    assert store.is_allowed("ls -la")
    assert store.is_allowed("\t ls -la\r\n")
    assert not store.is_allowed("ls  -la")
    # Unicode whitespace is not shell whitespace: it must not widen a match.
    assert not store.is_allowed("ls -la ")
    assert not store.is_allowed(" ls -la")


def test_blank_commands_are_never_allowed(store: ExactCommandAllowStore) -> None:
    for blank in ("", "   ", "\n\t"):
        with pytest.raises(ValueError):
            store.add(blank)
        assert not store.is_allowed(blank)
    assert store.list() == []


def test_persist_and_reload(path: Path, store: ExactCommandAllowStore) -> None:
    store.add("git status")
    store.add("ls -la")
    store.add("git status")  # idempotent

    reloaded = ExactCommandAllowStore(path, KEY)
    assert reloaded.list() == ["git status", "ls -la"]
    assert reloaded.is_allowed("git status")
    assert not reloaded.is_allowed("git status -s")

    # Encrypted at rest, private on disk.
    blob = path.read_bytes()
    assert b"git status" not in blob and b"ls -la" not in blob
    assert stat.S_IMODE(path.stat().st_mode) == 0o600
    assert stat.S_IMODE(path.parent.stat().st_mode) == 0o700
    # Atomic write leaves no temp files behind.
    assert [p.name for p in path.parent.iterdir()] == ["allow.bin"]

    # A different key cannot read it and fails closed.
    assert ExactCommandAllowStore(path, OTHER_KEY).list() == []


def test_missing_file_is_empty_without_warning(
    path: Path, store: ExactCommandAllowStore, caplog: pytest.LogCaptureFixture
) -> None:
    with caplog.at_level(logging.WARNING):
        assert store.list() == []
        assert not store.is_allowed("ls")
    assert caplog.records == []
    assert not path.exists()


def test_tampered_file_fails_closed_empty(
    path: Path, store: ExactCommandAllowStore, caplog: pytest.LogCaptureFixture
) -> None:
    store.add("git status")
    original = path.read_bytes()
    tampered = bytearray(original)
    tampered[len(tampered) // 2] ^= 0x01
    path.write_bytes(bytes(tampered))

    with caplog.at_level(logging.WARNING):
        # Same instance sees the tampering (the file is re-read, not cached) ...
        assert not store.is_allowed("git status")
        assert store.list() == []
        # ... and so does a fresh one.
        fresh = ExactCommandAllowStore(path, KEY)
        assert not fresh.is_allowed("git status")
        assert fresh.list() == []
    assert any(r.levelno == logging.WARNING for r in caplog.records)
    assert "git status" not in caplog.text

    # Garbage, truncation and an empty file all behave the same way.
    for junk in (b"", b"not an encrypted blob", original[:10], b"\xff\xfe\x00"):
        path.write_bytes(junk)
        path.chmod(0o600)
        assert not store.is_allowed("git status")
        assert store.list() == []

    # A tampered file is never trusted, but a new approval starts a fresh valid file.
    path.write_bytes(bytes(tampered))
    store.add("ls")
    assert store.list() == ["ls"]
    assert not store.is_allowed("git status")
    assert ExactCommandAllowStore(path, KEY).list() == ["ls"]


def test_remove(path: Path, store: ExactCommandAllowStore) -> None:
    store.add("git status")
    store.add("ls -la")

    store.remove("  git status\n")

    assert not store.is_allowed("git status")
    assert store.is_allowed("ls -la")
    assert store.list() == ["ls -la"]
    assert ExactCommandAllowStore(path, KEY).list() == ["ls -la"]

    # Removing something absent (or blank) is a no-op, not an error.
    store.remove("never added")
    store.remove("   ")
    assert store.list() == ["ls -la"]

    store.remove("ls -la")
    assert ExactCommandAllowStore(path, KEY).list() == []


def test_corrupt_json_inside_valid_ciphertext_fails_closed(
    path: Path, store: ExactCommandAllowStore, caplog: pytest.LogCaptureFixture
) -> None:
    _write_private(path, _seal("{this is not json"))

    with caplog.at_level(logging.WARNING):
        assert store.list() == []
        assert not store.is_allowed("git status")
    assert any(r.levelno == logging.WARNING for r in caplog.records)


@pytest.mark.parametrize(
    "document",
    [
        ["git status"],
        {"version": 1},
        {"version": 1, "commands": "git status"},
        {"version": 1, "commands": ["git status", 7]},
        {"version": 1, "commands": ["git status", ""]},
        {"version": 1, "commands": [" git status "]},
        {"version": 2, "commands": ["git status"]},
        {"commands": ["git status"]},
        {"version": True, "commands": ["git status"]},
    ],
)
def test_wrong_shape_inside_valid_ciphertext_fails_closed(
    path: Path, store: ExactCommandAllowStore, document: object
) -> None:
    _write_private(path, _seal(json.dumps(document)))

    assert store.list() == []
    assert not store.is_allowed("git status")


def test_ciphertext_bound_to_this_store_purpose(path: Path, store: ExactCommandAllowStore) -> None:
    doc = json.dumps({"version": 1, "commands": ["git status"]})
    # Sanity: a correctly sealed document is accepted ...
    _write_private(path, _seal(doc))
    assert store.is_allowed("git status")
    # ... but the same key's ciphertext for another purpose (other AAD) is not.
    _write_private(path, _seal(doc, aad=b"computer-checkpoint:v1:" + b"a" * 32))
    assert not store.is_allowed("git status")
    _write_private(path, _seal(doc, aad=b""))
    assert not store.is_allowed("git status")


def test_unsafe_file_is_rejected(path: Path, store: ExactCommandAllowStore, tmp_path: Path) -> None:
    store.add("git status")

    # Group/world-accessible file: not trusted.
    path.chmod(0o644)
    assert not store.is_allowed("git status")
    path.chmod(0o600)
    assert store.is_allowed("git status")

    # Symlink to a perfectly valid file: not followed.
    real = tmp_path / "elsewhere.bin"
    real.write_bytes(path.read_bytes())
    real.chmod(0o600)
    path.unlink()
    path.symlink_to(real)
    assert not store.is_allowed("git status")
    assert store.list() == []


def test_oversized_file_is_rejected(path: Path, store: ExactCommandAllowStore) -> None:
    _write_private(path, b"x" * (ExactCommandAllowStore.MAX_BYTES + 1))
    assert store.list() == []


def test_write_failure_raises_adapter_error_and_keeps_old_file(
    path: Path, store: ExactCommandAllowStore, monkeypatch: pytest.MonkeyPatch
) -> None:
    store.add("git status")
    before = path.read_bytes()

    def boom(*_args: object, **_kwargs: object) -> None:
        raise OSError("disk full")

    monkeypatch.setattr(os, "replace", boom)
    with pytest.raises(AdapterError):
        store.add("ls")
    monkeypatch.undo()

    assert path.read_bytes() == before
    assert [p.name for p in path.parent.iterdir()] == ["allow.bin"]
    assert store.list() == ["git status"]


def test_existing_loose_parent_directory_is_tightened(tmp_path: Path) -> None:
    parent = tmp_path / "shared"
    parent.mkdir(mode=0o755)
    parent.chmod(0o755)

    ExactCommandAllowStore(parent / "allow.bin", KEY).add("ls")

    assert stat.S_IMODE(parent.stat().st_mode) == 0o700


def test_key_must_be_32_bytes(path: Path) -> None:
    with pytest.raises(ValueError):
        ExactCommandAllowStore(path, b"short")


def test_default_path_location() -> None:
    expected = Path.home() / "Library" / "Application Support" / "AIAgent" / "shell" / "allow.bin"
    assert allow_store.default_allow_store_path() == expected
