"""Pairing uses its own sealed credential, never the app's local bootstrap token."""

import stat

import pytest
from cryptography.exceptions import InvalidTag

from agent_host.memory.crypto import CryptoBox
from agent_host.memory.pairing_store import PairingCredentialStore
from agent_host.memory.sealed_file import SealedDocument
from agent_host.memory.store import MemoryStore

TOKEN = "pairing-fixture-" + "p" * 32
KEY = b"q" * 32


@pytest.fixture
def path(tmp_path):
    return tmp_path / "pairing" / "credential.bin"


def test_missing_credential_does_not_create_token_or_directory(path):
    store = PairingCredentialStore(path, KEY)
    result = store.load()
    assert result.state == "missing" and result.token is None
    assert not path.exists() and not path.parent.exists()


def test_round_trip_is_sealed_private_and_repr_hides_token(path):
    store = PairingCredentialStore(path, KEY)
    store.save(TOKEN)
    result = PairingCredentialStore(path, KEY).load()
    assert result.state == "ok" and result.token == TOKEN
    assert TOKEN not in repr(result)
    assert TOKEN.encode() not in path.read_bytes()
    assert stat.S_IMODE(path.stat().st_mode) == 0o600
    assert stat.S_IMODE(path.parent.stat().st_mode) == 0o700
    assert not (path.parent.parent / "pairing-auth-token").exists()


def test_revoke_persists_no_reusable_credential(path):
    store = PairingCredentialStore(path, KEY)
    store.save(TOKEN)
    store.revoke()
    loaded = PairingCredentialStore(path, KEY).load()
    assert loaded.state == "ok" and loaded.token is None


@pytest.mark.parametrize("document", [
    {}, {"schema_version": True, "token": TOKEN}, {"schema_version": 2, "token": TOKEN},
    {"schema_version": 1}, {"schema_version": 1, "token": ""},
    {"schema_version": 1, "token": "short"}, {"schema_version": 1, "token": True},
    {"schema_version": 1, "token": "x" * 257},
    {"schema_version": 1, "token": "x" * 32 + "\n"},
    {"schema_version": 1, "token": TOKEN, "unexpected": 1},
])
def test_malformed_credential_is_damaged_and_never_yields_token(path, document, caplog):
    SealedDocument(path, KEY, b"pairing:v1", 4096).save(document)
    original = path.read_bytes()
    result = PairingCredentialStore(path, KEY).load()
    assert result.state == "damaged" and result.token is None
    assert path.read_bytes() == original
    assert TOKEN not in caplog.text


@pytest.mark.parametrize("token", [None, True, "", "short", "x" * 257, "x" * 32 + "/"])
def test_save_rejects_invalid_credential_before_io(path, token):
    with pytest.raises(ValueError):
        PairingCredentialStore(path, KEY).save(token)
    assert not path.exists()


def test_wrong_key_and_purpose_refuse_existing_ciphertext(path):
    store = PairingCredentialStore(path, KEY)
    store.save(TOKEN)
    assert PairingCredentialStore(path, b"z" * 32).load().state == "damaged"
    with pytest.raises(InvalidTag):
        CryptoBox(KEY).decrypt_text(path.read_text(), b"owner-auth:v1")


def test_symlink_credential_is_never_followed(path):
    store = PairingCredentialStore(path, KEY)
    store.save(TOKEN)
    original = path.with_name("original.bin")
    path.rename(original)
    path.symlink_to(original.name)
    assert store.load().state == "damaged"
    assert store.load().token is None


def test_pairing_key_is_separate_from_every_existing_purpose(tmp_path, monkeypatch):
    from typing import get_args

    from agent_host.memory.store import KeyPurpose

    monkeypatch.setenv("AI_AGENT_ENV", "test")
    memory = MemoryStore(tmp_path / "memory", master_key=KEY)
    pairing_key = memory.purpose_key("pairing")
    assert all(pairing_key != memory.purpose_key(p)
               for p in get_args(KeyPurpose) if p != "pairing")
    assert pairing_key != KEY
