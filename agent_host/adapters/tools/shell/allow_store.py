"""Encrypted store of shell commands the owner approved to run again without asking.

An entry matches only the exact command string the owner approved (byte for byte, after
stripping ASCII whitespace from both ends). ``git push`` never covers ``git push origin
main``, and there is no prefix, glob or normalisation matching.

The file is AES-256-GCM encrypted with the same ``CryptoBox`` helper that protects the
computer-use checkpoints, bound to this store by its AAD. It is written atomically with
mode 0o600 in a 0o700 directory. The LLM is an untrusted principal, so any file that is
missing, unreadable, tampered with, malformed or unsafe is treated as an *empty* store
(with a logged warning): it can never grant an approval, and reads never raise into callers.
"""

from __future__ import annotations

import logging
import threading
from collections.abc import Sequence
from pathlib import Path
from typing import Any

from agent_host.memory.sealed_file import SealedDocument

logger = logging.getLogger(__name__)

_AAD = b"shell-allow:v1"
_VERSION = 1
# Only ASCII whitespace is stripped. Unicode spaces (e.g. U+00A0) are ordinary shell word
# characters, so stripping them could make the stored text differ from what actually runs.
_STRIP = " \t\r\n"


def default_allow_store_path() -> Path:
    """Default location of the allow file (resolved lazily so ``HOME`` overrides apply)."""
    return Path.home() / "Library" / "Application Support" / "AIAgent" / "shell" / "allow.bin"


def _normalize(command: str) -> str:
    return command.strip(_STRIP)


class ExactCommandAllowStore:
    """Persistent, exact-match allow list of shell commands.

    The file's parent directory is dedicated to this store: it is created 0o700 and an
    existing one is tightened to 0o700, so never point ``path`` into a shared directory.
    """

    MAX_BYTES = 4_000_000

    def __init__(self, path: Path, key: bytes, *, shared_roots: Sequence[Path] = ()) -> None:
        self._path = Path(path)
        self._doc = SealedDocument(
            path, key, _AAD, self.MAX_BYTES, source="shell_allow_store",
            description="shell allow list", shared_roots=shared_roots,
        )
        self._lock = threading.Lock()

    # ------------------------------------------------------------------ public API

    def is_allowed(self, command: str) -> bool:
        needle = _normalize(command)
        if not needle:
            return False
        with self._lock:
            return needle in self._load()

    def add(self, command: str) -> None:
        entry = _normalize(command)
        if not entry:
            raise ValueError("Cannot allow an empty shell command")
        with self._lock:
            entries = self._load()
            if entry in entries:
                return
            entries[entry] = None
            self._save(entries)

    def remove(self, command: str) -> None:
        entry = _normalize(command)
        with self._lock:
            entries = self._load()
            if entry not in entries:
                return
            del entries[entry]
            self._save(entries)

    def list(self) -> list[str]:
        with self._lock:
            return [*self._load()]

    # ------------------------------------------------------------------ reading

    def _load(self) -> dict[str, None]:
        """Return the approved commands in insertion order; empty on any problem.

        The file is re-read on every call so tampering, deletion or revocation outside this
        process takes effect immediately instead of being masked by a cached copy.
        """
        loaded = self._doc.load()
        if loaded.state == "missing":
            return {}
        problem: str | None = loaded.problem
        if loaded.state == "ok":
            try:
                return self._parse(dict(loaded.document or {}))
            except Exception as exc:
                problem = type(exc).__name__
        logger.warning(
            "Shell allow store %s is unreadable or was tampered with; treating it as "
            "empty (%s)", self._path, problem,
        )
        return {}

    @staticmethod
    def _parse(document: Any) -> dict[str, None]:
        if not isinstance(document, dict):
            raise ValueError("allow store document is not an object")
        version = document.get("version")
        if isinstance(version, bool) or version != _VERSION:
            raise ValueError("unsupported allow store version")
        commands = document.get("commands")
        if not isinstance(commands, list):
            raise ValueError("allow store commands are not a list")
        entries: dict[str, None] = {}
        for command in commands:
            if not isinstance(command, str) or not command or command != _normalize(command):
                raise ValueError("allow store contains a malformed command")
            entries[command] = None
        return entries

    # ------------------------------------------------------------------ writing

    def _save(self, entries: dict[str, None]) -> None:
        self._doc.save({"version": _VERSION, "commands": [*entries]})
