"""The only path from a VM workspace clone into the owner's real folder (agent environment,
Phase B: clone-and-land).

Edit runs execute in the agent's VM against an APFS clone of each granted folder; the app
observes what changed in the clone (the guest never reports changes). Each change lands
here, through the rules `files` applies, on paths opened fd-relative with O_NOFOLLOW on
every component:

1. The clone must live under the app's workspaces folder; the real folder must be granted.
2. A symlink in the clone never lands.
3. Protected locations (git internals and hooks, .envrc/.direnv, home dotfiles, ~/Library)
   are refused for an owner card (they land only through the files apply flow); a HEAD
   outside git's own HEAD locations never lands (Ruling 84a: no grant re-opens it).
4. A real file that changed since the baseline (the owner edited it mid-task) is a
   conflict: nothing is overwritten and both versions stay (the agent's in the clone).
5. An upsert copies the clone's bytes to a temp file beside the real one, fsyncs it and
   renames it over; the original is hard-linked into the Trash first, so its path is never
   briefly missing and nothing is ever deleted. A new executable bit is stripped (kept only
   when the real file already had it); setuid/setgid/sticky bits never land.
6. A delete moves the real file to the Trash.
7. Folders are created 0755.

Every landed change gets an undo token (`LandingUndo`); a build output folder
(node_modules, .build, …) gets one token for everything landed under it.
"""

from __future__ import annotations

import contextlib
import ctypes
import fcntl
import hashlib
import os
import stat
import sys
import threading
import unicodedata
import time
import uuid
from collections.abc import Callable, Mapping, Sequence
from dataclasses import dataclass, field
from pathlib import Path
from typing import Literal

from agent_host.adapters.tools.files.protected import (
    PROTECTED_REASON, fold, live_git_hook, protected_destination,
)
from agent_host.adapters.tools.shell.classifier import HEAD_NAME_REASON, head_write_denied
from agent_host.contracts.ports.access import inside_any

Fingerprint = tuple[int, int, int, int, int]  # dev, ino, size, mtime_ns, mode
ChangeKind = Literal["upsert", "delete"]

#: Build outputs land in bulk: one undo record per top-level folder of this name.
BUILD_OUTPUT_NAMES = frozenset({"node_modules", ".build", "DerivedData", "__pycache__", "dist",
                                ".venv"})
#: The root-local Trash `files` uses across volumes; the agent can't change it.
ROOT_TRASH_NAME = ".ai-agent-trash"
SNAPSHOT_MAX_ENTRIES = 200_000
_DIR_FLAGS = os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW | os.O_CLOEXEC
_COPY_CHUNK = 1 << 20
SYMLINK_REFUSAL = "symlinks are not created"
#: Session 3 (best-of-N with real edits): a file's bytes differ from what the owner reviewed.
CHANGED_AFTER_REVIEW = "the chosen version changed after you reviewed it; nothing was applied"
HELD_CLONE_GONE = "this version's own copy is gone or was replaced, so nothing landed"
#: A reviewed path's end state when it isn't a file's sha256 (Session 5's review).
EXPECTED_DELETED, EXPECTED_DIR, EXPECTED_LINK, EXPECTED_SPECIAL = "deleted", "dir", "link", "special"
READ_ONLY_REASON = "inside a Read Only workspace's folder"


class LandingError(Exception):
    """The whole landing is refused (a clone outside the workspaces folder, a real folder
    that isn't granted)."""


@dataclass(frozen=True)
class Change:
    root: int
    relative: str
    kind: ChangeKind
    is_dir: bool = False
    is_symlink: bool = False
    executable: bool = False
    size: int = 0


@dataclass(frozen=True)
class Landed:
    relative: str
    action: Literal["created", "replaced", "deleted", "folder"]
    undo_token: str | None
    fingerprint: Fingerprint | None  # the real item after landing (None: deleted)
    exec_stripped: bool = False
    backup: str | None = None        # where the original went (replaced, deleted)


@dataclass(frozen=True)
class Refused:
    relative: str
    reason: str
    needs_card: bool


@dataclass(frozen=True)
class Conflict:
    relative: str


@dataclass(frozen=True)
class LandingReport:
    landed: tuple[Landed, ...] = ()
    refused: tuple[Refused, ...] = ()
    conflicts: tuple[Conflict, ...] = ()

    def summary(self) -> str:
        n = len(self.landed)
        return (f"{n} change{'' if n == 1 else 's'} landed; {len(self.refused)} not landed "
                f"(see below); {len(self.conflicts)} conflict{'' if len(self.conflicts) == 1 else 's'}")


