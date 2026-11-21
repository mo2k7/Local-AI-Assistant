"""The owner's access mode per workspace, sealed on disk (AES-256-GCM, purpose key
``access``, AAD ``access:v1``).

Document: ``{schema_version: 2, workspaces: {id: {mode, last_non_full_mode,
folders: [{path, read_only}]}}}``. Schema 1 (one ``folder`` per workspace) loads unchanged,
as that one editable folder, and is saved as schema 2 on the next change. A folder belongs
to one workspace: no two workspaces' folders are the same or nested in each other.
Full Access never survives a relaunch: loading returns every Full workspace to its last
mode below Full and saves that at once. A file that is missing, tampered with or malformed
is treated as empty (no workspace has a chosen mode, so today's card-based behaviour
applies everywhere); it can never grant a mode. A receipt reversal also needs a complete
policy, so unreadable or partially decoded settings disable it.
"""

from __future__ import annotations

import logging
import threading
from collections.abc import Sequence
from dataclasses import dataclass, replace
from pathlib import Path
from typing import Any

from agent_host.contracts.ports.access import (
    GENERAL_WORKSPACE_ID, MAX_WORKSPACE_FOLDERS, MODE_RANK, WorkspaceFolder, default_mode, folder_mode,
    inside_any, is_workspace_id, unbound_mode,
)
from agent_host.contracts.types.agent_environment import AccessMode
from agent_host.memory.sealed_file import SealedDocument

logger = logging.getLogger(__name__)

AAD = b"access:v1"
SCHEMA_VERSION = 2
MAX_WORKSPACES = 512


@dataclass(frozen=True)
class AccessEntry:
    mode: AccessMode
    last_non_full_mode: AccessMode
    folders: tuple[WorkspaceFolder, ...] = ()


class FolderInUse(ValueError):
    """The folder is (or overlaps) one of another workspace's folders."""

    def __init__(self, workspace_id: str) -> None:
        super().__init__(f"that folder is already in workspace {workspace_id}")
        self.workspace_id = workspace_id


def _mode(value: Any) -> AccessMode | None:
    try:
        return AccessMode(value)
    except ValueError:
        return None


def _folders(raw: dict[str, Any], schema: int) -> tuple[WorkspaceFolder, ...] | None:
    """A workspace's folders as stored, or None when they are malformed (the entry is skipped)."""
    if schema == 1:
        folder = raw.get("folder")
        if folder is None:
            return ()
        return (WorkspaceFolder(folder),) if isinstance(folder, str) and folder.startswith("/") else None
    listed = raw.get("folders", [])
    if not isinstance(listed, list) or len(listed) > MAX_WORKSPACE_FOLDERS:
        return None
    out: list[WorkspaceFolder] = []
    for item in listed:
        path = item.get("path") if isinstance(item, dict) else None
        read_only = item.get("read_only") if isinstance(item, dict) else None
        if not isinstance(path, str) or not path.startswith("/") or not isinstance(read_only, bool):
            return None
        out.append(WorkspaceFolder(path, read_only))
    return tuple(out) if len({f.path for f in out}) == len(out) else None


def _overlaps(a: str, b: str) -> bool:
    """The same folder, or one inside the other (compared as APFS compares names)."""
    return inside_any(a, [b]) or inside_any(b, [a])


