"""Expiring undo records bound to the exact filesystem state after a change."""

import hashlib
import os
import stat
import time
import uuid
from dataclasses import dataclass
from pathlib import Path

from agent_host.adapters.tools.files.io import open_directory


@dataclass(frozen=True)
class UndoRecord:
    action: str
    path: Path
    original: Path | None
    fingerprint: tuple
    expires: float


# Finder writes these into any folder it shows; they never carry owner data.
_IGNORED_NAMES = frozenset({".DS_Store"})
# Bounds the time one snapshot can take (a walk of ~200k entries is ~2 s).
FINGERPRINT_MAX_ENTRIES = 200_000


def fingerprint(path: Path) -> tuple | None:
    """Identity of a file or tree: the root's own row plus a digest of every entry.

    Each entry contributes its relative path, device, inode, type and, for non-folders,
    size, mtime and ctime (symlinks: their target text). Folder times are left out:
    they change whenever Finder writes .DS_Store, which is ignored; adding, removing,
    renaming or editing anything inside still changes the digest. The value stays a
    few hundred bytes for any tree size.
    """
    digest = hashlib.sha256()
    count = 0

    def row(data: os.stat_result, name: str, relative: str, directory: int) -> tuple:
        folder = stat.S_ISDIR(data.st_mode)
        return (
            relative, data.st_dev, data.st_ino, stat.S_IFMT(data.st_mode),
            stat.S_IMODE(data.st_mode),
            0 if folder else data.st_size,
            0 if folder else data.st_mtime_ns,
            0 if folder else data.st_ctime_ns,
            os.readlink(name, dir_fd=directory) if stat.S_ISLNK(data.st_mode) else "",
        )

    try:
        parent = open_directory(path.parent)
    except FileNotFoundError:
        return None
    top = -1
    try:
        try:
            data = os.stat(path.name, dir_fd=parent, follow_symlinks=False)
        except FileNotFoundError:
            return None
        if stat.S_ISDIR(data.st_mode):
            top = os.open(path.name, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW | os.O_CLOEXEC,
                          dir_fd=parent)
            data = os.fstat(top)
        root = row(data, path.name, ".", parent)
        if top >= 0:
            for current, directories, files, directory in os.fwalk(".", dir_fd=top):
                directories.sort()
                for name in sorted(directories + [f for f in files if f not in _IGNORED_NAMES]):
                    count += 1
                    if count > FINGERPRINT_MAX_ENTRIES:
                        raise ValueError(
                            f"Folder exceeds the {FINGERPRINT_MAX_ENTRIES}-item change limit"
                        )
                    item = os.stat(name, dir_fd=directory, follow_symlinks=False)
                    digest.update(repr(row(item, name, str(Path(current) / name), directory)).encode())
    finally:
        if top >= 0:
            os.close(top)
        os.close(parent)
    return (root, count, digest.hexdigest())


class UndoStore:
    def __init__(self) -> None:
        self.records: dict[str, UndoRecord] = {}

    def add(self, action: str, path: Path, original: Path | None = None) -> str:
        current = fingerprint(path)
        if current is None:
            raise ValueError("Changed item is no longer present")
        now = time.monotonic()
        self.records = {key: record for key, record in self.records.items() if record.expires > now}
        if len(self.records) >= 200:
            self.records.pop(next(iter(self.records)))
        token = uuid.uuid4().hex
        self.records[token] = UndoRecord(action, path, original, current, now + 3600)
        return token

    def get(self, token: str) -> UndoRecord:
        record = self.records.get(token)
        if record is None or record.expires <= time.monotonic():
            self.records.pop(token, None)
            raise ValueError("Unknown or expired undo token")
        if fingerprint(record.path) != record.fingerprint:
            raise ValueError("Cannot undo: the item changed after the original operation")
        return record