def _is_root_trash(name: str) -> bool:
    """APFS compares names case-insensitively and normalization-insensitively."""
    return fold(unicodedata.normalize("NFC", name)) == ROOT_TRASH_NAME


def fingerprint_of(status: os.stat_result) -> Fingerprint:
    return (status.st_dev, status.st_ino, status.st_size, status.st_mtime_ns, status.st_mode)


def snapshot(root: Path, *, max_entries: int = SNAPSHOT_MAX_ENTRIES) -> dict[str, Fingerprint]:
    """Fingerprints of every non-folder entry under `root` (never through a symlink), keyed by
    relative path: the baseline taken before the clone. The agent's Trash is skipped."""
    out: dict[str, Fingerprint] = {}
    top = os.open(os.fspath(root), _DIR_FLAGS)
    try:
        for current, directories, files, directory in os.fwalk(".", dir_fd=top):
            if current == ".":
                directories[:] = [d for d in directories if not _is_root_trash(d)]
            for name in files:
                if len(out) >= max_entries:
                    raise ValueError(f"the folder has more than {max_entries} items")
                status = os.stat(name, dir_fd=directory, follow_symlinks=False)
                relative = name if current == "." else f"{current[2:]}/{name}"
                out[relative] = fingerprint_of(status)
            for name in directories:  # fwalk lists dir symlinks here; record them as entries
                status = os.stat(name, dir_fd=directory, follow_symlinks=False)
                if stat.S_ISLNK(status.st_mode):
                    relative = name if current == "." else f"{current[2:]}/{name}"
                    out[relative] = fingerprint_of(status)
    finally:
        os.close(top)
    return out


def _parts(relative: str) -> tuple[str, ...]:
    if not relative or relative.startswith("/") or "\x00" in relative or len(relative) > 4096:
        raise ValueError("not a relative path")
    parts = tuple(relative.split("/"))
    if any(part in ("", ".", "..") for part in parts):
        raise ValueError("not a plain relative path")
    return parts


@dataclass(frozen=True)
class UndoStep:
    kind: Literal["created", "replaced", "deleted", "folder"]
    path: str                       # the real item
    backup: str | None              # where its original went
    after: Fingerprint | None       # the real item's state right after landing
    root: str = ""                  # the granted folder it landed in (real path)
    kept: Fingerprint | None = None  # the kept original's state when it was kept


@dataclass
class LandingRecord:
    token: str
    task_id: str
    steps: list[UndoStep] = field(default_factory=list)
    at: float = field(default_factory=time.time)
    request_id: str = ""  # the prompt whose run landed it ("" for the owner's own answers)


class LandingUndo:
    """Undo records for landed changes. Reversing checks every step first (all or
    nothing) and never deletes: the item being undone goes to the Trash.

    Records are indexed by the prompt's request id (what `shell.landed` carries), so a
    rewind finds a run's landings (`tokens_for`). In memory, like the records: a backend
    restart forgets both, and a rewind after one finds nothing to undo."""

    def __init__(self, *, trash_dir: Path | None = None, max_records: int = 5_000,
                 clock: Callable[[], float] = time.time) -> None:
        self.trash_dir = trash_dir
        self.lander: Lander | None = None  # set by the Lander that records here: its rules
        self._records: dict[str, LandingRecord] = {}
        self._by_request: dict[str, list[str]] = {}
        self._max = max_records
        self._clock = clock
        self._lock = threading.Lock()

    def open_record(self, task_id: str, request_id: str = "") -> LandingRecord:
        record = LandingRecord(token="land-" + uuid.uuid4().hex, task_id=task_id,
                               at=self._clock(), request_id=request_id)
        with self._lock:
            if len(self._records) >= self._max:
                self._forget(next(iter(self._records)))
            self._records[record.token] = record
            if request_id:
                self._by_request.setdefault(request_id, []).append(record.token)
        return record

    def _forget(self, token: str) -> None:
        """Drops a record and its index entry (the lock is held)."""
        record = self._records.pop(token, None)
        if record is None or not record.request_id:
            return
        tokens = self._by_request.get(record.request_id, [])
        if token in tokens:
            tokens.remove(token)
        if not tokens:
            self._by_request.pop(record.request_id, None)

    def get(self, token: str) -> LandingRecord | None:
        with self._lock:
            return self._records.get(token)

    def tokens_for_task(self, task_id: str) -> list[str]:
        with self._lock:
            return [t for t, r in self._records.items() if r.task_id == task_id and r.steps]

    def tokens_for(self, request_ids: set[str], since_ms: int) -> list[str]:
        """The undo tokens of these prompts' landings at or after `since_ms` (epoch
        milliseconds), newest first: the order a rewind reverses them in. A record that
        landed nothing (every change refused or conflicted) has no token here."""
        with self._lock:
            found = [(record.at, order, token)
                     for request_id in request_ids
                     for order, token in enumerate(self._by_request.get(request_id, ()))
                     if (record := self._records.get(token)) is not None and record.steps
                     and record.at * 1000 >= since_ms]
        # Newest first; within one prompt, the later-opened record first (equal clocks).
        return [token for _, _, token in sorted(found, key=lambda f: (f[0], f[1]), reverse=True)]

    def reverse(self, token: str) -> list[str]:
        """Undoes one landing record; returns the paths put back or moved away.

        Every step is judged first, all or nothing, by the landing's own rules as they are
        NOW (`Lander.undo_refusal`: the folder still granted; nothing inside a Read Only
        folder, an always-blocked or a protected location), and each item is reached from
        its granted folder one real folder at a time (O_NOFOLLOW): a link planted on the way
        since refuses, never redirects the undo. Nothing is deleted: what is undone goes to
        the Trash and a kept original is put back. Raises ValueError("Cannot undo: …")."""
        with self._lock:
            record = self._records.get(token)
        if record is None or not record.steps:
            raise ValueError("Unknown landing undo token")
        lander = self.lander
        if lander is None:
            raise ValueError("Cannot undo: the landing rules aren't available")
        for step in record.steps:
            lander.check_undo(step)
        touched: list[str] = []
        trash = self.trash_dir or _default_trash()
        for step in reversed(record.steps):
            lander.undo_step(step, trash, record.task_id)
            touched.append(step.path)
        with self._lock:
            self._forget(token)
        return touched


