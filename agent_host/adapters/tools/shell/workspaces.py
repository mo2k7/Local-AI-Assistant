"""Per-run workspaces for VM edit runs (agent environment, clone-and-land).

For each workspace (one per task) and granted folder, the backend keeps the baseline every
landing checks conflicts against. The first edit run takes it with ``snapshot`` BEFORE the
app clones the folder, so an owner edit in between can only show up as a conflict, never be
overwritten. Before each later run, the folder is compared with the baseline again: what the
owner changed (and the agent hasn't conflicted on) is sent to the app to refresh into the
clone, so the agent works on current files. After the run, ``land`` passes what the app saw
change in the clone through the lander and moves the baseline forward.

A held workspace (Session 3's best-of-N with real edits) records each run's changes instead of
landing them: the variant works only in its own clone until the owner chooses it. ``release``
then lands everything through ``land`` (the same lander rules, undo and journal), with each
path's kind and type read from one fd-relative lstat walk of the clone, and refuses the lot if
the clone is gone or was replaced (its (st_dev, st_ino) changed). Held workspaces are never
evicted.
"""

from __future__ import annotations

import errno
import os
import stat
import threading
import time
from collections import OrderedDict
from collections.abc import Mapping, Sequence
from dataclasses import dataclass, field
from pathlib import Path
from typing import Any

from agent_host.adapters.tools.shell.lander import (
    _DIR_FLAGS, CHANGED_AFTER_REVIEW, HELD_CLONE_GONE, Change, Fingerprint, Lander,
    LandingError, LandingReport, Refused, _parts, fingerprint_of, snapshot,
)
from agent_host.contracts.types.receipts import (
    UNDO_WINDOW_MS, FileOpEntry, UndoSpec, new_op_id,
)

MAX_REFRESH_PATHS = 10_000
MAX_LISTED = 20
#: Paths one held workspace may record before it is refused (checked before recording).
MAX_HELD_PATHS = 20_000


@dataclass
class _RootState:
    baseline: dict[str, Fingerprint]
    conflicts: set[str] = field(default_factory=set)


@dataclass
class _Held:
    """A best-of-N variant's workspace: what its runs changed, kept until the owner chooses."""

    clones: dict[str, str] = field(default_factory=dict)            # root -> clone path
    identity: dict[str, tuple[int, int] | None] = field(default_factory=dict)  # dev, ino
    touched: dict[str, dict[str, None]] = field(default_factory=dict)  # root -> paths, in order
    count: int = 0
    broken: bool = False      # a later run named another clone for a folder: land nothing


def _clone_identity(clone: str) -> tuple[int, int] | None:
    try:
        status = os.lstat(clone)
    except OSError:
        return None
    return (status.st_dev, status.st_ino) if stat.S_ISDIR(status.st_mode) else None


def _lstat_in(clone_fd: int, parts: tuple[str, ...]) -> tuple[os.stat_result | None, bool]:
    """(status, through_link) of one path in the clone, walking fd-relative with O_NOFOLLOW:
    a symlink anywhere on the way reports through_link, never what it points to."""
    fd = os.dup(clone_fd)
    try:
        for name in parts[:-1]:
            try:
                next_fd = os.open(name, _DIR_FLAGS, dir_fd=fd)
            except FileNotFoundError:
                return None, False
            except OSError as exc:
                if exc.errno not in (errno.ELOOP, errno.ENOTDIR):
                    raise
                try:
                    status = os.stat(name, dir_fd=fd, follow_symlinks=False)
                except OSError:
                    return None, False
                return None, stat.S_ISLNK(status.st_mode)
            os.close(fd)
            fd = next_fd
        try:
            return os.stat(parts[-1], dir_fd=fd, follow_symlinks=False), False
        except (FileNotFoundError, NotADirectoryError):
            return None, False
    finally:
        os.close(fd)


