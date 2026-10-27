"""Purpose separation keeps old sealed stores readable without exposing the master key."""

import hashlib
import hmac
from typing import get_args

import pytest

from agent_host.memory.crypto import CryptoBox
from agent_host.memory.store import KeyPurpose, MemoryStore

MASTER = b"k" * 32


@pytest.fixture
def store(tmp_path, monkeypatch):
    monkeypatch.setenv("AI_AGENT_ENV", "test")
    return MemoryStore(tmp_path / "memory", master_key=MASTER)


def test_existing_keys_are_byte_identical(store):
    assert store.shell_allow_key() == hmac.digest(MASTER, b"shell-allow-key:v1", "sha256")
    key = hmac.digest(MASTER, b"computer-checkpoint-key:v1", "sha256")
    old = CryptoBox(key).encrypt_text("checkpoint", b"old-format")
    assert store.computer_checkpoint_cipher().decrypt_text(old, b"old-format") == "checkpoint"


def test_each_purpose_key_is_distinct_and_not_master(store):
    purposes = get_args(KeyPurpose)
    assert len(purposes) == 14   # Session 7 added "memory-arch" (arch.db payloads)
    assert {"notes-library", "pairing", "audit-log", "audit-chain", "access",
            "memory-arch"} <= set(purposes)
    keys = {store.purpose_key(purpose) for purpose in purposes}
    assert len(keys) == 14 and MASTER not in keys
    for purpose in purposes:
        assert store.purpose_key(purpose) == hmac.new(
            MASTER, f"{purpose}-key:v1".encode("ascii"), hashlib.sha256,
        ).digest()


def test_unknown_purpose_rejected(store):
    with pytest.raises(ValueError):
        store.purpose_key("shell")


def test_purpose_key_is_deterministic(store, tmp_path):
    first = store.purpose_key("permissions")
    assert first == store.purpose_key("permissions")
    other = MemoryStore(tmp_path / "other-memory", master_key=b"z" * 32)
    assert first != other.purpose_key("permissions")
