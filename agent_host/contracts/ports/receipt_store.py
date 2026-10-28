from __future__ import annotations

from collections.abc import Sequence
from dataclasses import dataclass
from typing import Literal, Protocol

from agent_host.contracts.types.receipts import ReceiptRecord, TaskSummary

LoadState = Literal["ok", "missing", "damaged", "unsupported"]


@dataclass(frozen=True)
class ReceiptLoad:
    state: LoadState
    record: ReceiptRecord | None = None
    saved: bool = True             # False: a live task whose newest state isn't on disk yet


@dataclass(frozen=True)
class ReceiptIndexLoad:
    state: LoadState
    entries: tuple[TaskSummary, ...] = ()


class ReceiptStore(Protocol):
    """Sealed persistence for receipts. Loads never raise; writes raise AdapterError."""

    def load_index(self) -> ReceiptIndexLoad: ...
    def save_index(self, entries: Sequence[TaskSummary]) -> None: ...
    def load(self, task_id: str) -> ReceiptLoad: ...
    def save(self, record: ReceiptRecord) -> None: ...
    def delete(self, task_id: str) -> None: ...
    def stored_task_ids(self) -> tuple[str, ...]: ...      # file names on disk, validated
    def file_mtime_ms(self, task_id: str) -> int | None: ...
    def delete_all(self) -> int: ...                       # P6 history.delete_all
