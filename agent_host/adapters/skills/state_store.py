"""The owner's skill settings and usage, kept in one JSON file in the backend state folder.

The state folder (``~/.local/share/ai-agent`` by default) is on the always-blocked list, so the
agent can't edit approvals or toggles. Writes are atomic (temp file + rename) with mode 0600. A
file that can't be read is kept aside as ``.corrupt-<time>`` and the state starts empty, which
is the safe default: global skills on, project skills back to "needs review".
"""

from __future__ import annotations

import json
import logging
import os
import tempfile
import time
from collections.abc import Mapping
from pathlib import Path
from typing import Any

from agent_host.contracts.types.skills import SkillState

logger = logging.getLogger(__name__)
_VERSION = 1


def _optional(value: object, kind: type | tuple[type, ...]) -> Any:
    if value is None:
        return None
    if isinstance(value, bool) and kind is not bool:
        raise ValueError("bad type")
    if not isinstance(value, kind):
        raise ValueError("bad type")
    return value


def _state_from(raw: object) -> SkillState:
    if not isinstance(raw, Mapping):
        raise ValueError("bad state")
    workspaces = raw.get("workspaces", {})
    if not isinstance(workspaces, Mapping) or not all(
            isinstance(k, str) and isinstance(v, bool) for k, v in workspaces.items()):
        raise ValueError("bad workspaces")
    uses = raw.get("uses", 0)
    if isinstance(uses, bool) or not isinstance(uses, int) or uses < 0:
        raise ValueError("bad uses")
    return SkillState(
        enabled=_optional(raw.get("enabled"), bool),
        workspaces=dict(workspaces),
        approved_hash=_optional(raw.get("approved_hash"), str),
        denied_hash=_optional(raw.get("denied_hash"), str),
        uses=uses,
        last_used_ms=_optional(raw.get("last_used_ms"), int),
        source=_optional(raw.get("source"), str),
    )


class JsonSkillStateStore:
    def __init__(self, path: Path) -> None:
        self._path = path

    def load(self) -> dict[str, SkillState]:
        try:
            text = self._path.read_text(encoding="utf-8")
        except FileNotFoundError:
            return {}
        except OSError as exc:
            logger.warning("Skill state unreadable (%s); starting empty", type(exc).__name__)
            return {}
        try:
            payload = json.loads(text)
            if not isinstance(payload, Mapping) or payload.get("version") != _VERSION:
                raise ValueError("unknown version")
            skills = payload["skills"]
            if not isinstance(skills, Mapping):
                raise ValueError("bad skills")
            return {str(key): _state_from(value) for key, value in skills.items()}
        except (ValueError, KeyError, TypeError):
            aside = self._path.with_name(f"{self._path.name}.corrupt-{int(time.time())}")
            logger.warning("Skill state is damaged; kept aside as %s", aside.name)
            try:
                os.replace(self._path, aside)
            except OSError:
                pass
            return {}

    def save(self, states: Mapping[str, SkillState]) -> None:
        payload = {"version": _VERSION, "skills": {
            key: {"enabled": s.enabled, "workspaces": dict(s.workspaces),
                  "approved_hash": s.approved_hash, "denied_hash": s.denied_hash,
                  "uses": s.uses, "last_used_ms": s.last_used_ms, "source": s.source}
            for key, s in sorted(states.items())}}
        self._path.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
        descriptor, temp = tempfile.mkstemp(dir=self._path.parent, prefix=f".{self._path.name}.")
        try:
            os.fchmod(descriptor, 0o600)
            with os.fdopen(descriptor, "w", encoding="utf-8") as handle:
                json.dump(payload, handle, indent=1, sort_keys=True)
                handle.flush()
                os.fsync(handle.fileno())
            os.replace(temp, self._path)
        except BaseException:
            try:
                os.unlink(temp)
            except OSError:
                pass
            raise
