"""The caps for a chat's agents: ``<state>/mission/helper_caps.json`` (Session 3)."""

from __future__ import annotations

import math
from pathlib import Path
from typing import Any, Final

from agent_host.adapters.storage._json_state_file import (
    quarantine_file, read_json_object, write_json_object,
)
from agent_host.contracts.types.errors import AdapterError
from agent_host.contracts.types.mission import HelperCaps

_MAX_BYTES: Final = 16 * 1024
_SOURCE: Final = "helper_caps_store"


def _cap(body: dict[str, Any], key: str) -> float | None:
    value = body.get(key)
    if value is None:
        return None
    if isinstance(value, bool) or not isinstance(value, (int, float)) \
            or not math.isfinite(value) or value < 0:           # 0 is valid: agents off
        raise AdapterError(f"helper caps field {key} is invalid", source=_SOURCE)
    return float(value)


class JsonHelperCapsStore:
    def __init__(self, path: Path) -> None:
        self._path = path

    def load(self) -> HelperCaps | None:
        body = read_json_object(self._path, max_bytes=_MAX_BYTES, source=_SOURCE)
        if body is None:
            return None
        if body.get("version") != 1:
            raise AdapterError("helper caps version is unknown", source=_SOURCE)
        return HelperCaps(_cap(body, "per_helper_usd"), _cap(body, "per_request_usd"))

    def save(self, caps: HelperCaps) -> None:
        write_json_object(self._path, {"version": 1, "per_helper_usd": caps.per_helper_usd,
                                       "per_request_usd": caps.per_request_usd}, source=_SOURCE)

    def quarantine(self) -> None:
        quarantine_file(self._path)
