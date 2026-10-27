"""The daily spend store: ``<state>/mission/spend.json`` (Session 3)."""

from __future__ import annotations

import math
from pathlib import Path
from typing import Any, Final

from agent_host.adapters.storage._json_state_file import (
    quarantine_file, read_json_object, write_json_object,
)
from agent_host.contracts.ports.spend import SpendState
from agent_host.contracts.types.errors import AdapterError

_MAX_BYTES: Final = 64 * 1024
_SOURCE: Final = "spend_store"


def _number(body: dict[str, Any], key: str, *, positive: bool) -> float:
    value = body.get(key)
    if isinstance(value, bool) or not isinstance(value, (int, float)) \
            or not math.isfinite(value) or value < 0 or (positive and value == 0):
        raise AdapterError(f"spend store field {key} is invalid", source=_SOURCE)
    return float(value)


class JsonSpendStore:
    def __init__(self, path: Path) -> None:
        self._path = path

    def load(self) -> SpendState | None:
        body = read_json_object(self._path, max_bytes=_MAX_BYTES, source=_SOURCE)
        if body is None:
            return None
        if body.get("version") != 1:
            raise AdapterError("spend store version is unknown", source=_SOURCE)
        day, estimated = body.get("day"), body.get("estimated")
        if not isinstance(day, str) or not isinstance(estimated, bool):
            raise AdapterError("spend store fields are invalid", source=_SOURCE)
        limit = None if body.get("limit_usd") is None else _number(body, "limit_usd",
                                                                    positive=True)
        return SpendState(day, _number(body, "spent_usd", positive=False), estimated, limit)

    def save(self, state: SpendState) -> None:
        write_json_object(self._path, {"version": 1, "day": state.day,
                                       "spent_usd": state.spent_usd,
                                       "estimated": state.estimated,
                                       "limit_usd": state.limit_usd}, source=_SOURCE)

    def quarantine(self) -> None:
        quarantine_file(self._path)