def _held_changes(root: str, clone: str, relatives: Sequence[str],
                  baseline: Mapping[str, Fingerprint]) -> list[dict[str, Any]]:
    """The final state of each touched path, from one walk of the clone."""
    changes: list[dict[str, Any]] = []
    clone_fd = os.open(clone, _DIR_FLAGS)
    try:
        for relative in relatives:
            status, through_link = _lstat_in(clone_fd, tuple(relative.split("/")))
            item: dict[str, Any] = {"root": root, "relative": relative, "kind": "upsert"}
            if through_link or (status is not None and stat.S_ISLNK(status.st_mode)):
                item["is_symlink"] = True
            elif status is None:
                if relative not in baseline:
                    continue              # made and removed again: nothing to land
                item["kind"] = "delete"
            elif stat.S_ISDIR(status.st_mode):
                item["is_dir"] = True
            else:
                item["executable"] = stat.S_ISREG(status.st_mode) and bool(status.st_mode & 0o111)
                item["size"] = status.st_size
            changes.append(item)
    finally:
        os.close(clone_fd)
    return changes


class WorkspaceRegistry:
    def __init__(self, *, lander: Lander, max_workspaces: int = 16,
                 max_held_paths: int = MAX_HELD_PATHS) -> None:
        self.lander = lander
        self._states: OrderedDict[str, dict[str, _RootState]] = OrderedDict()
        self._held: dict[str, _Held] = {}
        self._max = max_workspaces
        self._max_held = max_held_paths
        self._lock = threading.Lock()

    def prepare(self, workspace_id: str, roots: Sequence[str]) -> list[dict[str, Any]]:
        """Baselines for new folders; for known ones, the owner's changes to refresh into
        the clone (``[{"root", "paths"}]``). A new baseline is ``{"root", "paths": [],
        "fresh": true}``: the app clones that folder anew, never reusing a clone made against
        an older state (one kept from before the backend restarted, or from before this
        workspace fell out of the registry's memory), whose edits would otherwise land over
        the owner's newer files with no conflict seen. Raises ValueError for a folder too
        large to track (the caller then keeps the run on the host engine)."""
        with self._lock:
            states = self._states.setdefault(workspace_id, {})
            self._states.move_to_end(workspace_id)
            while len(self._states) > self._max:
                # A held workspace is never evicted: its baseline is what release checks.
                victim = next((ws for ws in self._states if ws not in self._held), None)
                if victim is None:
                    break
                del self._states[victim]
        refresh: list[dict[str, Any]] = []
        for root in roots:
            current = snapshot(Path(root))
            with self._lock:
                state = states.get(root)
                if state is None:
                    states[root] = _RootState(baseline=current)
                    refresh.append({"root": root, "paths": [], "fresh": True})
                    continue
                changed = sorted(rel for rel in set(current) | set(state.baseline)
                                 if current.get(rel) != state.baseline.get(rel)
                                 and rel not in state.conflicts)
                for rel in changed:
                    if rel in current:
                        state.baseline[rel] = current[rel]
                    else:
                        state.baseline.pop(rel, None)
            if changed:
                if len(changed) > MAX_REFRESH_PATHS:
                    raise ValueError("too many owner changes to refresh the workspace")
                refresh.append({"root": root, "paths": changed})
        return refresh

    def land(self, workspace_id: str, clones: Sequence[Mapping[str, Any]],
             changes: Sequence[Mapping[str, Any]], task_id: str, request_id: str = "", *,
             expected_content: Mapping[str, str] | None = None,
             clone_identity: tuple[int, int] | None = None
             ) -> list[tuple[str, LandingReport]]:
        """Lands one run's changes, per folder; the baseline moves to what landed. Each undo
        record carries `request_id` (the prompt's), so a rewind finds them."""
        with self._lock:
            states = dict(self._states.get(workspace_id) or {})
        clone_of = {c.get("root"): c.get("clone") for c in clones
                    if isinstance(c.get("root"), str) and isinstance(c.get("clone"), str)}
        grouped: dict[str, list[Change]] = {}
        for raw in changes:
            root, relative, kind = raw.get("root"), raw.get("relative"), raw.get("kind")
            if not isinstance(root, str) or not isinstance(relative, str) or kind not in ("upsert", "delete"):
                continue
            raw_size = raw.get("size")
            grouped.setdefault(root, []).append(Change(
                0, relative, kind, is_dir=raw.get("is_dir") is True,
                is_symlink=raw.get("is_symlink") is True, executable=raw.get("executable") is True,
                size=raw_size if isinstance(raw_size, int) and not isinstance(raw_size, bool) else 0))
        reports: list[tuple[str, LandingReport]] = []
        for root, items in grouped.items():
            state, clone = states.get(root), clone_of.get(root)
            if state is None or clone is None:
                reports.append((root, LandingReport(refused=tuple(
                    Refused(c.relative, "this folder has no baseline in this workspace", False)
                    for c in items))))
                continue
            try:
                report = self.lander.land(real_root=Path(root), clone_root=Path(clone),
                                          changes=items, baseline=state.baseline, task_id=task_id,
                                          request_id=request_id,
                                          expected_content=expected_content,
                                          clone_identity=clone_identity)
            except (LandingError, OSError) as exc:
                reports.append((root, LandingReport(refused=tuple(
                    Refused(c.relative, f"not landed: {exc}", False) for c in items))))
                continue
            with self._lock:
                for item in report.landed:
                    if item.action == "folder":
                        continue
                    if item.fingerprint is None:
                        state.baseline.pop(item.relative, None)
                    else:
                        state.baseline[item.relative] = item.fingerprint
                state.conflicts.update(c.relative for c in report.conflicts)
            reports.append((root, report))
        return reports

    def resolve_conflict(self, workspace_id: str, root: str, relative: str, keep: str,
                         clone: str, task_id: str) -> LandingReport:
        """The owner's answer to a conflict. "yours": the agent's copy is dropped (the next
        run refreshes the clone with the owner's version). "agent": the agent's version lands
        over the owner's, whose file goes to the Trash (undoable)."""
        with self._lock:
            state = (self._states.get(workspace_id) or {}).get(root)
        if state is None or relative not in state.conflicts:
            raise ValueError("no such conflict")
        if keep == "yours":
            with self._lock:
                state.conflicts.discard(relative)
            return LandingReport()
        if keep != "agent":
            raise ValueError("keep must be yours or agent")
        current = os.lstat(os.path.join(root, relative)) if os.path.lexists(
            os.path.join(root, relative)) else None
        baseline = dict(state.baseline)
        if current is not None:
            baseline[relative] = fingerprint_of(current)
        else:
            baseline.pop(relative, None)
        report = self.lander.land(real_root=Path(root), clone_root=Path(clone),
                                  changes=[Change(0, relative, "upsert")], baseline=baseline,
                                  task_id=task_id)
        with self._lock:
            for item in report.landed:
                if item.fingerprint is not None:
                    state.baseline[item.relative] = item.fingerprint
            if report.landed:
                state.conflicts.discard(relative)
        return report

    def discard(self, workspace_id: str) -> None:
        with self._lock:
            self._states.pop(workspace_id, None)
            self._held.pop(workspace_id, None)

    # -- held workspaces (best-of-N variants) ------------------------------------------------

    def hold(self, workspace_id: str) -> None:
        with self._lock:
            self._states.setdefault(workspace_id, {})
            self._held.setdefault(workspace_id, _Held())

    def is_held(self, workspace_id: str) -> bool:
        with self._lock:
            return workspace_id in self._held

    def pending(self, workspace_id: str) -> dict[str, tuple[str, ...]]:
        with self._lock:
            held = self._held.get(workspace_id)
            return {} if held is None else {
                root: tuple(paths) for root, paths in held.touched.items() if paths}

    def held_clones(self, workspace_id: str) -> dict[str, str]:
        with self._lock:
            held = self._held.get(workspace_id)
            return {} if held is None else dict(held.clones)

    def record_held(self, workspace_id: str, clones: Sequence[Mapping[str, Any]],
                    changes: Sequence[Mapping[str, Any]], *, complete: bool = True) -> int:
        """Record one run's changes instead of landing them; returns how many paths the
        workspace now holds. Raises ValueError (nothing recorded) past the path cap. An
        incomplete list (the app's overflowed) means the record can't be trusted: the
        workspace then lands nothing."""
        clone_of = {c.get("root"): c.get("clone") for c in clones
                    if isinstance(c.get("root"), str) and isinstance(c.get("clone"), str)}
        with self._lock:
            held = self._held.get(workspace_id)
            known = set(self._states.get(workspace_id) or {})
        if held is None:
            raise ValueError("this workspace isn't held")
        new: dict[str, dict[str, None]] = {}
        for raw in changes:
            root, relative = raw.get("root"), raw.get("relative")
            if not isinstance(root, str) or not isinstance(relative, str) \
                    or root not in known or root not in clone_of:
                continue
            try:
                _parts(relative)
            except ValueError:
                continue
            if relative not in held.touched.get(root, {}):
                new.setdefault(root, {})[relative] = None
        identities = {root: _clone_identity(str(clone_of[root]))
                      for root in new if root not in held.clones}
        with self._lock:
            if not complete:
                held.broken = True
            added = sum(len(paths) for paths in new.values())
            if held.count + added > self._max_held:
                raise ValueError("too many changes in this version's copy to keep")
            for root, paths in new.items():
                if root not in held.clones:
                    held.clones[root] = str(clone_of[root])
                    held.identity[root] = identities[root]
                elif held.clones[root] != clone_of[root]:
                    held.broken = True
                held.touched.setdefault(root, {}).update(paths)
            held.count += added
            return held.count

    def release(self, workspace_id: str, task_id: str, *, request_id: str | None = None,
                expected: Mapping[str, Mapping[str, str]] | None = None
                ) -> list[tuple[str, LandingReport]]:
        """Land everything the held workspace recorded, through ``land``, and end the hold.
        A folder whose clone is gone or was replaced lands nothing. ``request_id`` is the
        winner's prompt: its undo records are filed under it, so rewinding the winning run
        finds the landing (Session 5's ``LandingUndo.tokens_for``)."""
        with self._lock:
            held = self._held.get(workspace_id)
            states = dict(self._states.get(workspace_id) or {})
        if held is None:
            raise ValueError("this workspace isn't held")
        reports: list[tuple[str, LandingReport]] = []
        for root, touched in held.touched.items():
            clone, state = held.clones.get(root), states.get(root)
            if held.broken or clone is None or state is None \
                    or held.identity.get(root) is None \
                    or _clone_identity(clone) != held.identity.get(root):
                reports.append((root, LandingReport(refused=tuple(
                    Refused(rel, HELD_CLONE_GONE, False) for rel in touched))))
                break   # all or nothing: what landed before is put back below
            try:
                changes = _held_changes(root, clone, list(touched), state.baseline)
            except OSError:
                reports.append((root, LandingReport(refused=tuple(
                    Refused(rel, HELD_CLONE_GONE, False) for rel in touched))))
                continue
            landed_now = self.land(workspace_id, [{"root": root, "clone": clone}], changes,
                                   task_id, request_id or "",
                                   expected_content=None if expected is None
                                   else dict(expected.get(root) or {}),
                                   clone_identity=held.identity.get(root))
            reports += landed_now
            if any(r.reason in (CHANGED_AFTER_REVIEW, HELD_CLONE_GONE)
                   for _, report in landed_now for r in report.refused):
                break
        if any(r.reason in (CHANGED_AFTER_REVIEW, HELD_CLONE_GONE) for _, report in reports
               for r in report.refused):
            # All or nothing across the whole release: the folders that already landed are put
            # back too, and the version stays held for another look.
            return self._put_back_release(reports)
        with self._lock:
            self._held.pop(workspace_id, None)
        return reports

    def _put_back_release(self, reports: list[tuple[str, LandingReport]]
                          ) -> list[tuple[str, LandingReport]]:
        undone: list[tuple[str, LandingReport]] = []
        for root, report in reports:
            if not report.landed:
                undone.append((root, report))
                continue
            tokens = list(dict.fromkeys(i.undo_token for i in report.landed if i.undo_token))
            stuck = self.lander.put_back(tokens)
            undone.append((root, LandingReport(refused=tuple(
                Refused(i.relative, CHANGED_AFTER_REVIEW, False) for i in report.landed)
                + report.refused + stuck)))
        return undone


