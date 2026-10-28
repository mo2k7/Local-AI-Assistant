"""The run index: ``<state>/mission/runs.json`` (Session 3, item 1).

Each ended run's ids, enums and numbers (``ArchivedRun``), never its task, answer or steps,
newest last and at most 2,000. An unreadable file is moved aside and the index starts empty:
a report then says the run is no longer kept, nothing worse.
"""

from __future__ import annotations

import logging
import math
import threading
from collections import OrderedDict
from pathlib import Path
from typing import Any, Final

from agent_host.adapters.storage._json_state_file import (
    quarantine_file, read_json_object, write_json_object,
)
from agent_host.contracts.types.errors import AdapterError
from agent_host.contracts.types.mission import ArchivedRun
from agent_host.contracts.types.runs import RunId, RunState, is_run_id

MAX_ENTRIES: Final = 2_000
_MAX_BYTES: Final = 4 * 1024 * 1024
_MAX_ID_CHARS: Final = 200
_SOURCE: Final = "run_archive_store"
_log = logging.getLogger(__name__)


def _bad(field: str) -> AdapterError:
    return AdapterError(f"run index field {field} is invalid", source=_SOURCE)


def _count(entry: dict[str, Any], key: str) -> int:
    value = entry.get(key)
    if isinstance(value, bool) or not isinstance(value, int) or value < 0:
        raise _bad(key)
    return value


def _id(entry: dict[str, Any], key: str, *, run: bool = False) -> Any:
    value = entry.get(key)
    if value is None and key != "run_id" and key != "workspace_id":
        return None
    if not isinstance(value, str) or not value or len(value) > _MAX_ID_CHARS \
            or (run and not is_run_id(value)):
        raise _bad(key)
    return RunId(value) if run else value


def _parse(entry: object) -> ArchivedRun:
    if not isinstance(entry, dict):
        raise _bad("entry")
    try:
        state = RunState(str(entry.get("state")))
    except ValueError:
        raise _bad("state") from None
    cost = entry.get("cost_usd")
    if isinstance(cost, bool) or not isinstance(cost, (int, float)) or not math.isfinite(cost) \
            or cost < 0:
        raise _bad("cost_usd")
    ended = entry.get("ended_ms")
    if ended is not None:
        ended = _count(entry, "ended_ms")
    if not isinstance(entry.get("cut_short"), bool):
        raise _bad("cut_short")
    if not isinstance(entry.get("interrupted", False), bool):
        raise _bad("interrupted")
    return ArchivedRun(
        run_id=_id(entry, "run_id", run=True), session_id=_id(entry, "session_id"),
        state=state, started_ms=_count(entry, "started_ms"), ended_ms=ended,
        tokens=_count(entry, "tokens"), cost_usd=float(cost),
        files_touched=_count(entry, "files_touched"), approvals=_count(entry, "approvals"),
        approvals_denied=_count(entry, "approvals_denied"), model=_id(entry, "model"),
        workspace_id=_id(entry, "workspace_id"), parent=_id(entry, "parent", run=True),
        lead_session=_id(entry, "lead_session"), task_id=_id(entry, "task_id"),
        cut_short=entry["cut_short"], interrupted=entry.get("interrupted", False))


class JsonRunArchive:
    def __init__(self, path: Path, *, max_entries: int = MAX_ENTRIES) -> None:
        self._path, self.max_entries = path, max_entries
        self._runs: OrderedDict[RunId, ArchivedRun] = OrderedDict()
        self._lock = threading.Lock()

    def load(self) -> None:
        try:
            body = read_json_object(self._path, max_bytes=_MAX_BYTES, source=_SOURCE)
            runs: list[ArchivedRun] = []
            if body is not None:
                if body.get("version") != 1 or not isinstance(body.get("runs"), list):
                    raise AdapterError("run index version is unknown", source=_SOURCE)
                runs = [_parse(entry) for entry in body["runs"]]
        except AdapterError:
            _log.warning("run index unreadable; starting it again")
            quarantine_file(self._path)
            runs = []
        with self._lock:
            self._runs = OrderedDict((run.run_id, run) for run in runs[-self.max_entries:])

    def all(self) -> tuple[ArchivedRun, ...]:
        with self._lock:
            return tuple(self._runs.values())

    def get(self, run_id: RunId) -> ArchivedRun | None:
        with self._lock:
            return self._runs.get(run_id)

    def children_of(self, run_id: RunId) -> tuple[ArchivedRun, ...]:
        with self._lock:
            children = [run for run in self._runs.values() if run.parent == run_id]
        return tuple(sorted(children, key=lambda run: (run.started_ms, run.run_id)))

    def record(self, run: ArchivedRun) -> None:
        """Keep one ended run (replacing an earlier record of it), then save. Raises
        ``AdapterError``; the run stays in memory either way."""
        with self._lock:
            self._runs.pop(run.run_id, None)
            self._runs[run.run_id] = run
            while len(self._runs) > self.max_entries:
                self._runs.popitem(last=False)
            body = {"version": 1, "runs": [entry.to_record() for entry in self._runs.values()]}
            write_json_object(self._path, body, source=_SOURCE)
