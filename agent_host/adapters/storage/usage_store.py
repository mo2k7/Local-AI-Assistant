"""The usage ledger's store: ``<state>/usage/usage.json`` (Session 6). Counts only.

Layout (version 1): ``{"version": 1, "days": [{"day", "by_model", "by_chat"}], "chats": {}}``
where every leaf is a ``UsageTotals`` wire object. Private and atomic, like the spend store.
"""

from __future__ import annotations

import re
from pathlib import Path
from typing import Any, Final

from agent_host.adapters.storage._json_state_file import (
    quarantine_file, read_json_object, write_json_object,
)
from agent_host.contracts.types.errors import AdapterError
from agent_host.contracts.types.usage_ledger import UsageDay, UsageLedgerState, UsageTotals

_MAX_BYTES: Final = 8 * 1024 * 1024
_SOURCE: Final = "usage_store"
_DAY = re.compile(r"^\d{4}-\d{2}-\d{2}$")


def _table(value: object) -> dict[str, UsageTotals]:
    if not isinstance(value, dict) or not all(isinstance(key, str) for key in value):
        raise ValueError("usage table must map names to totals")
    return {key: UsageTotals.from_wire(totals) for key, totals in value.items()}


class JsonUsageStore:
    def __init__(self, path: Path) -> None:
        self._path = path

    def load(self) -> UsageLedgerState | None:
        body = read_json_object(self._path, max_bytes=_MAX_BYTES, source=_SOURCE)
        if body is None:
            return None
        if body.get("version") != 1:
            raise AdapterError("usage store version is unknown", source=_SOURCE)
        try:
            days = []
            for item in body.get("days", []):
                if not isinstance(item, dict) or not _DAY.match(str(item.get("day", ""))):
                    raise ValueError("usage day is invalid")
                days.append(UsageDay(item["day"], _table(item.get("by_model", {})),
                                     _table(item.get("by_chat", {})),
                                     UsageTotals.from_wire(item.get("speculative", {}))))
            chats = _table(body.get("chats", {}))
        except (ValueError, TypeError, KeyError) as exc:
            raise AdapterError("usage store fields are invalid", source=_SOURCE, cause=exc) from exc
        return UsageLedgerState(days=tuple(days), chats=chats)

    def save(self, state: UsageLedgerState) -> None:
        def wire(table: Any) -> dict[str, Any]:
            return {key: totals.to_wire() for key, totals in table.items()}

        write_json_object(self._path, {
            "version": 1,
            "days": [{"day": day.day, "by_model": wire(day.by_model), "by_chat": wire(day.by_chat),
                      "speculative": day.speculative.to_wire()}
                     for day in state.days],
            "chats": wire(state.chats),
        }, source=_SOURCE)

    def quarantine(self) -> None:
        quarantine_file(self._path)
