"""The Inbox (Session 2): every question, approval and finished result from all runs.

Built from Session 1's run events (``RunManagerPort.watch_all``). An approval or question
leaves the Inbox once it is answered (anywhere: the Inbox, the Run board, the chat); a result
stays until the owner dismisses it or it is 30 days old. Stdlib only. Wire:
``docs/skills-inbox-protocol.md`` §2.
"""

from __future__ import annotations

from collections.abc import Mapping
from dataclasses import dataclass, field
from enum import StrEnum
from typing import Any, Final, Literal

MAX_INBOX_ITEMS: Final = 200
KEEP_RESULTS_MS: Final = 30 * 24 * 60 * 60 * 1000
#: Owner decision (2026-10-26): a background run's approval card waits up to 24 hours.
BACKGROUND_APPROVAL_WINDOW_MS: Final = 24 * 60 * 60 * 1000
MAX_TITLE_CHARS: Final = 80


class InboxKind(StrEnum):
    QUESTION = "question"
    APPROVAL = "approval"
    RESULT = "result"


@dataclass(frozen=True)
class InboxItem:
    id: str              # inbox-approval-<approval_id> | inbox-question-<run>-<q> | inbox-result-<run>
    kind: InboxKind
    run_id: str
    workspace_id: str
    title: str           # the first line of the run's task (the owner's own words)
    created_ms: int
    updated_ms: int
    background: bool
    question: Mapping[str, Any] | None = None
    approval: Mapping[str, Any] | None = None
    result: Mapping[str, Any] | None = None

    def to_wire(self) -> dict[str, Any]:
        return {"id": self.id, "kind": self.kind.value, "run_id": self.run_id,
                "workspace_id": self.workspace_id, "title": self.title,
                "created_ms": self.created_ms, "updated_ms": self.updated_ms,
                "background": self.background,
                "question": dict(self.question) if self.question is not None else None,
                "approval": dict(self.approval) if self.approval is not None else None,
                "result": dict(self.result) if self.result is not None else None}

    @classmethod
    def from_wire(cls, value: Mapping[str, Any]) -> InboxItem:
        def mapping(key: str) -> Mapping[str, Any] | None:
            raw = value.get(key)
            if raw is not None and not isinstance(raw, Mapping):
                raise ValueError(f"{key} must be an object or null")
            return dict(raw) if raw is not None else None

        for key in ("id", "run_id", "workspace_id", "title"):
            if not isinstance(value.get(key), str):
                raise ValueError(f"{key} must be a string")
        for key in ("created_ms", "updated_ms"):
            if isinstance(value.get(key), bool) or not isinstance(value.get(key), int):
                raise ValueError(f"{key} must be an integer")
        if not isinstance(value.get("background"), bool):
            raise ValueError("background must be a boolean")
        return cls(id=value["id"], kind=InboxKind(value["kind"]), run_id=value["run_id"],
                   workspace_id=value["workspace_id"], title=value["title"],
                   created_ms=value["created_ms"], updated_ms=value["updated_ms"],
                   background=value["background"], question=mapping("question"),
                   approval=mapping("approval"), result=mapping("result"))


@dataclass(frozen=True)
class InboxChange:
    action: Literal["upsert", "remove"]
    item: InboxItem


@dataclass(frozen=True)
class TrackedRun:
    """A background run: its spec is kept for Run Again until its result leaves the Inbox."""

    run_id: str
    spec: Mapping[str, Any]   # RunSpec.to_wire(), for Run Again
    started_ms: int
    running: bool = True      # False once it ended (kept while its result is in the Inbox)
    quit_by_owner: bool = False  # the owner chose Quit while it ran: never resumes on its own
    auto_resumed: bool = False   # resumed on its own after a restart once: never again
    denied: bool = False         # one of its cards was denied or expired


@dataclass(frozen=True)
class InboxSnapshot:
    items: tuple[InboxItem, ...] = ()
    tracked: tuple[TrackedRun, ...] = field(default_factory=tuple)


__all__ = [
    "BACKGROUND_APPROVAL_WINDOW_MS", "InboxChange", "InboxItem", "InboxKind", "InboxSnapshot",
    "KEEP_RESULTS_MS", "MAX_INBOX_ITEMS", "MAX_TITLE_CHARS", "TrackedRun",
]
