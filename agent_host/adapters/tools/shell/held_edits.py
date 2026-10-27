"""Best-of-N with real edits, on the shell's clone-and-land (Session 3, landing 2).

``ShellHeldEdits`` is core's ``HeldEditsPort``: what a variant changed in its own clone (read
fd-relative with O_NOFOLLOW on every component, at most 256 KB a file), landing the owner's
chosen variant through ``ShellPlugin.release_held`` (registry, lander, audit, ``shell.landed``),
and discarding the others (the app deletes their clone folders; ``remaining`` checks).
"""

from __future__ import annotations

import difflib
import hashlib
import os
import stat
from typing import Any, Final

from agent_host.adapters.tools.shell.lander import (
    _DIR_FLAGS, CHANGED_AFTER_REVIEW, EXPECTED_DELETED, EXPECTED_DIR, EXPECTED_LINK,
    EXPECTED_SPECIAL, LandingError,
)
from agent_host.contracts.ports.held_edits import (
    HeldChange, HeldChangeKind, HeldDiff, HeldLanding, SendShellEvent,
)
from agent_host.contracts.types.errors import AdapterError

MAX_DIFF_BYTES: Final = 256 * 1024
#: Every landed file's content is hashed into the review digest; past this, it can't land.
MAX_HASH_BYTES: Final = 1 << 30
UNVERIFIABLE: Final = "unverifiable"
MAX_SHOWN: Final = 500
LINK_NOTE: Final = "a link; links never land"
BINARY_NOTE: Final = "binary or larger than 256 KB"
FOLDER_NOTE: Final = "a folder"
_SOURCE: Final = "held_edits"


def _inspect(root: str, relative: str) -> tuple[str, bytes | None, str]:
    """(kind, bytes or None when too large, fingerprint) of one path: kind is missing, file,
    dir or link (a link anywhere on the way counts as a link)."""
    parts = relative.split("/")
    fd = os.open(root, _DIR_FLAGS)
    try:
        for name in parts[:-1]:
            try:
                status = os.stat(name, dir_fd=fd, follow_symlinks=False)
            except FileNotFoundError:
                return "missing", None, ""
            if stat.S_ISLNK(status.st_mode):
                return "link", None, ""
            if not stat.S_ISDIR(status.st_mode):
                return "missing", None, ""
            next_fd = os.open(name, _DIR_FLAGS, dir_fd=fd)
            os.close(fd)
            fd = next_fd
        try:
            status = os.stat(parts[-1], dir_fd=fd, follow_symlinks=False)
        except FileNotFoundError:
            return "missing", None, ""
        if stat.S_ISLNK(status.st_mode):
            return "link", None, ""
        if stat.S_ISDIR(status.st_mode):
            return "dir", None, "dir"
        if not stat.S_ISREG(status.st_mode):
            return "file", None, "special"        # never opened; the lander refuses it
        # Non-blocking, and the type re-checked on the open file: a path swapped for a FIFO
        # after the stat above never blocks. The whole content is hashed (never size or time),
        # so the digest binds exactly the bytes the owner reviewed.
        leaf = os.open(parts[-1], os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK | os.O_CLOEXEC,
                       dir_fd=fd)
        try:
            if not stat.S_ISREG(os.fstat(leaf).st_mode):
                return "file", None, "special"
            content, total, kept = hashlib.sha256(), 0, bytearray()
            while chunk := os.read(leaf, 1 << 20):
                total += len(chunk)
                if total > MAX_HASH_BYTES:
                    return "file", None, UNVERIFIABLE
                content.update(chunk)
                if total <= MAX_DIFF_BYTES:
                    kept += chunk
        finally:
            os.close(leaf)
        return "file", (bytes(kept) if total <= MAX_DIFF_BYTES else None), content.hexdigest()
    finally:
        os.close(fd)


def _text(data: bytes | None) -> list[str] | None:
    if data is None or b"\x00" in data:
        return None
    try:
        return data.decode("utf-8").splitlines(keepends=True)
    except UnicodeDecodeError:
        return None


def end_state(kind: str, fingerprint: str) -> str:
    """A path's reviewed end state for the lander: a file's sha256, else a sentinel."""
    return {"missing": EXPECTED_DELETED, "dir": EXPECTED_DIR,
            "link": EXPECTED_LINK}.get(kind) or (
        EXPECTED_SPECIAL if fingerprint == "special" else fingerprint)


def _change(root: str, clone: str, relative: str
            ) -> tuple[HeldChange | None, str, str | None]:
    """The change (None when there is none), its digest fingerprint, and the path's end state
    in the clone (None when it is in neither the clone nor the folder). Each side is read
    once: the diff, its digest and the end state the lander checks all come from that read."""
    clone_read = _inspect(clone, relative)
    real_read = _inspect(root, relative)
    change, fingerprint = _diff_one(root, relative, clone_read, real_read)
    if clone_read[0] == "missing" and real_read[0] == "missing":
        return change, fingerprint, None
    return change, fingerprint, end_state(clone_read[0], clone_read[2])


