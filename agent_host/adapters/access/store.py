"""The owner's access mode per workspace, sealed on disk (AES-256-GCM, purpose key
``access``, AAD ``access:v1``).

Document: ``{schema_version: 1, workspaces: {id: {mode, last_non_full_mode, folder}}}``.
Full Access never survives a relaunch: loading returns every Full workspace to its last
mode below Full and saves that at once. A file that is missing, tampered with or malformed
is treated as empty (no workspace has a chosen mode, so today's card-based behaviour
applies everywhere); it can never grant a mode.
"""

from __future__ import annotations

import logging
import threading
from collections.abc import Sequence
from dataclasses import dataclass, replace
from pathlib import Path
from typing import Any

from agent_host.contracts.ports.access import MODE_RANK, default_mode, is_workspace_id
from agent_host.contracts.types.agent_environment import AccessMode
from agent_host.memory.sealed_file import SealedDocument

logger = logging.getLogger(__name__)

AAD = b"access:v1"
SCHEMA_VERSION = 1
MAX_WORKSPACES = 512


@dataclass(frozen=True)
class AccessEntry:
    mode: AccessMode
    last_non_full_mode: AccessMode
    folder: str | None = None


def _mode(value: Any) -> AccessMode | None:
    try:
        return AccessMode(value)
    except ValueError:
        return None


class AccessStateStore:
    MAX_BYTES = 256_000

    def __init__(self, path: Path, key: bytes, *, shared_roots: Sequence[Path] = ()) -> None:
        self._doc = SealedDocument(path, key, AAD, self.MAX_BYTES, source="access_state",
                                   description="access modes file", shared_roots=shared_roots)
        self._lock = threading.Lock()
        self._entries = self._load()
        reset = {ws: replace(e, mode=e.last_non_full_mode)
                 for ws, e in self._entries.items() if e.mode == AccessMode.FULL}
        if reset:  # owner decision: Full Access resets to the last mode on relaunch
            self._entries.update(reset)
            try:
                self._save(self._entries)
            except Exception:  # noqa: BLE001 - the in-memory state is already reset
                logger.warning("access modes: could not save the relaunch reset")

    def _load(self) -> dict[str, AccessEntry]:
        loaded = self._doc.load()
        document = loaded.document
        if document is None:
            if loaded.problem is not None:
                logger.warning("access modes file unusable (%s); no workspace has a mode",
                               loaded.problem)
            return {}
        if document.get("schema_version") != SCHEMA_VERSION or not isinstance(
                document.get("workspaces"), dict):
            logger.warning("access modes file has an unknown shape; no workspace has a mode")
            return {}
        out: dict[str, AccessEntry] = {}
        for ws, raw in list(document["workspaces"].items())[:MAX_WORKSPACES]:
            if not is_workspace_id(ws) or not isinstance(raw, dict):
                continue
            mode, last = _mode(raw.get("mode")), _mode(raw.get("last_non_full_mode"))
            folder = raw.get("folder")
            if mode is None or last is None or last == AccessMode.FULL:
                continue
            if folder is not None and (not isinstance(folder, str) or not folder.startswith("/")):
                continue
            out[ws] = AccessEntry(mode, last, folder)
        return out

    def _save(self, entries: dict[str, AccessEntry]) -> None:
        self._doc.save({"schema_version": SCHEMA_VERSION, "workspaces": {
            ws: {"mode": e.mode.value, "last_non_full_mode": e.last_non_full_mode.value,
                 "folder": e.folder} for ws, e in entries.items()}})

    # AccessModes port -------------------------------------------------------------

    def mode_for(self, workspace_id: str) -> AccessMode | None:
        with self._lock:
            entry = self._entries.get(workspace_id)
        return entry.mode if entry is not None else None

    def folder_for(self, workspace_id: str) -> str | None:
        with self._lock:
            entry = self._entries.get(workspace_id)
        return entry.folder if entry is not None else None

    def read_only_folders(self) -> list[str]:
        with self._lock:
            return sorted({e.folder for e in self._entries.values()
                           if e.mode == AccessMode.READ_ONLY and e.folder is not None})

    # The UI's view --------------------------------------------------------------------

    def view(self, workspace_id: str) -> dict[str, Any]:
        with self._lock:
            entry = self._entries.get(workspace_id)
        mode = entry.mode if entry is not None else default_mode(workspace_id)
        last = entry.last_non_full_mode if entry is not None else default_mode(workspace_id)
        return {"workspace_id": workspace_id, "mode": mode.value,
                "last_non_full_mode": last.value, "enforced": entry is not None,
                "folder": entry.folder if entry is not None else None}

    def views(self) -> list[dict[str, Any]]:
        with self._lock:
            known = sorted(self._entries)
        return [self.view(ws) for ws in sorted({"general", *known})]

    def effective(self, workspace_id: str) -> AccessMode:
        return self.mode_for(workspace_id) or default_mode(workspace_id)

    def is_loosening(self, workspace_id: str, mode: AccessMode) -> bool:
        """Loosening (toward Full) needs the owner's authentication; tightening never does.
        A first choice counts from the default the UI showed."""
        return MODE_RANK[mode] > MODE_RANK[self.effective(workspace_id)]

    def set(self, workspace_id: str, mode: AccessMode, folder: str | None) -> dict[str, Any]:
        """Saves the owner's choice (raises if the file can't be written)."""
        with self._lock:
            previous = self._entries.get(workspace_id)
            if previous is None and len(self._entries) >= MAX_WORKSPACES:
                raise ValueError("too many workspaces")
            current = previous.mode if previous is not None else default_mode(workspace_id)
            last = mode if mode != AccessMode.FULL else (
                current if current != AccessMode.FULL else
                (previous.last_non_full_mode if previous is not None else default_mode(workspace_id)))
            entry = AccessEntry(mode, last, folder if folder is not None
                                else (previous.folder if previous is not None else None))
            updated = {**self._entries, workspace_id: entry}
            self._save(updated)
            self._entries = updated
        return self.view(workspace_id)