def _lstat(path: str) -> os.stat_result | None:
    try:
        return os.lstat(path)
    except FileNotFoundError:
        return None


def _default_trash() -> Path:
    return Path.home() / ".Trash"


def _trash_folder(trash_dir: Path, task_id: str) -> Path:
    """`<Trash>/AI Agent changes/<task>`: real folders owned by this user, never a link."""
    folder = trash_dir
    for name in ("", "AI Agent changes", task_id):  # "": the Trash itself, made if missing
        folder = folder / name if name else folder
        try:
            os.mkdir(folder, 0o700)
        except FileExistsError:
            pass
        status = os.lstat(folder)
        if not stat.S_ISDIR(status.st_mode) or status.st_uid != os.getuid():
            raise PermissionError(f"{folder} must be a real folder owned by this user")
    return folder


def _trash_name(folder: Path, name: str) -> Path:
    return folder / f"{uuid.uuid4().hex[:8]} {name}"


class Lander:
    def __init__(self, *, home: Path, allowed_roots: Sequence[Path] | Callable[[], Sequence[Path]],
                 trash_dir: Path, workspaces_base: Path, undo: LandingUndo,
                 is_blocked: Callable[[Path], bool] | None = None,
                 read_only_folders: Callable[[], Sequence[str]] | None = None) -> None:
        self.home = home
        self._roots = allowed_roots
        self.trash_dir = trash_dir
        self.workspaces_base = workspaces_base
        self.undo = undo
        if undo.trash_dir is None:
            undo.trash_dir = trash_dir
        undo.lander = self
        self.is_blocked = is_blocked
        self._read_only = read_only_folders

    def _read_only_folders(self) -> list[str] | None:
        """Read Only workspaces' folders now; None when they can't be read (nothing lands)."""
        if self._read_only is None:
            return []
        try:
            return [str(folder) for folder in self._read_only()]
        except Exception:  # noqa: BLE001 - an unreadable mode store is the strictest
            return None

    def _granted(self) -> list[str]:
        roots = self._roots() if callable(self._roots) else self._roots
        return [os.path.realpath(r) for r in roots]

    # Undo ----------------------------------------------------------------------------

    def undo_refusal(self, root: str, path: str) -> str | None:
        """Why the landing rules refuse to change `path` (in granted folder `root`) now; None
        when they allow it. The same rules `land` applies, judged at undo time."""
        if not root or root not in self._granted():
            return f"Cannot undo: {path}: its folder is not a granted folder"
        if not path.startswith(root.rstrip("/") + "/"):
            return f"Cannot undo: {path} is not inside its folder"
        try:
            parts = _parts(path[len(root.rstrip("/")) + 1:])
        except ValueError:
            return f"Cannot undo: {path} is not inside its folder"
        if _is_root_trash(parts[0]):
            return f"Cannot undo: {path} is in the agent's Trash, a protected location"
        read_only = self._read_only_folders()
        if read_only is None or (read_only and inside_any(path, read_only)):
            return f"Cannot undo: {path} is inside a Read Only folder"
        if self.is_blocked is not None and self.is_blocked(Path(path)):
            return f"Cannot undo: {path} is an always-blocked location"
        if live_git_hook(Path(path)) or protected_destination(Path(path), self.home) \
                or head_write_denied(Path(path)):
            return f"Cannot undo: {path} is a protected location"
        return None

    def _undo_parent(self, step: UndoStep) -> tuple[int, int, str]:
        """(root fd, parent fd, name) for a step, reached one real folder at a time; the
        caller closes both. Raises ValueError when the rules refuse or the way changed."""
        refusal = self.undo_refusal(step.root, step.path)
        if refusal is not None:
            raise ValueError(refusal)
        parts = _parts(step.path[len(step.root.rstrip("/")) + 1:])
        try:
            root_fd = os.open(step.root, _DIR_FLAGS)
        except OSError:
            raise ValueError(f"Cannot undo: {step.path}: its folder is gone or is now a link") from None
        try:
            parent = _open_chain(root_fd, parts[:-1], create=False)
        except FileNotFoundError:
            os.close(root_fd)
            raise ValueError(f"Cannot undo: the folder holding {step.path} is gone") from None
        except OSError:
            os.close(root_fd)
            raise ValueError(f"Cannot undo: a folder on the way to {step.path} is now a link "
                             "or a file (changed after it landed)") from None
        return root_fd, parent, parts[-1]

    def check_undo(self, step: UndoStep) -> None:
        """Raises ValueError("Cannot undo: …") unless `step` can be reversed now."""
        root_fd, parent, name = self._undo_parent(step)
        try:
            current = _stat_at(name, parent)
        finally:
            os.close(parent)
            os.close(root_fd)
        if step.kind in ("created", "replaced", "folder"):
            if current is None:
                raise ValueError(f"Cannot undo: {step.path} is gone")
            if step.kind == "folder" and not stat.S_ISDIR(current.st_mode):
                raise ValueError(f"Cannot undo: {step.path} changed after it landed")
            if step.kind != "folder" and fingerprint_of(current) != step.after:
                raise ValueError(f"Cannot undo: {step.path} changed after it landed")
        elif current is not None:
            raise ValueError(f"Cannot undo: {step.path} exists again")
        if step.backup is not None:
            folder, name = self._kept_folder(step)
            os.close(folder)

    def _kept_folder(self, step: UndoStep) -> tuple[int, str]:
        """The kept original's folder (fd) and name, reached one real folder at a time from
        where the landing keeps originals (the Trash, or the granted folder's own Trash);
        it must still be the file that was kept (same fingerprint), never a stand-in."""
        assert step.backup is not None
        backup = step.backup
        trash = os.fspath(self.trash_dir)
        local = step.root.rstrip("/") + "/" + ROOT_TRASH_NAME
        if backup.startswith(trash.rstrip("/") + "/"):
            base, rest = trash, backup[len(trash.rstrip("/")) + 1:]
        elif step.root and backup.startswith(local + "/"):
            base, rest = step.root, backup[len(step.root.rstrip("/")) + 1:]
        else:
            raise ValueError(f"Cannot undo: the kept original of {step.path} is gone (not where it was kept)")
        try:
            parts = _parts(rest)
            base_fd = os.open(base, _DIR_FLAGS)
        except (ValueError, OSError):
            raise ValueError(f"Cannot undo: the kept original of {step.path} is gone") from None
        try:
            folder = _open_chain(base_fd, parts[:-1], create=False)
        except OSError:
            raise ValueError(f"Cannot undo: the kept original of {step.path} is gone") from None
        finally:
            os.close(base_fd)
        kept = _stat_at(parts[-1], folder)
        if kept is None or not stat.S_ISREG(kept.st_mode) \
                or (step.kept is not None and fingerprint_of(kept) != step.kept):
            os.close(folder)
            raise ValueError(f"Cannot undo: the kept original of {step.path} is gone or changed")
        return folder, parts[-1]

    def undo_step(self, step: UndoStep, trash: Path, task_id: str) -> None:
        """Reverses one checked step, fd-relative: the landed item to the Trash, a kept
        original back in its place, a folder the landing made removed when empty."""
        root_fd, parent, name = self._undo_parent(step)
        try:
            # Judged again on the very folder fd it acts on: nothing changed since the check.
            current = _stat_at(name, parent)
            if step.kind == "folder":
                if current is not None and stat.S_ISDIR(current.st_mode):
                    with contextlib.suppress(OSError):  # only an empty folder the landing made
                        os.rmdir(name, dir_fd=parent)
                return
            if step.kind in ("created", "replaced"):
                if current is None or fingerprint_of(current) != step.after:
                    raise ValueError(f"Cannot undo: {step.path} changed after it landed")
                _trash_at(parent, root_fd, name, trash, task_id)
            elif current is not None:
                raise ValueError(f"Cannot undo: {step.path} exists again")
            if step.backup is not None:
                folder, kept = self._kept_folder(step)
                try:  # never over anything: an item planted since makes the undo fail
                    _rename_exclusive(folder, kept, parent, name)
                except FileExistsError:
                    raise ValueError(f"Cannot undo: {step.path} exists again") from None
                finally:
                    os.close(folder)
        finally:
            os.close(parent)
            os.close(root_fd)

    def land(self, *, real_root: Path, clone_root: Path, changes: Sequence[Change],
             baseline: Mapping[str, Fingerprint], task_id: str,
             expected_content: Mapping[str, str] | None = None,
             clone_identity: tuple[int, int] | None = None,
             request_id: str = "") -> LandingReport:
        """``expected_content`` (Session 3: a reviewed best-of-N version) maps every reviewed
        path to its end state: a file's sha256, or "deleted", "dir", "link" or "special". A
        path not in it, or in another state, is "changed after review": each file is hashed as
        it is copied and checked before its rename, and on any mismatch the whole landing is
        put back (all or nothing). ``clone_identity`` is checked on the clone folder actually
        opened. ``request_id`` (Session 5) files the undo records under the prompt that made
        them, so a run's rewind finds them."""
        real = os.path.realpath(real_root)
        if real not in self._granted():
            raise LandingError(f"{real_root} is not a granted folder")
        base = os.path.realpath(self.workspaces_base)
        clone = os.path.realpath(clone_root)
        if not clone.startswith(base + os.sep):
            raise LandingError("the workspace is not in the app's workspaces folder")
        clone_status = os.lstat(clone)
        if not stat.S_ISDIR(clone_status.st_mode) or clone_status.st_uid != os.getuid():
            raise LandingError("the workspace is not a folder owned by this user")
        real_fd = os.open(real, _DIR_FLAGS)
        clone_fd = os.open(clone, _DIR_FLAGS)
        if clone_identity is not None:
            opened_clone = os.fstat(clone_fd)
            if (opened_clone.st_dev, opened_clone.st_ino) != tuple(clone_identity):
                os.close(real_fd)
                os.close(clone_fd)
                return LandingReport(refused=tuple(
                    Refused(c.relative, HELD_CLONE_GONE, False) for c in changes))
        landed: list[Landed] = []
        refused: list[Refused] = []
        conflicts: list[Conflict] = []
        bulk: dict[str, LandingRecord] = {}
        opened: list[LandingRecord] = []
        changed_after_review = False
        read_only = self._read_only_folders()
        try:
            # Folders first (shallow to deep), then files, then deletes (deep to shallow):
            # a rename lands its new name before its old one goes.
            ordered = sorted(
                changes,
                key=lambda c: (2 if c.kind == "delete" else 0 if c.is_dir else 1,
                               -c.relative.count("/") if c.kind == "delete" else c.relative.count("/"),
                               c.relative))
            for change in ordered:
                try:
                    parts = _parts(change.relative)
                except ValueError as exc:
                    refused.append(Refused(change.relative, f"not a path inside the folder ({exc})",
                                           False))
                    continue
                if _is_root_trash(parts[0]):
                    refused.append(Refused(change.relative, "the agent's Trash can't be changed", False))
                    continue
                real_path = Path(real, *parts)
                if read_only is None or (read_only and inside_any(str(real_path), read_only)):
                    # Phase E: the owner's Read Only choice holds whatever mode the run had.
                    refused.append(Refused(change.relative, READ_ONLY_REASON, False))
                    continue
                if change.kind == "upsert" and head_write_denied(real_path):
                    # Ruling 84a: a planted HEAD makes git read a folder as a repository.
                    refused.append(Refused(change.relative, HEAD_NAME_REASON, False))
                    continue
                if live_git_hook(real_path) or protected_destination(real_path, self.home):
                    refused.append(Refused(change.relative, PROTECTED_REASON, True))
                    continue
                if self.is_blocked is not None and self.is_blocked(real_path):
                    refused.append(Refused(change.relative, "an always-blocked location", False))
                    continue
                if expected_content is not None and change.kind == "delete" \
                        and expected_content.get(change.relative) != EXPECTED_DELETED:
                    changed_after_review = True   # a delete the owner didn't review
                    break
                group = _bulk_key(parts)
                record = bulk.get(group) if group else None
                if group and record is None:
                    record = bulk[group] = self.undo.open_record(task_id, request_id)
                    opened.append(record)
                try:
                    outcome = self._land_one(change, parts, real_fd, clone_fd, real, baseline,
                                             task_id, record, request_id, expected_content,
                                             opened)
                except OSError as exc:
                    refused.append(Refused(change.relative, _os_reason(exc), False))
                    continue
                if isinstance(outcome, Refused) and outcome.reason == CHANGED_AFTER_REVIEW:
                    changed_after_review = True
                    break
                if isinstance(outcome, Landed):
                    landed.append(outcome)
                elif isinstance(outcome, Conflict):
                    conflicts.append(outcome)
                else:
                    refused.append(outcome)
        finally:
            os.close(real_fd)
            os.close(clone_fd)
        if changed_after_review:
            # All or nothing: put back what this landing applied, latest first, as on a stop.
            stuck = self.put_back([r.token for r in opened if r.steps])
            return LandingReport(refused=tuple(
                Refused(c.relative, CHANGED_AFTER_REVIEW, False) for c in changes) + stuck)
        return LandingReport(tuple(landed), tuple(refused), tuple(conflicts))

    def put_back(self, tokens: Sequence[str]) -> tuple[Refused, ...]:
        """Reverses these landing records, latest first. Anything that can't be put back is
        reported (never silently left), so the owner can undo it by hand."""
        stuck: list[Refused] = []
        for token in reversed(tokens):
            try:
                self.undo.reverse(token)
            except (ValueError, OSError) as exc:
                stuck.append(Refused(f"({token})", f"couldn't be put back: {exc}", False))
        return tuple(stuck)

    def _land_one(self, change: Change, parts: tuple[str, ...], real_fd: int, clone_fd: int,
                  real: str, baseline: Mapping[str, Fingerprint], task_id: str,
                  shared: LandingRecord | None, request_id: str = "",
                  expected_content: Mapping[str, str] | None = None,
                  opened: list[LandingRecord] | None = None) -> Landed | Refused | Conflict:
        record = shared
        if record is None:
            record = self.undo.open_record(task_id, request_id)
            if opened is not None:
                opened.append(record)
        name = parts[-1]
        real_path = os.path.join(real, *parts)
        if change.kind == "delete":
            parent = _open_chain(real_fd, parts[:-1], create=False)
            try:
                current = _stat_at(name, parent)
                if current is None:
                    return Refused(change.relative, "already gone", False)
                if stat.S_ISDIR(current.st_mode):
                    folder = os.open(name, _DIR_FLAGS, dir_fd=parent)
                    try:
                        occupied = bool(os.listdir(folder))
                    finally:
                        os.close(folder)
                    if occupied:
                        return Conflict(change.relative)  # the owner added something there
                    os.rmdir(name, dir_fd=parent)
                    return Landed(change.relative, "folder", None, None)
                if fingerprint_of(current) != baseline.get(change.relative):
                    return Conflict(change.relative)
                backup = _trash_target(self.trash_dir, task_id, name)
                try:
                    os.rename(name, backup, src_dir_fd=parent)
                except OSError as exc:
                    if exc.errno != 18:
                        raise
                    backup = _trash_name(_trash_folder(Path(real) / ROOT_TRASH_NAME, task_id), name)
                    os.rename(name, backup, src_dir_fd=parent)
                kept = fingerprint_of(os.stat(backup, follow_symlinks=False))
                record.steps.append(UndoStep("deleted", real_path, os.fspath(backup), None, real, kept))
                return Landed(change.relative, "deleted", record.token, None, backup=os.fspath(backup))
            finally:
                os.close(parent)

        source_parent = _open_chain(clone_fd, parts[:-1], create=False)
        try:
            source = _stat_at(name, source_parent)
            if expected_content is not None:
                # Every reviewed path must still be in its reviewed state, whatever it is.
                want = expected_content.get(change.relative)
                state = (None if source is None
                         else EXPECTED_LINK if stat.S_ISLNK(source.st_mode) or change.is_symlink
                         else EXPECTED_DIR if stat.S_ISDIR(source.st_mode)
                         else EXPECTED_SPECIAL if not stat.S_ISREG(source.st_mode) else "file")
                sentinels = (EXPECTED_DELETED, EXPECTED_DIR, EXPECTED_LINK, EXPECTED_SPECIAL)
                if want is None or state is None or (
                        want != state if state != "file" else want in sentinels):
                    return Refused(change.relative, CHANGED_AFTER_REVIEW, False)
            if source is None:
                return Refused(change.relative, "no longer in the workspace", False)
            if stat.S_ISLNK(source.st_mode) or change.is_symlink:
                return Refused(change.relative, SYMLINK_REFUSAL, False)
            created_dirs: list[str] = []
            parent = _open_chain(real_fd, parts[:-1] if not stat.S_ISDIR(source.st_mode) else parts,
                                 create=True, created=created_dirs)
            try:
                for created in created_dirs:
                    record.steps.append(UndoStep("folder", os.path.join(real, created), None, None, real))
                if stat.S_ISDIR(source.st_mode):
                    if created_dirs:
                        return Landed(change.relative, "folder", record.token, None)
                    return Landed(change.relative, "folder", None, None)
                if not stat.S_ISREG(source.st_mode):
                    return Refused(change.relative, "only files and folders land", False)
                return self._copy_in(change, name, real_path, source_parent, parent, baseline,
                                     task_id, record, real,
                                     verify=expected_content is not None,
                                     want=(expected_content or {}).get(change.relative))
            finally:
                os.close(parent)
        finally:
            os.close(source_parent)

    def _copy_in(self, change: Change, name: str, real_path: str, source_parent: int, parent: int,
                 baseline: Mapping[str, Fingerprint], task_id: str, record: LandingRecord,
                 real: str, *, verify: bool = False,
                 want: str | None = None) -> Landed | Refused | Conflict:
        current = _stat_at(name, parent)
        expected = baseline.get(change.relative)
        if current is not None and (stat.S_ISDIR(current.st_mode) or stat.S_ISLNK(current.st_mode)):
            return Conflict(change.relative)
        if (fingerprint_of(current) if current is not None else None) != expected:
            return Conflict(change.relative)
        # Non-blocking: the guest could swap the file for a FIFO after the lstat above, and
        # a blocking open would hang the landing. Decide from fstat on the open fd only.
        src = os.open(name, os.O_RDONLY | os.O_NOFOLLOW | os.O_CLOEXEC | os.O_NONBLOCK,
                      dir_fd=source_parent)
        temp = f".{name}.ai-agent-{uuid.uuid4().hex[:8]}"
        try:
            src_status = os.fstat(src)
            if not stat.S_ISREG(src_status.st_mode):
                return Refused(change.relative, "only files and folders land", False)
            fcntl.fcntl(src, fcntl.F_SETFL, fcntl.fcntl(src, fcntl.F_GETFL) & ~os.O_NONBLOCK)
            new_mode = stat.S_IMODE(src_status.st_mode) & 0o666 & ~0o002
            stripped = bool(src_status.st_mode & 0o111)
            if current is not None:
                old_mode = stat.S_IMODE(current.st_mode) & 0o777
                new_mode = old_mode  # keep the real file's permissions, exec bit included
                stripped = bool(src_status.st_mode & 0o111) and not old_mode & 0o111
            dst = os.open(temp, os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW | os.O_CLOEXEC,
                          0o600, dir_fd=parent)
            copied = hashlib.sha256()
            try:
                while chunk := os.read(src, _COPY_CHUNK):
                    copied.update(chunk)
                    view = memoryview(chunk)
                    while view:
                        view = view[os.write(dst, view):]
                os.fchmod(dst, new_mode)
                os.fsync(dst)
            finally:
                os.close(dst)
            if verify and copied.hexdigest() != want:
                # The staged bytes aren't what the owner reviewed: never renamed into place.
                os.unlink(temp, dir_fd=parent)
                return Refused(change.relative, CHANGED_AFTER_REVIEW, False)
        except BaseException:
            with contextlib.suppress(OSError):
                os.unlink(temp, dir_fd=parent)
            raise
        finally:
            os.close(src)
        backup: str | None = None
        try:
            # Re-check right before replacing: the owner may have saved in between.
            again = _stat_at(name, parent)
            if (fingerprint_of(again) if again is not None else None) != expected:
                os.unlink(temp, dir_fd=parent)
                return Conflict(change.relative)
            if again is not None:
                backup = os.fspath(_trash_target(self.trash_dir, task_id, name))
                try:
                    os.link(name, backup, src_dir_fd=parent, follow_symlinks=False)
                except OSError as exc:
                    if exc.errno != 18:  # EXDEV: keep the original in the root's own Trash
                        raise
                    local = _trash_name(_trash_folder(Path(real) / ROOT_TRASH_NAME, task_id), name)
                    os.link(name, local, src_dir_fd=parent, follow_symlinks=False)
                    backup = os.fspath(local)
            os.rename(temp, name, src_dir_fd=parent, dst_dir_fd=parent)
        except BaseException:
            with contextlib.suppress(OSError):
                os.unlink(temp, dir_fd=parent)
            raise
        after = fingerprint_of(os.stat(name, dir_fd=parent, follow_symlinks=False))
        action: Literal["created", "replaced"] = "replaced" if backup else "created"
        kept = fingerprint_of(os.stat(backup, follow_symlinks=False)) if backup else None
        record.steps.append(UndoStep(action, real_path, backup, after, real, kept))
        return Landed(change.relative, action, record.token, after, exec_stripped=stripped,
                      backup=backup)


