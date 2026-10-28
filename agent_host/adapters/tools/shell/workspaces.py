"""Per-run workspaces for VM edit runs (agent environment, clone-and-land).

For each workspace (one per task) and granted folder, the backend keeps the baseline every
landing checks conflicts against. The first edit run takes it with ``snapshot`` BEFORE the
app clones the folder, so an owner edit in between can only show up as a conflict, never be
overwritten. Before each later run, the folder is compared with the baseline again: what the
owner changed (and the agent hasn't conflicted on) is sent to the app to refresh into the
clone, so the agent works on current files. After the run, ``land`` passes what the app saw
change in the clone through the lander and moves the baseline forward.
"""

from __future__ import annotations

import os
import threading
import time
from collections import OrderedDict
from collections.abc import Mapping, Sequence
from dataclasses import dataclass, field
from pathlib import Path
from typing import Any

from agent_host.adapters.tools.shell.lander import (
    Change, Fingerprint, Lander, LandingError, LandingReport, Refused, fingerprint_of, snapshot,
)
from agent_host.contracts.types.receipts import (
    UNDO_WINDOW_MS, FileOpEntry, UndoSpec, new_op_id,
)

MAX_REFRESH_PATHS = 10_000
MAX_LISTED = 20


@dataclass
class _RootState:
    baseline: dict[str, Fingerprint]
    conflicts: set[str] = field(default_factory=set)


class WorkspaceRegistry:
    def __init__(self, *, lander: Lander, max_workspaces: int = 16) -> None:
        self.lander = lander
        self._states: OrderedDict[str, dict[str, _RootState]] = OrderedDict()
        self._max = max_workspaces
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
                self._states.popitem(last=False)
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
             changes: Sequence[Mapping[str, Any]], task_id: str,
             request_id: str = "") -> list[tuple[str, LandingReport]]:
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
                                          request_id=request_id)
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
