"""Expiring undo records bound to the exact filesystem state after a change."""

import hashlib
import os
import stat
import time
import uuid
from dataclasses import dataclass
from pathlib import Path

from agent_host.adapters.tools.files.io import open_directory, stat_nofollow
from agent_host.contracts.ports.access import current_workspace
from agent_host.contracts.ports.task_recorder import TaskRecorder
from agent_host.contracts.types.receipts import (
    UNDO_WINDOW_MS, FileOpEntry, ReceiptLimits, UndoFingerprint, UndoReason, UndoSpec,
)
from agent_host.contracts.types.task_context import current_task


@dataclass(frozen=True)
class UndoRecord:
    action: str
    path: Path
    original: Path | None
    fingerprint: tuple | None
    expires: float
    created_ms: int
    spec: UndoSpec
    task_id: str
    op_id: str
    recorder: TaskRecorder | None


# Finder writes these into any folder it shows; they never carry owner data.
_IGNORED_NAMES = frozenset({".DS_Store"})
# Bounds the time one snapshot can take (a walk of ~200k entries is ~2 s).
FINGERPRINT_MAX_ENTRIES = 200_000


class _CaptureLimit(ValueError):
    pass


def _raise_walk_error(error: OSError) -> None:
    raise error


def fingerprint(path: Path, *, limit: int | None = None, deadline: float | None = None,
                expected_identity: tuple[int, int] | None = None) -> tuple | None:
    """Identity of a file or tree: the root's own row plus a digest of every entry.

    Each entry contributes its relative path, device, inode, type and, for non-folders,
    size, mtime and ctime (symlinks: their target text). Folder times are left out:
    they change whenever Finder writes .DS_Store, which is ignored; adding, removing,
    renaming or editing anything inside still changes the digest. The value stays a
    few hundred bytes for any tree size.
    """
    digest = hashlib.sha256()
    count = 0
    bound = FINGERPRINT_MAX_ENTRIES if limit is None else limit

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
        if expected_identity is not None and (data.st_dev, data.st_ino) != expected_identity:
            return None
        root = row(data, path.name, ".", parent)
        if top >= 0:
            for current, directories, files, directory in os.fwalk(".", dir_fd=top, onerror=_raise_walk_error):
                directories.sort()
                for name in sorted(directories + [f for f in files if f not in _IGNORED_NAMES]):
                    count += 1
                    if count > bound:
                        raise _CaptureLimit(f"Folder exceeds the {bound}-item change limit")
                    if deadline is not None and time.monotonic() > deadline:
                        raise _CaptureLimit("Folder exceeded the fingerprint time limit")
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

    def add(self, action: str, path: Path, original: Path | None = None,
            *, expected_identity: tuple[int, int] | None = None,
            entry: FileOpEntry | None = None) -> str:
        # The mutation has already landed. An inaccessible or swapped item leaves a
        # disabled token instead of turning that success into a retryable files error.
        try:
            current = (fingerprint(path, expected_identity=expected_identity)
                       if expected_identity is not None else None)
        except (OSError, _CaptureLimit):
            current = None
        now = time.monotonic()
        self.records = {key: record for key, record in self.records.items() if record.expires > now}
        if len(self.records) >= 200:
            self.records.pop(next(iter(self.records)))
        token = uuid.uuid4().hex
        ctx = current_task()
        created_ms = entry.at_ms if entry is not None else int(time.time() * 1000)
        spec = entry.undo if entry is not None else None
        # A receipt's recording cap does not consume the independent, one-hour token.
        if spec is None or spec.not_undoable == "cap":
            capture = (capture_undo_fingerprint(path, HashBudget.per_call(),
                                                expected_identity=expected_identity)
                       if current is not None else Capture(None, "changed"))
            spec = UndoSpec("move_back" if original is not None else "to_trash",
                            str(path), str(original) if original is not None else None,
                            capture.fingerprint, created_ms + UNDO_WINDOW_MS,
                            capture.reason, current_workspace())
        if spec.fingerprint is not None and (
                spec.fingerprint.dev, spec.fingerprint.ino) != expected_identity:
            current = None
        self.records[token] = UndoRecord(action, path, original, current, now + 3600,
                                         created_ms, spec, ctx.task_id if ctx else "",
                                         entry.op_id if entry else "", ctx.recorder if ctx else None)
        return token

    def forget_op(self, task_id: str, op_id: str) -> None:
        if task_id and op_id:
            for token, record in tuple(self.records.items()):
                if record.task_id == task_id and record.op_id == op_id:
                    del self.records[token]
                    return

    def get(self, token: str) -> UndoRecord:
        record = self.records.get(token)
        if record is None or record.expires <= time.monotonic():
            self.records.pop(token, None)
            raise ValueError("Unknown or expired undo token")
        if record.fingerprint is None or fingerprint(
                record.path, expected_identity=record.fingerprint[0][1:3]) != record.fingerprint:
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
    parent = open_directory(path.parent)
    try:
        fd = os.open(path.name, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK | os.O_CLOEXEC,
                     dir_fd=parent)
    finally:
        os.close(parent)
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