class AccessStateStore:
    MAX_BYTES = 256_000

    def __init__(self, path: Path, key: bytes, *, shared_roots: Sequence[Path] = ()) -> None:
        self._doc = SealedDocument(path, key, AAD, self.MAX_BYTES, source="access_state",
                                   description="access modes file", shared_roots=shared_roots)
        self._lock = threading.Lock()
        self._entries, self._complete_policy = self._load()
        reset = {ws: replace(e, mode=e.last_non_full_mode)
                 for ws, e in self._entries.items() if e.mode == AccessMode.FULL}
        if reset:  # owner decision: Full Access resets to the last mode on relaunch
            self._entries.update(reset)
            # A relaunch must not rewrite a partial policy as a valid, less restrictive one.
            if self._complete_policy:
                try:
                    self._save(self._entries)
                except Exception:  # noqa: BLE001 - the in-memory state is already reset
                    logger.warning("access modes: could not save the relaunch reset")

    @property
    def receipt_undo_policy_available(self) -> bool:
        """Every workspace's restrictions were readable, or no policy was saved yet."""
        return self._complete_policy

    def _load(self) -> tuple[dict[str, AccessEntry], bool]:
        loaded = self._doc.load()
        document = loaded.document
        if document is None:
            if loaded.problem is not None:
                logger.warning("access modes file unusable (%s); no workspace has a mode",
                               loaded.problem)
            return {}, loaded.state == "missing"
        schema = document.get("schema_version")
        if schema not in (1, SCHEMA_VERSION) or not isinstance(document.get("workspaces"), dict):
            logger.warning("access modes file has an unknown shape; no workspace has a mode")
            return {}, False
        complete = type(schema) is int
        out: dict[str, AccessEntry] = {}
        for ws, raw in list(document["workspaces"].items())[:MAX_WORKSPACES]:
            if not is_workspace_id(ws) or not isinstance(raw, dict):
                continue
            mode, last = _mode(raw.get("mode")), _mode(raw.get("last_non_full_mode"))
            folders = _folders(raw, schema)
            if mode is None or last is None or last == AccessMode.FULL or folders is None:
                continue
            if (schema == SCHEMA_VERSION and "folders" not in raw) or (
                    ws == GENERAL_WORKSPACE_ID and folders):
                complete = False
            out[ws] = AccessEntry(mode, last, () if ws == GENERAL_WORKSPACE_ID else folders)
        return out, complete and len(out) == len(document["workspaces"])

    def _save(self, entries: dict[str, AccessEntry]) -> None:
        self._doc.save({"schema_version": SCHEMA_VERSION, "workspaces": {
            ws: {"mode": e.mode.value, "last_non_full_mode": e.last_non_full_mode.value,
                 "folders": [{"path": f.path, "read_only": f.read_only} for f in e.folders]}
            for ws, e in entries.items()}})

    # AccessModes port -------------------------------------------------------------

    def mode_for(self, workspace_id: str) -> AccessMode | None:
        with self._lock:
            entry = self._entries.get(workspace_id)
            general = self._entries.get(GENERAL_WORKSPACE_ID)
        if entry is not None:
            return entry.mode
        if workspace_id == GENERAL_WORKSPACE_ID:
            return None
        # Never set up: General's choice, never looser than a project's default (the
        # integrator's ruling: an unbound project's run is never looser than General).
        return unbound_mode(general.mode if general is not None else None)

    def configured(self, workspace_id: str) -> bool:
        with self._lock:
            return workspace_id in self._entries

    def folders_for(self, workspace_id: str) -> list[WorkspaceFolder]:
        with self._lock:
            entry = self._entries.get(workspace_id)
        return list(entry.folders) if entry is not None else []

    def folder_for(self, workspace_id: str) -> str | None:
        folders = self.folders_for(workspace_id)
        return folders[0].path if folders else None

    def read_only_folders(self) -> list[str]:
        with self._lock:
            return sorted({f.path for e in self._entries.values() for f in e.folders
                           if folder_mode(e.mode, read_only=f.read_only) == AccessMode.READ_ONLY})

    # The UI's view --------------------------------------------------------------------

    def view(self, workspace_id: str) -> dict[str, Any]:
        with self._lock:
            entry = self._entries.get(workspace_id)
        mode = entry.mode if entry is not None else self._unset_mode(workspace_id)
        last = entry.last_non_full_mode if entry is not None else self._unset_mode(workspace_id)
        folders = [{"path": f.path, "read_only": f.read_only,
                    "mode": folder_mode(mode, read_only=f.read_only).value}
                   for f in (entry.folders if entry is not None else ())]
        return {"workspace_id": workspace_id, "mode": mode.value,
                "last_non_full_mode": last.value, "enforced": entry is not None,
                "folders": folders, "folder": folders[0]["path"] if folders else None}

    def views(self) -> list[dict[str, Any]]:
        with self._lock:
            known = sorted(self._entries)
        return [self.view(ws) for ws in sorted({GENERAL_WORKSPACE_ID, *known})]

    def effective(self, workspace_id: str) -> AccessMode:
        return self.mode_for(workspace_id) or default_mode(workspace_id)

    def _unset_mode(self, workspace_id: str) -> AccessMode:
        """What a workspace without its own entry runs under, as the UI shows it."""
        return self.mode_for(workspace_id) or default_mode(workspace_id)

    def is_loosening(self, workspace_id: str, mode: AccessMode) -> bool:
        """Loosening (toward Full) needs the owner's authentication; tightening never does.
        A first choice counts from the default the UI showed."""
        return MODE_RANK[mode] > MODE_RANK[self.effective(workspace_id)]

    def has_folder(self, workspace_id: str, path: str) -> bool:
        return any(f.path == path for f in self.folders_for(workspace_id))

    def holder_of(self, path: str, *, besides: str | None = None) -> str | None:
        """The workspace (other than `besides`) whose folder is, holds or is inside `path`."""
        with self._lock:
            return self._holder_locked(path, besides)

    def _holder_locked(self, path: str, besides: str | None) -> str | None:
        for ws, entry in sorted(self._entries.items()):
            if ws != besides and any(_overlaps(path, f.path) for f in entry.folders):
                return ws
        return None

    # Changes (each raises if the file can't be written) -------------------------------

    def set(self, workspace_id: str, mode: AccessMode, folder: str | None) -> dict[str, Any]:
        """Saves the owner's mode; `folder` (the UI's older call) is added when absent."""
        with self._lock:
            previous = self._entries.get(workspace_id)
            if previous is None and len(self._entries) >= MAX_WORKSPACES:
                raise ValueError("too many workspaces")
            current = previous.mode if previous is not None else self._unset_mode_locked(workspace_id)
            last = mode if mode != AccessMode.FULL else (
                current if current != AccessMode.FULL else
                (previous.last_non_full_mode if previous is not None else AccessMode.EDIT))
            folders = previous.folders if previous is not None else ()
            if folder is not None and workspace_id != GENERAL_WORKSPACE_ID \
                    and all(f.path != folder for f in folders):
                folders = self._with_folder(workspace_id, folders, WorkspaceFolder(folder))
            self._commit(workspace_id, AccessEntry(mode, last, folders))
        return self.view(workspace_id)

    def add_folder(self, workspace_id: str, path: str, *, read_only: bool = False) -> dict[str, Any]:
        """Adds a folder (a workspace the owner never chose a mode for takes its default)."""
        if workspace_id == GENERAL_WORKSPACE_ID:
            raise ValueError("the general workspace has no folders")
        with self._lock:
            entry = self._entries.get(workspace_id) or self._fresh(workspace_id)
            if any(f.path == path for f in entry.folders):
                raise ValueError("that folder is already in this workspace")
            folders = self._with_folder(workspace_id, entry.folders, WorkspaceFolder(path, read_only))
            self._commit(workspace_id, replace(entry, folders=folders))
        return self.view(workspace_id)

    def _with_folder(self, workspace_id: str, folders: tuple[WorkspaceFolder, ...],
                     folder: WorkspaceFolder) -> tuple[WorkspaceFolder, ...]:
        """`folders` plus `folder` at the end (the first stays the primary), when it overlaps
        no folder of this or any other workspace and the limit allows."""
        holder = self._holder_locked(folder.path, None)
        if holder is not None:
            raise FolderInUse(holder) if holder != workspace_id else ValueError(
                "that folder is, holds or is inside a folder already in this workspace")
        if len(folders) >= MAX_WORKSPACE_FOLDERS:
            raise ValueError(f"a workspace holds at most {MAX_WORKSPACE_FOLDERS} folders")
        return (*folders, folder)

    def remove_folder(self, workspace_id: str, path: str) -> dict[str, Any]:
        with self._lock:
            entry = self._entries.get(workspace_id)
            if entry is None or all(f.path != path for f in entry.folders):
                raise ValueError("that folder isn't in this workspace")
            self._commit(workspace_id, replace(entry, folders=tuple(f for f in entry.folders if f.path != path)))
        return self.view(workspace_id)

    def set_folder(self, workspace_id: str, path: str, *, read_only: bool) -> dict[str, Any]:
        with self._lock:
            entry = self._entries.get(workspace_id)
            if entry is None or all(f.path != path for f in entry.folders):
                raise ValueError("that folder isn't in this workspace")
            folders = tuple(WorkspaceFolder(f.path, read_only) if f.path == path else f for f in entry.folders)
            self._commit(workspace_id, replace(entry, folders=folders))
        return self.view(workspace_id)

    def _fresh(self, workspace_id: str) -> AccessEntry:
        """A first entry keeps the mode the workspace already ran under (never looser)."""
        if len(self._entries) >= MAX_WORKSPACES:
            raise ValueError("too many workspaces")
        mode = self._unset_mode_locked(workspace_id)
        return AccessEntry(mode, mode if mode != AccessMode.FULL else AccessMode.EDIT)

    def _unset_mode_locked(self, workspace_id: str) -> AccessMode:
        """`_unset_mode` with the lock held."""
        general = self._entries.get(GENERAL_WORKSPACE_ID)
        if workspace_id == GENERAL_WORKSPACE_ID:
            return default_mode(workspace_id)
        return unbound_mode(general.mode if general is not None else None) or default_mode(workspace_id)

    def _commit(self, workspace_id: str, entry: AccessEntry) -> None:
        """Saves first: the in-memory state changes only once the file holds it."""
        updated = {**self._entries, workspace_id: entry}
        self._save(updated)
        self._entries = updated
