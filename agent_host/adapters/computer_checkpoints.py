"""Atomic authenticated progress files, isolated from the append-only audit log."""

import json
import os
import re
import stat
import time
import uuid
from pathlib import Path
from typing import Any, Protocol

from agent_host.contracts.types.errors import AdapterError


class CheckpointCipher(Protocol):
    def encrypt_text(self, plaintext: str, aad: bytes = b"") -> str: ...
    def decrypt_text(self, payload: str, aad: bytes = b"") -> str: ...


class EncryptedComputerCheckpoints:
    MAX_BYTES = 4_000_000
    TTL_SECONDS = 7 * 24 * 3600

    def __init__(self, root: Path, cipher: CheckpointCipher) -> None:
        self._root, self._cipher = root, cipher

    @staticmethod
    def _name(checkpoint_id: str) -> str:
        if not re.fullmatch(r"[0-9a-f]{32}", checkpoint_id):
            raise ValueError("Invalid checkpoint identifier")
        return checkpoint_id + ".enc"

    def _directory(self) -> int:
        self._root.mkdir(mode=0o700, parents=True, exist_ok=True)
        fd = os.open(self._root, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW)
        info = os.fstat(fd)
        if info.st_uid != os.getuid() or info.st_mode & 0o077:
            os.close(fd)
            raise ValueError("Checkpoint directory must be private and owned by this user")
        try:
            # Bounded cleanup on use; no background process or hidden app launch.
            with os.scandir(fd) as entries:
                for index, entry in enumerate(entries):
                    if index >= 1000:
                        break
                    if not re.fullmatch(r"[a-f0-9]{32}\.enc", entry.name):
                        continue
                    try:
                        metadata = entry.stat(follow_symlinks=False)
                    except FileNotFoundError:
                        continue  # another checkpoint writer may have pruned it
                    if (
                        stat.S_ISREG(metadata.st_mode)
                        and time.time() - metadata.st_mtime > self.TTL_SECONDS
                    ):
                        try:
                            os.unlink(entry.name, dir_fd=fd)
                        except FileNotFoundError:
                            pass
        except BaseException:
            os.close(fd)
            raise
        return fd

    @staticmethod
    def _aad(checkpoint_id: str) -> bytes:
        return ("computer-checkpoint:v1:" + checkpoint_id).encode("ascii")

    def save(self, checkpoint_id: str, payload: dict[str, object]) -> None:
        directory = None
        temporary = ""
        try:
            name = self._name(checkpoint_id)
            plain = json.dumps(
                {"version": 1, "saved_at": time.time(), "payload": payload},
                ensure_ascii=True,
                allow_nan=False,
            )
            if len(plain.encode()) > self.MAX_BYTES // 2:
                raise ValueError("Checkpoint exceeds its size limit")
            encrypted = self._cipher.encrypt_text(plain, self._aad(checkpoint_id)).encode()
            directory = self._directory()
            temporary = ".pending-" + uuid.uuid4().hex
            fd = os.open(
                temporary,
                os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW,
                0o600,
                dir_fd=directory,
            )
            with os.fdopen(fd, "wb") as handle:
                handle.write(encrypted)
                handle.flush()
                os.fsync(handle.fileno())
            os.replace(temporary, name, src_dir_fd=directory, dst_dir_fd=directory)
            temporary = ""
            os.fsync(directory)
        except Exception as exc:
            raise AdapterError(
                "Could not save encrypted computer progress",
                source="computer_checkpoints",
                cause=exc,
            ) from exc
        finally:
            if directory is not None:
                if temporary:
                    try:
                        os.unlink(temporary, dir_fd=directory)
                    except FileNotFoundError:
                        pass
                os.close(directory)

    def load(self, checkpoint_id: str) -> dict[str, object]:
        directory = None
        try:
            name = self._name(checkpoint_id)
            directory = self._directory()
            fd = os.open(name, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK, dir_fd=directory)
            with os.fdopen(fd, "rb") as handle:
                info = os.fstat(handle.fileno())
                if (
                    not stat.S_ISREG(info.st_mode)
                    or info.st_uid != os.getuid()
                    or info.st_mode & 0o077
                    or info.st_size > self.MAX_BYTES
                ):
                    raise ValueError("Invalid checkpoint file")
                encrypted = handle.read(self.MAX_BYTES + 1)
            if len(encrypted) > self.MAX_BYTES:
                raise ValueError("Checkpoint exceeds its size limit")
            raw: Any = json.loads(
                self._cipher.decrypt_text(encrypted.decode(), self._aad(checkpoint_id))
            )
            if not isinstance(raw, dict) or raw.get("version") != 1:
                raise ValueError("Unsupported checkpoint version")
            saved = raw.get("saved_at")
            if (
                not isinstance(saved, (float, int))
                or isinstance(saved, bool)
                or not 0 <= time.time() - saved <= self.TTL_SECONDS
                or not isinstance(raw.get("payload"), dict)
            ):
                raise ValueError("Checkpoint has expired or is malformed")
            return raw["payload"]
        except Exception as exc:
            raise AdapterError(
                "Could not load valid, unexpired computer progress",
                source="computer_checkpoints",
                cause=exc,
            ) from exc
        finally:
            if directory is not None:
                os.close(directory)
