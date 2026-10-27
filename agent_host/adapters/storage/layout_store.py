"""The last layout per workspace: ``<state>/mission/layouts.json`` (Session 3).

Held in memory once loaded; every ``remember`` rewrites the small file atomically. At most
``MAX_WORKSPACES`` entries, least recently used dropped first. An unreadable file is moved
aside and memory starts empty.
"""

from __future__ import annotations

import logging
import re
import threading
import time
from collections.abc import Callable
from pathlib import Path
from typing import Any, Final

from agent_host.adapters.storage._json_state_file import (
    quarantine_file, read_json_object, write_json_object,
)
from agent_host.contracts.types.errors import AdapterError
from agent_host.contracts.types.workspace_layout import LayoutIntent

MAX_WORKSPACES: Final = 500
_MAX_BYTES: Final = 256 * 1024
_SOURCE: Final = "layout_store"
_WORKSPACE_ID: Final = re.compile(r"^[A-Za-z0-9][A-Za-z0-9._-]{0,63}$")
_log = logging.getLogger(__name__)


class JsonLayoutStore:
    def __init__(self, path: Path, *,
                 now_ms: Callable[[], int] = lambda: time.time_ns() // 1_000_000) -> None:
        self._path, self._now_ms = path, now_ms
        self._lock = threading.Lock()
        self._known: dict[str, tuple[LayoutIntent, int]] = {}

    def load(self) -> None:
        try:
            body = read_json_object(self._path, max_bytes=_MAX_BYTES, source=_SOURCE)
            known = {} if body is None else _parse(body)
        except AdapterError:
            _log.warning("layout memory unreadable; starting empty")
            quarantine_file(self._path)
            known = {}
        with self._lock:
            self._known = known

    def recall(self, workspace_id: str) -> LayoutIntent | None:
        with self._lock:
            found = self._known.get(workspace_id)
        return None if found is None else found[0]

    def remember(self, workspace_id: str, intent: LayoutIntent) -> None:
        if not isinstance(workspace_id, str) or not _WORKSPACE_ID.fullmatch(workspace_id):
            return
        with self._lock:
            self._known[workspace_id] = (intent, self._now_ms())
            if len(self._known) > MAX_WORKSPACES:
                newest = sorted(self._known.items(), key=lambda item: item[1][1])
                self._known = dict(newest[-MAX_WORKSPACES:])
            body = {"version": 1, "workspaces": {
                ws: {"intent": item.value, "at_ms": at} for ws, (item, at) in self._known.items()}}
        try:
            write_json_object(self._path, body, source=_SOURCE)
        except AdapterError:
            _log.warning("layout memory write failed; kept in memory")


def _parse(body: dict[str, Any]) -> dict[str, tuple[LayoutIntent, int]]:
    workspaces = body.get("workspaces")
    if body.get("version") != 1 or not isinstance(workspaces, dict):
        raise AdapterError("layout memory shape is invalid", source=_SOURCE)
    known: dict[str, tuple[LayoutIntent, int]] = {}
    for workspace_id, item in workspaces.items():
        at_ms = item.get("at_ms") if isinstance(item, dict) else None
        if not _WORKSPACE_ID.fullmatch(workspace_id) or not isinstance(item, dict) \
                or isinstance(at_ms, bool) or not isinstance(at_ms, int) or at_ms < 0:
            raise AdapterError("layout memory entry is invalid", source=_SOURCE)
        try:
            known[workspace_id] = (LayoutIntent(str(item.get("intent"))), at_ms)
        except ValueError:
            raise AdapterError("layout memory intent is invalid", source=_SOURCE) from None
    return known