#: At most this many items of each kind in one `shell.landed` event.
MAX_EVENT_ITEMS = 200


def landing_event(reports: Sequence[tuple[str, LandingReport]], *, run_id: str, session_id: str,
                  workspace_id: str, clones: Sequence[Mapping[str, Any]], summary: str,
                  request_id: str = "") -> dict[str, Any]:
    """`shell.landed` for the app: what landed (with each change's undo token), what didn't,
    and each conflict with the clone the owner's answer resolves it from."""
    clone_of = {c.get("root"): c.get("clone") for c in clones
                if isinstance(c.get("root"), str) and isinstance(c.get("clone"), str)}
    landed = [{"root": root, "relative": item.relative, "action": item.action,
               "undo_token": item.undo_token} for root, r in reports for item in r.landed]
    refused = [{"root": root, "relative": item.relative, "reason": item.reason}
               for root, r in reports for item in r.refused]
    conflicts = [{"root": root, "relative": item.relative, "clone": clone_of.get(root)}
                 for root, r in reports for item in r.conflicts if clone_of.get(root)]
    return {"run_id": run_id, "session_id": session_id, "request_id": request_id,
            "workspace_id": workspace_id, "summary": summary, "landed": landed[:MAX_EVENT_ITEMS],
            "refused": refused[:MAX_EVENT_ITEMS], "conflicts": conflicts[:MAX_EVENT_ITEMS],
            "more": max(len(landed), len(refused), len(conflicts)) > MAX_EVENT_ITEMS}


