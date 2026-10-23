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

import json
import logging
import os
import stat
import threading
import uuid
from pathlib import Path
from typing import Any

from agent_host.contracts.types.errors import AdapterError
from agent_host.memory.crypto import CryptoBox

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

    def __init__(self, path: Path, key: bytes) -> None:
        self._path = Path(path)
        self._box = CryptoBox(key)  # raises ValueError unless the key is 32 bytes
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
        try:
            encrypted = self._read_file()
            if encrypted is None:
                return {}
            document: Any = json.loads(self._box.decrypt_text(encrypted.decode(), _AAD))
            return self._parse(document)
        except Exception as exc:  # fail closed: nothing is allowed
            logger.warning(
                "Shell allow store %s is unreadable or was tampered with; treating it as "
                "empty (%s)",
                self._path,
                type(exc).__name__,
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

    def _read_file(self) -> bytes | None:
        """Read the ciphertext, or ``None`` if there is no file. Raises on unsafe files."""
        try:
            fd = os.open(self._path, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
        except FileNotFoundError:
            return None
        with os.fdopen(fd, "rb") as handle:
            info = os.fstat(handle.fileno())
            if (
                not stat.S_ISREG(info.st_mode)
                or info.st_uid != os.getuid()
                or info.st_mode & 0o077
                or info.st_size > self.MAX_BYTES
            ):
                raise ValueError("allow store file is not a private regular file")
            data = handle.read(self.MAX_BYTES + 1)
        if len(data) > self.MAX_BYTES:
            raise ValueError("allow store file exceeds its size limit")
        return data

    # ------------------------------------------------------------------ writing

    def _save(self, entries: dict[str, None]) -> None:
        directory = -1
        temporary = ""
        try:
            plain = json.dumps(
                {"version": _VERSION, "commands": [*entries]},
                ensure_ascii=True,
                allow_nan=False,
            )
            encrypted = self._box.encrypt_text(plain, _AAD).encode()
            if len(encrypted) > self.MAX_BYTES:
                raise ValueError("Shell allow list exceeds its size limit")
            directory = self._private_directory()
            temporary = ".pending-" + uuid.uuid4().hex
            fd = os.open(
                temporary,
                os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW,
                0o600,
                dir_fd=directory,
            )
            with os.fdopen(fd, "wb") as handle:
                os.fchmod(handle.fileno(), 0o600)
                handle.write(encrypted)
                handle.flush()
                os.fsync(handle.fileno())
            os.replace(temporary, self._path.name, src_dir_fd=directory, dst_dir_fd=directory)
            temporary = ""
            os.fsync(directory)
        except Exception as exc:
            raise AdapterError(
                "Could not save the shell allow list",
                source="shell_allow_store",
                cause=exc,
            ) from exc
        finally:
            if directory >= 0:
                if temporary:
                    try:
                        os.unlink(temporary, dir_fd=directory)
                    except OSError:
                        pass
                os.close(directory)

    def _private_directory(self) -> int:
        """Create the parent directory (0o700) and return an open descriptor to it."""
        parent = self._path.parent
        parent.mkdir(mode=0o700, parents=True, exist_ok=True)
        fd = os.open(parent, os.O_RDONLY | os.O_DIRECTORY)
        try:
            info = os.fstat(fd)
            if info.st_uid != os.getuid():
                raise ValueError("Shell allow directory must be owned by this user")
            if stat.S_IMODE(info.st_mode) != 0o700:
                os.fchmod(fd, 0o700)
        except BaseException:
            os.close(fd)
            raise
        return fd
