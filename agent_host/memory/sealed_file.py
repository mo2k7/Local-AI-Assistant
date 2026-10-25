"""Private AES-GCM JSON documents with bounded reads and atomic replacement.

Loads never log content or raise into a caller. A failed save raises AdapterError;
if directory fsync fails after replacement, a complete new document may already
exist, so callers must not treat any exception as proof that nothing was written.
"""

from __future__ import annotations

import errno
import json
import os
import pwd
import stat
import sys
import uuid
from collections.abc import Mapping, Sequence
from contextlib import ExitStack
from dataclasses import dataclass
from pathlib import Path
from types import MappingProxyType
from typing import Any, Literal

from agent_host.contracts.types.errors import AdapterError
from agent_host.contracts.types.store_state import StoreState
from agent_host.memory.crypto import CryptoBox
from agent_host.memory.private_files import is_shared_directory, open_directory

SealedProblem = Literal[
    "unsafe_file", "too_large", "io_error", "decrypt_failed", "not_json", "not_object",
]


@dataclass(frozen=True)
class SealedLoad:
    state: StoreState
    document: Mapping[str, Any] | None = None
    problem: SealedProblem | None = None


def _storage_path(path: Path) -> Path:
    """Pin cwd and only the OS's fixed macOS directory aliases; never resolve user links."""
    path = Path(os.path.abspath(path.expanduser()))
    if sys.platform == "darwin":
        for source in ("/tmp", "/var", "/etc"):
            if path == Path(source) or path.is_relative_to(source):
                path = Path("/private") / str(path).lstrip("/")
                break
    if not path.name or "\0" in str(path):
        raise ValueError("Expected a sealed document filename")
    return path


def _reject_constant(value: str) -> Any:
    raise ValueError("Non-finite JSON number")


class SealedDocument:
    def __init__(
        self, path: Path, key: bytes, aad: bytes, max_bytes: int, *,
        source: str = "sealed_file", description: str = "sealed settings file",
        shared_roots: Sequence[Path] = (),
    ) -> None:
        if not isinstance(key, bytes) or len(key) != 32:
            raise ValueError("AES-256-GCM requires a 32-byte key")
        self._box = CryptoBox(key)
        if not isinstance(aad, bytes) or not aad:
            raise ValueError("AAD must be non-empty bytes")
        if isinstance(max_bytes, bool) or not isinstance(max_bytes, int) or max_bytes <= 0:
            raise ValueError("max_bytes must be a positive integer")
        self._path = _storage_path(Path(path))
        self._aad, self._max_bytes = aad, max_bytes
        self._source, self._description = source, description
        self._shared_roots = tuple(Path(root).expanduser().absolute() for root in shared_roots)
        account_home = Path(pwd.getpwuid(os.getuid()).pw_dir)
        self._homes = tuple(dict.fromkeys((Path.home(), account_home)))
        self._check_parent()

    @property
    def path(self) -> Path:
        return self._path

    def _check_parent(self) -> None:
        if is_shared_directory(self._path.parent, self._homes, self._shared_roots):
            raise ValueError("A sealed document requires a dedicated store directory")

    def load(self) -> SealedLoad:
        try:
            with ExitStack() as resources:
                self._check_parent()
                try:
                    directory = open_directory(self._path.parent)
                    resources.callback(os.close, directory)
                    descriptor = os.open(
                        self._path.name, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK | os.O_CLOEXEC,
                        dir_fd=directory,
                    )
                except FileNotFoundError:
                    return SealedLoad("missing")
                resources.callback(os.close, descriptor)
                info = os.fstat(descriptor)
                if (not stat.S_ISREG(info.st_mode) or info.st_uid != os.getuid()
                        or info.st_mode & 0o077):
                    return SealedLoad("damaged", problem="unsafe_file")
                if info.st_size > self._max_bytes:
                    return SealedLoad("damaged", problem="too_large")
                with os.fdopen(descriptor, "rb", closefd=False) as handle:
                    data = handle.read(self._max_bytes + 1)
                if len(data) > self._max_bytes:
                    return SealedLoad("damaged", problem="too_large")
        except OSError as exc:
            unsafe = exc.errno in (errno.ELOOP, errno.ENOTDIR)
            return SealedLoad("damaged", problem="unsafe_file" if unsafe else "io_error")
        except (ValueError, RuntimeError):
            return SealedLoad("damaged", problem="unsafe_file")
        except Exception:
            return SealedLoad("damaged", problem="io_error")
        try:
            plain = self._box.decrypt_text(data.decode("ascii"), self._aad)
        except Exception:
            return SealedLoad("damaged", problem="decrypt_failed")
        try:
            value = json.loads(plain, parse_constant=_reject_constant)
        except Exception:
            return SealedLoad("damaged", problem="not_json")
        if not isinstance(value, dict):
            return SealedLoad("damaged", problem="not_object")
        return SealedLoad("ok", document=MappingProxyType(value))

    def save(self, document: Mapping[str, Any]) -> None:
        try:
            plain = json.dumps(dict(document), ensure_ascii=True, allow_nan=False)
            encrypted = self._box.encrypt_text(plain, self._aad).encode("ascii")
            if len(encrypted) > self._max_bytes:
                raise ValueError("Sealed document exceeds its size limit")
            with ExitStack() as resources:
                self._check_parent()
                directory = open_directory(self._path.parent, create=True)
                resources.callback(os.close, directory)
                info = os.fstat(directory)
                if info.st_uid != os.getuid():
                    raise ValueError("Sealed document directory must be owned by this user")
                if stat.S_IMODE(info.st_mode) != 0o700:
                    os.fchmod(directory, 0o700)
                temporary = ".pending-" + uuid.uuid4().hex
                descriptor = os.open(
                    temporary, os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW | os.O_CLOEXEC,
                    0o600, dir_fd=directory,
                )

                def remove_pending() -> None:
                    if temporary:
                        try:
                            os.unlink(temporary, dir_fd=directory)
                        except OSError:
                            pass

                # Only our successful exclusive open authorizes cleanup of this name.
                resources.callback(remove_pending)
                with ExitStack() as file_resources:
                    file_resources.callback(os.close, descriptor)
                    with os.fdopen(descriptor, "wb", closefd=False) as handle:
                        os.fchmod(descriptor, 0o600)
                        handle.write(encrypted)
                        handle.flush()
                        os.fsync(descriptor)
                os.replace(temporary, self._path.name, src_dir_fd=directory, dst_dir_fd=directory)
                temporary = ""
                os.fsync(directory)
        except Exception as exc:
            raise AdapterError(f"Could not save the {self._description}", source=self._source,
                               cause=exc) from exc
