"""A-18: durable acknowledgement metadata, never an IPC payload replay store."""

from __future__ import annotations

import math
import re
from dataclasses import dataclass
from typing import Protocol


@dataclass(frozen=True)
class OutboxEntry:
    message_id: str
    request_id: str
    message_type: str
    sequence: int
    created_at: float
    attempts: int = 0

    def __post_init__(self) -> None:
        for identifier in (self.message_id, self.request_id):
            if (not isinstance(identifier, str)
                    or not re.fullmatch(r"[A-Za-z0-9_.:-]{1,256}", identifier)):
                raise ValueError("Outbox identifiers must be bounded opaque IDs")
        if (not isinstance(self.message_type, str)
                or self.message_type not in {"result", "error", "tool_call", "status", "system"}):
            raise ValueError("Invalid critical message type")
        for value, minimum in ((self.sequence, 1), (self.attempts, 0)):
            if isinstance(value, bool) or not isinstance(value, int) or value < minimum:
                raise ValueError("Invalid outbox counter")
        if (isinstance(self.created_at, bool) or not isinstance(self.created_at, (int, float))
                or not math.isfinite(self.created_at) or self.created_at < 0):
            raise ValueError("Invalid outbox timestamp")


class OutboxJournal(Protocol):
    """Single-owner bounded snapshots. Failure raises AdapterError.

    Loading migrates legacy content-bearing records to metadata only. A save
    failure after replacement may leave the complete new snapshot on disk.
    """

    def load(self) -> tuple[OutboxEntry, ...]: ...

    def save(self, entries: tuple[OutboxEntry, ...]) -> None: ...