_RENAME_EXCL = 0x00000004  # renameatx_np: fail with EEXIST rather than replace


def _rename_exclusive(src_dir: int, src: str, dst_dir: int, dst: str) -> None:
    """Renames src (in src_dir) to dst (in dst_dir) only when dst doesn't exist, atomically."""
    if sys.platform == "darwin":
        libc = ctypes.CDLL(None, use_errno=True)
        if libc.renameatx_np(src_dir, os.fsencode(src), dst_dir, os.fsencode(dst), _RENAME_EXCL) != 0:
            err = ctypes.get_errno()
            raise OSError(err, os.strerror(err))
        return
    os.link(src, dst, src_dir_fd=src_dir, dst_dir_fd=dst_dir, follow_symlinks=False)
    os.unlink(src, dir_fd=src_dir)


def _trash_at(parent: int, root_fd: int, name: str, trash: Path, task_id: str) -> None:
    """Moves `name` (in folder `parent`) to the Trash; across volumes, to the granted
    folder's own Trash, reached from `root_fd`. Never deletes, never follows a link."""
    try:
        os.rename(name, _trash_target(trash, task_id, name), src_dir_fd=parent)
        return
    except OSError as exc:
        if exc.errno != 18:  # EXDEV
            raise
    folder = os.dup(root_fd)
    try:
        for part in (ROOT_TRASH_NAME, task_id):
            with contextlib.suppress(FileExistsError):
                os.mkdir(part, 0o700, dir_fd=folder)
            child = os.open(part, _DIR_FLAGS, dir_fd=folder)
            os.close(folder)
            folder = child
            status = os.fstat(folder)
            if not stat.S_ISDIR(status.st_mode) or status.st_uid != os.getuid():
                raise PermissionError("the folder's Trash must be a real folder owned by this user")
        os.rename(name, f"{uuid.uuid4().hex[:8]} {name}", src_dir_fd=parent, dst_dir_fd=folder)
    finally:
        os.close(folder)


