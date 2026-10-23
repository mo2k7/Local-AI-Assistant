"""Expiring undo records bound to the exact filesystem state after a change."""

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


def fingerprint(path: Path) -> tuple | None:
    if not path.exists() and not path.is_symlink():
        return None
    rows = []

    def capture(item: Path) -> None:
        data = item.lstat()
        rows.append(
            (
                str(item.relative_to(path)) if item != path else ".",
                data.st_dev,
                data.st_ino,
                data.st_mode,
                data.st_size,
                data.st_mtime_ns,
                data.st_ctime_ns,
                os.readlink(item) if stat.S_ISLNK(data.st_mode) else "",
            )
        )
        if len(rows) > 5000:
            raise ValueError("Directory exceeds the 5000-item change/undo limit")

    capture(path)
    if path.is_dir() and not path.is_symlink():
        for current, directories, files in os.walk(path, followlinks=False):
            for name in sorted(directories + files):
                capture(Path(current) / name)
    return tuple(sorted(rows))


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