def _diff_one(root: str, relative: str, clone_read: tuple[str, bytes | None, str],
              real_read: tuple[str, bytes | None, str]) -> tuple[HeldChange | None, str]:
    new_kind, new_data, new_print = clone_read
    old_kind, old_data, _ = real_read
    if new_kind == "link":
        return HeldChange(root, relative, "link", None, LINK_NOTE), "link"
    if new_kind == "missing":
        if old_kind == "missing":
            return None, ""
        old = _text(old_data) if old_kind == "file" else None
        diff = "".join(difflib.unified_diff(old, [], f"a/{relative}", "/dev/null")) \
            if old is not None else None
        note = None if diff is not None else (FOLDER_NOTE if old_kind == "dir" else BINARY_NOTE)
        return HeldChange(root, relative, "deleted", diff or None, note), "deleted"
    if new_kind == "dir":
        if old_kind == "dir":
            return None, ""
        return HeldChange(root, relative, "added", None, FOLDER_NOTE), "dir"
    if old_kind == "file" and old_data is not None and old_data == new_data:
        return None, ""
    kind: HeldChangeKind = "changed" if old_kind == "file" else "added"
    new, old = _text(new_data), (_text(old_data) if old_kind == "file" else [])
    if new is None or old is None:
        return HeldChange(root, relative, kind, None, BINARY_NOTE), new_print
    source = f"a/{relative}" if kind == "changed" else "/dev/null"
    diff = "".join(difflib.unified_diff(old, new, source, f"b/{relative}"))
    return HeldChange(root, relative, kind, diff, None), new_print


class ShellHeldEdits:
    def __init__(self, plugin: Any) -> None:
        self._plugin = plugin       # the shell plugin owns the registry and its lander

    def available(self) -> bool:
        from agent_host.adapters.tools.shell.plugin import _vm_edit_enabled
        return _vm_edit_enabled()

    def diff(self, workspace_id: str) -> HeldDiff:
        return self._scan(workspace_id)[0]

    def _scan(self, workspace_id: str) -> tuple[HeldDiff, bool, dict[str, dict[str, str]]]:
        """The diff, whether any change is too large to verify (it can't land), and each changed
        file's reviewed sha256 per folder (the lander checks the bytes it copies against it)."""
        unverifiable = False
        reviewed: dict[str, dict[str, str]] = {}
        registry = self._plugin._registry()
        clones = registry.held_clones(workspace_id)
        changes: list[HeldChange] = []
        digest = hashlib.sha256()
        try:
            for root, relatives in registry.pending(workspace_id).items():
                clone = clones.get(root)
                if clone is None:
                    continue
                for relative in relatives:
                    change, fingerprint, state = _change(root, clone, relative)
                    if state is not None:   # every touched path's end state, changed or not
                        reviewed.setdefault(root, {})[relative] = state
                    if change is None:
                        continue
                    changes.append(change)
                    unverifiable = unverifiable or fingerprint == UNVERIFIABLE
                    digest.update("\x00".join((root, relative, change.kind, fingerprint,
                                               change.diff or "")).encode())
        except OSError as exc:
            raise AdapterError("the variant's copy can't be read", source=_SOURCE,
                               cause=exc) from exc
        return HeldDiff(changes=tuple(changes[:MAX_SHOWN]), digest="sha256:" + digest.hexdigest(),
                        truncated=len(changes) > MAX_SHOWN), unverifiable, reviewed

    async def release(self, workspace_id: str, *, task_id: str, run_id: str, request_id: str,
                      session_id: str, send: SendShellEvent | None,
                      expected_digest: str) -> HeldLanding:
        # What lands must be what the owner reviewed: recompute, right before landing.
        current, unverifiable, reviewed = self._scan(workspace_id)
        if unverifiable:
            raise AdapterError("a changed file is too large to verify; nothing landed",
                               source=_SOURCE)
        if current.truncated:
            raise AdapterError("too many changes to review; nothing landed", source=_SOURCE)
        if current.digest != expected_digest:
            raise AdapterError("the version's copy changed since you reviewed it; review it "
                               "again", source=_SOURCE)
        try:
            reports, text = await self._plugin.release_held(
                workspace_id, task_id=task_id, run_id=run_id, request_id=request_id,
                session_id=session_id, send=send, expected=reviewed)
        except (ValueError, OSError, LandingError) as exc:
            raise AdapterError("the chosen version couldn't land", source=_SOURCE,
                               cause=exc) from exc
        if any(r.reason == CHANGED_AFTER_REVIEW for _, report in reports
               for r in report.refused):
            # The lander found other bytes than the reviewed ones while copying: nothing landed.
            raise AdapterError(CHANGED_AFTER_REVIEW, source=_SOURCE)
        tokens = tuple(dict.fromkeys(item.undo_token for _, report in reports
                                     for item in report.landed if item.undo_token))
        return HeldLanding(landed=sum(len(r.landed) for _, r in reports),
                           refused=sum(len(r.refused) for _, r in reports),
                           conflicts=sum(len(r.conflicts) for _, r in reports),
                           undo_tokens=tokens, summary=text)

    def discard(self, workspace_id: str) -> tuple[str, ...]:
        registry = self._plugin._registry()
        clones = tuple(registry.held_clones(workspace_id).values())
        registry.discard(workspace_id)
        return clones

    def remaining(self, clones: tuple[str, ...]) -> tuple[str, ...]:
        base = os.path.abspath(str(self._plugin._registry().lander.workspaces_base))
        return tuple(c for c in clones
                     if os.path.abspath(c).startswith(base + os.sep) and os.path.lexists(c))
