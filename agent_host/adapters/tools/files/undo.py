"""Expiring undo records bound to the exact filesystem state after a change."""

import hashlib
import os
import stat
import time
import uuid
from dataclasses import dataclass
from pathlib import Path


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
    if not path.exists() and not path.is_symlink():
        return None
    digest = hashlib.sha256()
    count = 0

    def row(item: Path, relative: str) -> tuple:
        data = item.lstat()
        folder = stat.S_ISDIR(data.st_mode)
        return (
            relative, data.st_dev, data.st_ino, stat.S_IFMT(data.st_mode),
            stat.S_IMODE(data.st_mode),
            0 if folder else data.st_size,
            0 if folder else data.st_mtime_ns,
            0 if folder else data.st_ctime_ns,
            os.readlink(item) if stat.S_ISLNK(data.st_mode) else "",
        )

    root = row(path, ".")
    if path.is_dir() and not path.is_symlink():
        for current, directories, files in os.walk(path, followlinks=False):
            directories.sort()
            base = Path(current)
            for name in sorted(directories + [f for f in files if f not in _IGNORED_NAMES]):
                count += 1
                if count > FINGERPRINT_MAX_ENTRIES:
                    raise ValueError(
                        f"Folder exceeds the {FINGERPRINT_MAX_ENTRIES}-item change limit"
                    )
                item = base / name
                digest.update(repr(row(item, str(item.relative_to(path)))).encode())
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
