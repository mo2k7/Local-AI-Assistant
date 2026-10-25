"""Keychain-backed key management for local memory encryption."""

from __future__ import annotations

import base64
import os
import subprocess
from dataclasses import dataclass, field


SERVICE_NAME = "ai-agent-memory-master-key-v1"
ACCOUNT_NAME = "default-user"
MASTER_KEY_BYTES = 32
SECURITY_TOOL = "/usr/bin/security"
# SecBase.h OSStatus values, reduced to the security CLI's process exit byte.
_ITEM_NOT_FOUND_EXIT = (-25300) & 255
_DUPLICATE_ITEM_EXIT = (-25299) & 255


class KeychainError(RuntimeError):
    """Raised when secure key material cannot be acquired."""


@dataclass(frozen=True)
class KeyMaterial:
    """In-memory encryption key material."""

    raw: bytes = field(repr=False)


def _decode_master_key_b64(encoded: str, *, source: str) -> bytes:
    try:
        raw = base64.b64decode(encoded, validate=True)
    except Exception as exc:
        raise KeychainError(f"{source} is not valid base64") from exc

    if len(raw) != MASTER_KEY_BYTES:
        raise KeychainError(
            f"{source} must decode to exactly {MASTER_KEY_BYTES} bytes for AES-256-GCM"
        )
    return raw


def _security_available() -> bool:
    return os.access(SECURITY_TOOL, os.X_OK)


def _run_security(args: list[str]) -> subprocess.CompletedProcess[str]:
    try:
        return subprocess.run(
            [SECURITY_TOOL, *args], check=False, capture_output=True, text=True, timeout=5,
        )
    except (OSError, UnicodeError, subprocess.TimeoutExpired):
        # TimeoutExpired includes argv, which may contain the generated key.
        raise KeychainError("Keychain operation could not complete.") from None


def _load_from_keychain() -> bytes | None:
    if not _security_available():
        raise KeychainError("Keychain is required in this runtime.")

    proc = _run_security(
        [
            "find-generic-password",
            "-s",
            SERVICE_NAME,
            "-a",
            ACCOUNT_NAME,
            "-w",
        ]
    )
    if proc.returncode == _ITEM_NOT_FOUND_EXIT:
        return None
    if proc.returncode != 0:
        raise KeychainError("Could not read the existing Keychain master key.")

    value = proc.stdout.strip()
    if not value:
        raise KeychainError("The Keychain returned an empty master key.")

    return _decode_master_key_b64(value, source="Keychain memory key payload")


def _persist_to_keychain(key: bytes) -> bool:
    """Create exclusively; False means another process created the item first."""
    if not _security_available():
        raise KeychainError("Keychain is required in this runtime.")

    encoded = base64.b64encode(key).decode("ascii")
    proc = _run_security(
        [
            "add-generic-password",
            "-s",
            SERVICE_NAME,
            "-a",
            ACCOUNT_NAME,
            "-w",
            encoded,
        ]
    )
    if proc.returncode == _DUPLICATE_ITEM_EXIT:
        return False
    if proc.returncode != 0:
        raise KeychainError("Could not store the new Keychain master key.")
    return True


def get_or_create_master_key() -> KeyMaterial:
    """Return a stable master key, creating one if needed.

    Preference order:
    1) macOS Keychain entry
    2) generate and store in Keychain
    """
    existing = _load_from_keychain()
    if existing:
        return KeyMaterial(raw=existing)

    generated = os.urandom(32)
    if _security_available():
        if _persist_to_keychain(generated):
            return KeyMaterial(raw=generated)
        # Another launch won creation. Never replace it or return an unpersisted
        # key: every store and audit process must use the same durable master.
        winner = _load_from_keychain()
        if winner is None:
            raise KeychainError("Concurrent Keychain creation could not be verified.")
        return KeyMaterial(raw=winner)

    raise KeychainError(
        "Keychain is required in this runtime. Provide a valid macOS keychain context."
    )


def get_existing_master_key() -> KeyMaterial:
    """Read-only tools must never create a replacement for missing key material."""
    existing = _load_from_keychain()
    if existing is None:
        raise KeychainError("No existing Keychain master key is available.")
    return KeyMaterial(raw=existing)
