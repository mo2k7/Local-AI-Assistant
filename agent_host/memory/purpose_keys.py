"""One versioned purpose-key registry, also usable before the database opens."""

import hmac
from typing import Final, Literal, get_args

KeyPurpose = Literal[
    "permissions", "rules", "folders", "receipts", "privacy", "owner-auth",
    "shell-allow", "computer-checkpoint", "notes-library", "pairing", "audit-log", "audit-chain",
    "access",
    "memory-arch",  # Session 7: arch.db payloads (L2-L4, usage journal, indexes)
]
_KEY_PURPOSES: Final[frozenset[str]] = frozenset(get_args(KeyPurpose))


def derive_purpose_key(master_key: bytes, purpose: KeyPurpose) -> bytes:
    """Never substitute the master key or change existing derivation bytes."""
    if purpose not in _KEY_PURPOSES:
        raise ValueError(f"Unknown key purpose {purpose!r}")
    if len(master_key) != 32:
        raise ValueError("A 32-byte master key is required")
    return hmac.digest(master_key, f"{purpose}-key:v1".encode("ascii"), "sha256")