def _bulk_key(parts: tuple[str, ...]) -> str | None:
    for index, part in enumerate(parts):
        if part in BUILD_OUTPUT_NAMES:
            return "/".join(parts[:index + 1])
    return None


def _trash_target(trash_dir: Path, task_id: str, name: str) -> Path:
    return _trash_name(_trash_folder(trash_dir, task_id), name)


def _stat_at(name: str, directory: int) -> os.stat_result | None:
    try:
        return os.stat(name, dir_fd=directory, follow_symlinks=False)
    except FileNotFoundError:
        return None


def _open_chain(root_fd: int, parts: Sequence[str], *, create: bool,
                created: list[str] | None = None) -> int:
    """Opens root/parts... one real folder at a time (O_NOFOLLOW: a symlinked component
    fails with ELOOP/ENOTDIR), creating missing ones 0755 when asked."""
    fd = os.dup(root_fd)
    try:
        for index, part in enumerate(parts):
            try:
                child = os.open(part, _DIR_FLAGS, dir_fd=fd)
            except FileNotFoundError:
                if not create:
                    raise
                os.mkdir(part, 0o755, dir_fd=fd)
                child = os.open(part, _DIR_FLAGS, dir_fd=fd)
                os.fchmod(child, 0o755)
                if created is not None:
                    created.append("/".join(parts[:index + 1]))
            os.close(fd)
            fd = child
        return fd
    except BaseException:
        os.close(fd)
        raise


def _os_reason(exc: OSError) -> str:
    if exc.errno in (20, 62):  # ENOTDIR, ELOOP
        return "the path goes through a symbolic link or a file"
    if exc.errno == 2:
        return "a folder on the way is missing"
    if exc.errno == 13 or exc.errno == 1:
        return "permission denied"
    if exc.errno == 28:
        return "the disk is full"
    return exc.strerror or "it couldn't be written"
