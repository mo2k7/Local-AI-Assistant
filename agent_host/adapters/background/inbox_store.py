"""The Inbox and the background runs' specs, in one JSON file in the backend state folder.

Atomic writes (temp file + rename), mode 0600. A file that can't be read is kept aside as
``.corrupt-<time>`` and the Inbox starts empty.
"""

from __future__ import annotations

import json
import logging
import os
import tempfile
import time
from collections.abc import Mapping
from pathlib import Path

from agent_host.contracts.types.inbox import InboxItem, InboxSnapshot, TrackedRun

logger = logging.getLogger(__name__)
_VERSION = 1
_FLAGS = ("quit_by_owner", "auto_resumed", "denied")  # absent in older files: False


def _tracked_from(raw: object) -> TrackedRun:
    if not isinstance(raw, Mapping) or not isinstance(raw.get("run_id"), str) \
            or not isinstance(raw.get("spec"), Mapping) \
            or isinstance(raw.get("started_ms"), bool) or not isinstance(raw.get("started_ms"), int) \
            or not isinstance(raw.get("running", True), bool) \
            or not all(isinstance(raw.get(flag, False), bool) for flag in _FLAGS):
        raise ValueError("bad tracked run")
    return TrackedRun(run_id=raw["run_id"], spec=dict(raw["spec"]), started_ms=raw["started_ms"],
                      running=raw.get("running", True),
                      **{flag: raw.get(flag, False) for flag in _FLAGS})


class JsonInboxStore:
    def __init__(self, path: Path) -> None:
        self._path = path

    def load(self) -> InboxSnapshot:
        try:
            text = self._path.read_text(encoding="utf-8")
        except FileNotFoundError:
            return InboxSnapshot()
        except OSError as exc:
            logger.warning("Inbox unreadable (%s); starting empty", type(exc).__name__)
            return InboxSnapshot()
        try:
            payload = json.loads(text)
            if not isinstance(payload, Mapping) or payload.get("version") != _VERSION:
                raise ValueError("unknown version")
            items = tuple(InboxItem.from_wire(item) for item in payload["items"])
            tracked = tuple(_tracked_from(item) for item in payload.get("tracked", []))
            return InboxSnapshot(items=items, tracked=tracked)
        except (ValueError, KeyError, TypeError):
            aside = self._path.with_name(f"{self._path.name}.corrupt-{int(time.time())}")
            logger.warning("Inbox file is damaged; kept aside as %s", aside.name)
            try:
                os.replace(self._path, aside)
            except OSError:
                pass
            return InboxSnapshot()

    def save(self, snapshot: InboxSnapshot) -> None:
        payload = {"version": _VERSION,
                   "items": [item.to_wire() for item in snapshot.items],
                   "tracked": [{"run_id": t.run_id, "spec": dict(t.spec),
                                "started_ms": t.started_ms, "running": t.running,
                                **{flag: getattr(t, flag) for flag in _FLAGS}}
                               for t in snapshot.tracked]}
        self._path.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
        descriptor, temp = tempfile.mkstemp(dir=self._path.parent, prefix=f".{self._path.name}.")
        try:
            os.fchmod(descriptor, 0o600)
            with os.fdopen(descriptor, "w", encoding="utf-8") as handle:
                json.dump(payload, handle, separators=(",", ":"))
                handle.flush()
                os.fsync(handle.fileno())
            os.replace(temp, self._path)
        except BaseException:
            try:
                os.unlink(temp)
            except OSError:
                pass
            raise
