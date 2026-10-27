"""Expiring undo records bound to the exact filesystem state after a change."""

import hashlib
import os
import stat
import time
import uuid
from dataclasses import dataclass
from pathlib import Path

from agent_host.adapters.tools.files.io import open_directory
from agent_host.contracts.types.receipts import ReceiptLimits, UndoFingerprint, UndoReason


@dataclass(frozen=True)
class UndoRecord:
    action: str
    path: Path
    original: Path | None
    fingerprint: tuple
    expires: float
    created_ms: int = 0  # wall clock: a rewind orders undos by when changes landed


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
        self.records[token] = UndoRecord(action, path, original, current, now + 3600,
                                         int(time.time() * 1000))
        return token

    def get(self, token: str) -> UndoRecord:
        record = self.records.get(token)
        if record is None or record.expires <= time.monotonic():
            self.records.pop(token, None)
            raise ValueError("Unknown or expired undo token")
        if fingerprint(record.path) != record.fingerprint:
            raise ValueError("Cannot undo: the item changed after the original operation")
        return record


# -- Phase 2 fingerprints (docs/backend-plan/03 §6.3.2): what an approved plan's ops looked
# like right after they ran, so an owner's undo can tell the item is exactly as the task left
# it. Content hashes only, never content.

_HASH_CHUNK = 1024 * 1024


@dataclass
class HashBudget:
    """How much one files call may hash (P2-D16): bytes and a wall-clock deadline."""

    bytes_left: int
    deadline: float  # time.monotonic()

    @classmethod
    def per_call(cls) -> "HashBudget":
        return cls(ReceiptLimits.HASH_BUDGET_BYTES,
                   time.monotonic() + ReceiptLimits.HASH_BUDGET_SECONDS)


@dataclass(frozen=True)
class Capture:
    fingerprint: UndoFingerprint | None
    reason: UndoReason | None  # None when fingerprint is set


def _kind(mode: int) -> str:
    if stat.S_ISREG(mode):
        return "file"
    if stat.S_ISDIR(mode):
        return "dir"
    if stat.S_ISLNK(mode):
        return "link"
    return "other"


def _stat_fingerprint(st: os.stat_result, kind: str, **extra: object) -> UndoFingerprint:
    return UndoFingerprint(kind=kind, dev=st.st_dev, ino=st.st_ino, size=st.st_size,  # type: ignore[arg-type]
                           mtime_ns=st.st_mtime_ns, **extra)  # type: ignore[arg-type]


def _file_sha256(path: Path, st: os.stat_result, budget: HashBudget | None) -> str | UndoReason:
    fd = os.open(path, os.O_RDONLY | os.O_NOFOLLOW)
    try:
        opened = os.fstat(fd)
        same = (opened.st_dev, opened.st_ino, opened.st_size, opened.st_mtime_ns)
        if same != (st.st_dev, st.st_ino, st.st_size, st.st_mtime_ns):
            return "changed"
        digest = hashlib.sha256()
        while chunk := os.read(fd, _HASH_CHUNK):
            if budget is not None and time.monotonic() > budget.deadline:
                return "too_large"
            digest.update(chunk)
        after = os.fstat(fd)
        if (after.st_size, after.st_mtime_ns) != (st.st_size, st.st_mtime_ns):
            return "changed"
        return digest.hexdigest()
    finally:
        os.close(fd)


def _capture(path: Path, budget: HashBudget | None) -> Capture:
    """The capture; PermissionError propagates (callers decide what it means)."""
    try:
        st = os.lstat(path)
    except PermissionError:
        raise
    except OSError:
        return Capture(None, "changed")
    kind = _kind(st.st_mode)
    if kind == "other" or (kind == "file" and st.st_size > ReceiptLimits.HASH_MAX_FILE_BYTES):
        return Capture(_stat_fingerprint(st, kind), None)
    if kind == "file":
        if budget is not None and (budget.bytes_left < st.st_size or time.monotonic() > budget.deadline):
            return Capture(None, "too_large")
        try:
            sha = _file_sha256(path, st, budget)
        except FileNotFoundError:
            return Capture(None, "changed")
        if sha in ("changed", "too_large"):
            return Capture(None, sha)  # type: ignore[arg-type]
        if budget is not None:
            budget.bytes_left -= st.st_size
        return Capture(_stat_fingerprint(st, kind, sha256=sha), None)
    if kind == "dir":
        with os.scandir(path) as listing:
            names = [entry.name for entry in listing if entry.name != ".DS_Store"]
        if len(names) > ReceiptLimits.FOLDER_CHILDREN_CAP:
            return Capture(None, "too_large")
        joined = "\0".join(sorted(names)).encode("utf-8", "surrogateescape")
        again = os.lstat(path)
        if (again.st_dev, again.st_ino) != (st.st_dev, st.st_ino):
            return Capture(None, "changed")
        return Capture(_stat_fingerprint(st, kind, child_count=len(names),
                                         child_names_sha256=hashlib.sha256(joined).hexdigest()), None)
    target = os.fsencode(os.readlink(path))
    return Capture(_stat_fingerprint(st, kind, link_target_sha256=hashlib.sha256(target).hexdigest()), None)


def capture_undo_fingerprint(path: Path, budget: HashBudget | None) -> Capture:
    """The item as an op left it. A permission error is ``blocked``; anything gone or
    shifting while it is read is ``changed``; past the hash budget, ``too_large``."""
    try:
        return _capture(path, budget)
    except PermissionError:
        return Capture(None, "blocked")
    except OSError:
        return Capture(None, "changed")


def _matches(current: UndoFingerprint, expected: UndoFingerprint, *, with_hash: bool) -> bool:
    if (current.kind, current.dev, current.ino) != (expected.kind, expected.dev, expected.ino):
        return False
    if expected.kind != "dir" and (current.size, current.mtime_ns) != (expected.size, expected.mtime_ns):
        return False  # a folder's own times change whenever Finder writes .DS_Store (P2-D2)
    if with_hash and expected.sha256 is not None and current.sha256 != expected.sha256:
        return False
    if expected.kind == "dir" and (current.child_count, current.child_names_sha256) != (
            expected.child_count, expected.child_names_sha256):
        return False
    return expected.kind != "link" or current.link_target_sha256 == expected.link_target_sha256


def verify_full(path: Path, expected: UndoFingerprint) -> bool:
    """Is ``path`` exactly the item the op left? Re-raises PermissionError (the owner can
    grant access and retry); a missing item or any difference is False."""
    capture = _capture(path, None)
    return capture.fingerprint is not None and _matches(capture.fingerprint, expected, with_hash=True)


def quick_matches(path: Path, expected: UndoFingerprint) -> bool:
    """``verify_full`` without reading file contents (P2-D11), for advisory checks."""
    try:
        st = os.lstat(path)
    except OSError:
        return False
    current = _stat_fingerprint(st, _kind(st.st_mode))
    if expected.kind == "dir":
        return (current.kind, current.dev, current.ino) == (expected.kind, expected.dev, expected.ino)
    return _matches(current, expected, with_hash=False)
