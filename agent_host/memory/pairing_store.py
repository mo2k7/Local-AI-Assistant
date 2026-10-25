"""Separate sealed iOS credentials. No legacy plaintext token is ever imported.

This store grants no network authority: listener lifetime belongs to the owner
controller. Callers run disk work off the IPC read loop.
"""

import re
from collections.abc import Sequence
from pathlib import Path

from agent_host.contracts.ports.pairing import PairingCredential
from agent_host.memory.sealed_file import SealedDocument


def _valid_token(token: object) -> bool:
    return isinstance(token, str) and re.fullmatch(r"[A-Za-z0-9_-]{32,256}", token) is not None


class PairingCredentialStore:
    def __init__(self, path: Path, key: bytes, *, shared_roots: Sequence[Path] = ()) -> None:
        self._document = SealedDocument(
            path, key, b"pairing:v1", 4096, source="pairing_store",
            description="pairing credential", shared_roots=shared_roots,
        )

    def load(self) -> PairingCredential:
        loaded = self._document.load()
        if loaded.state != "ok":
            return PairingCredential(loaded.state)
        document = loaded.document
        if (document is None or set(document) != {"schema_version", "token"}
                or type(document.get("schema_version")) is not int
                or document["schema_version"] != 1):
            return PairingCredential("damaged")
        token = document["token"]
        if token is not None and not _valid_token(token):
            return PairingCredential("damaged")
        return PairingCredential("ok", token)

    def save(self, token: str) -> None:
        if not _valid_token(token):
            raise ValueError("Invalid pairing credential")
        self._document.save({"schema_version": 1, "token": token})

    def revoke(self) -> None:
        self._document.save({"schema_version": 1, "token": None})