def _capture(path: Path, budget: HashBudget | None,
             expected_identity: tuple[int, int] | None) -> Capture:
    """The capture; PermissionError propagates (callers decide what it means)."""
    try:
        st = stat_nofollow(path)
    except PermissionError:
        raise
    except OSError:
        return Capture(None, "changed")
    if expected_identity is not None and (st.st_dev, st.st_ino) != expected_identity:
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
        try:
            tree = fingerprint(path, limit=ReceiptLimits.FOLDER_CHILDREN_CAP,
                               deadline=budget.deadline if budget is not None else None,
                               expected_identity=(st.st_dev, st.st_ino))
        except _CaptureLimit:
            return Capture(None, "too_large")
        if tree is None or tree[0][1:3] != (st.st_dev, st.st_ino):
            return Capture(None, "changed")
        # Include the root mode as well as the recursive metadata for all descendants.
        digest = hashlib.sha256(repr(tree).encode()).hexdigest()
        return Capture(_stat_fingerprint(st, kind, tree_sha256=digest), None)
    parent = open_directory(path.parent)
    try:
        target = os.fsencode(os.readlink(path.name, dir_fd=parent))
    finally:
        os.close(parent)
    return Capture(_stat_fingerprint(st, kind, link_target_sha256=hashlib.sha256(target).hexdigest()), None)


def capture_undo_fingerprint(path: Path, budget: HashBudget | None, *,
                             expected_identity: tuple[int, int] | None = None) -> Capture:
    """The item as an op left it. A permission error is ``blocked``; anything gone or
    shifting while it is read is ``changed``; past the hash budget, ``too_large``."""
    try:
        return _capture(path, budget, expected_identity)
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
    if expected.kind == "dir":
        return bool(expected.tree_sha256) and current.tree_sha256 == expected.tree_sha256
    return expected.kind != "link" or current.link_target_sha256 == expected.link_target_sha256


def verify_full(path: Path, expected: UndoFingerprint) -> bool:
    """Is ``path`` exactly the item the op left? Re-raises PermissionError (the owner can
    grant access and retry); a missing item or any difference is False."""
    capture = _capture(path, None, (expected.dev, expected.ino))
    return capture.fingerprint is not None and _matches(capture.fingerprint, expected, with_hash=True)


def quick_matches(path: Path, expected: UndoFingerprint) -> bool:
    """``verify_full`` without reading file contents (P2-D11), for advisory checks."""
    try:
        st = stat_nofollow(path)
    except PermissionError:
        raise
    except OSError:
        return False
    current = _stat_fingerprint(st, _kind(st.st_mode))
    if expected.kind == "dir":
        return (current.kind, current.dev, current.ino) == (expected.kind, expected.dev, expected.ino)
    if current.kind == "link":
        current = _stat_fingerprint(st, "link", link_target_sha256=hashlib.sha256(
            os.fsencode(os.readlink(path))).hexdigest())
    return _matches(current, expected, with_hash=False)