def landing_text(reports: Sequence[tuple[str, LandingReport]], *, overflow: bool = False) -> str:
    """What the model reads about a run's landing (paths relative to their folder)."""
    landed = sum(len(r.landed) for _, r in reports)
    refused = [(root, item) for root, r in reports for item in r.refused]
    conflicts = [(root, item) for root, r in reports for item in r.conflicts]
    lines = [f"Changes to your folders: {landed} landed, {len(refused)} not landed, "
             f"{len(conflicts)} conflict{'' if len(conflicts) == 1 else 's'}."]
    stripped = [i.relative for _, r in reports for i in r.landed if i.exec_stripped]
    if stripped:
        lines.append("New files land without execute permission: " + ", ".join(stripped[:MAX_LISTED])
                     + (" …" if len(stripped) > MAX_LISTED else ""))
    if refused:
        lines.append("Not landed:")
        for root, item in refused[:MAX_LISTED]:
            hint = " (needs the owner's approval: propose it with the files tool)" \
                if item.needs_card else ""
            lines.append(f"- {os.path.join(root, item.relative)}: {item.reason}{hint}")
        if len(refused) > MAX_LISTED:
            lines.append(f"- … and {len(refused) - MAX_LISTED} more")
    if conflicts:
        lines.append("Conflicts (the owner changed these during the task; nothing was overwritten "
                     "and your version stays in your workspace; ask the owner which to keep):")
        lines.extend(f"- {os.path.join(root, item.relative)}" for root, item in conflicts[:MAX_LISTED])
        if len(conflicts) > MAX_LISTED:
            lines.append(f"- … and {len(conflicts) - MAX_LISTED} more")
    if overflow:
        lines.append("More than 50,000 entries changed: only the first 50,000 were landed; "
                     "run the rest again in smaller steps.")
    return "\n".join(lines)


def journal_entries(reports: Sequence[tuple[str, LandingReport]], *, step: int,
                    at_ms: int | None = None) -> list[FileOpEntry]:
    """Receipt entries for what landed: a created or replaced file is a `create` (undo moves
    it to the Trash; a replaced file's original is a `trash` entry to put back), a delete a
    `trash` (undo puts it back)."""
    now = at_ms if at_ms is not None else int(time.time() * 1000)
    until = now + UNDO_WINDOW_MS
    out: list[FileOpEntry] = []
    for root, report in reports:
        for item in report.landed:
            path = os.path.join(root, item.relative)
            if item.action in ("created", "replaced", "folder"):
                out.append(FileOpEntry(new_op_id(), 0, "create", path, path, "done", now, step,
                                       direct_action="vm_edit",
                                       undo=UndoSpec("to_trash", path, None, None, until)))
            if item.backup is not None:
                out.append(FileOpEntry(new_op_id(), 0, "trash", path, item.backup, "done", now, step,
                                       cause="overwrite" if item.action == "replaced" else "op",
                                       direct_action="vm_edit",
                                       undo=UndoSpec("put_back", item.backup, path, None, until)))
    return out
