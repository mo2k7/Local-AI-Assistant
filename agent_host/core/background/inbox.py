"""The Inbox state machine: run events in, Inbox changes out. Pure; event loop only.

- ``approval`` → an approval item; ``approval_resolved`` (answered anywhere) removes it.
- ``question`` → a question item; it is removed when the run leaves ``needs_you``.
- ``finished`` → a result item (and any question or approval of that run left over goes).
Answered items are remembered by id, so a late or repeated event never brings one back.
"""

from __future__ import annotations

from collections.abc import Sequence
from dataclasses import replace
from typing import Any

from agent_host.contracts.ports.clock import Clock
from agent_host.contracts.types.inbox import (
    KEEP_RESULTS_MS, MAX_INBOX_ITEMS, MAX_TITLE_CHARS, InboxChange, InboxItem, InboxKind,
)
from agent_host.contracts.types.runs import RunEvent, RunEventKind, RunSnapshot

_MAX_CLOSED_IDS = 2000


def run_title(snapshot: RunSnapshot | None) -> str:
    if snapshot is None:
        return "Agent task"
    first = snapshot.spec.task.strip().splitlines()[0].strip() if snapshot.spec.task.strip() \
        else "Agent task"
    return first if len(first) <= MAX_TITLE_CHARS else first[: MAX_TITLE_CHARS - 1] + "…"


def running_entry(snapshot: RunSnapshot) -> dict[str, Any]:
    """A running background task in ``inbox.list`` (its spend and caps; protocol §2.3)."""
    return {"run_id": snapshot.id, "title": run_title(snapshot), "state": snapshot.state.value,
            "started_ms": snapshot.started_ms, "cost_usd": snapshot.cost_usd,
            "budget": snapshot.spec.budget.to_wire()}


class Inbox:
    def __init__(self, *, clock: Clock, max_items: int = MAX_INBOX_ITEMS,
                 keep_results_ms: int = KEEP_RESULTS_MS) -> None:
        self._clock = clock
        self._max, self._keep = max_items, keep_results_ms
        self._items: dict[str, InboxItem] = {}
        self._closed: dict[str, None] = {}  # insertion-ordered set

    # ---- reading ----------------------------------------------------------------------

    def items(self) -> list[InboxItem]:
        """Newest first."""
        return sorted(self._items.values(), key=lambda item: item.created_ms, reverse=True)

    def get(self, item_id: str) -> InboxItem | None:
        return self._items.get(item_id)

    def restore(self, items: Sequence[InboxItem]) -> None:
        self._items = {item.id: item for item in items}

    # ---- run events -------------------------------------------------------------------

    def apply(self, event: RunEvent, snapshot: RunSnapshot | None) -> list[InboxChange]:
        payload = dict(event.payload)
        if event.kind is RunEventKind.APPROVAL:
            item_id = f"inbox-approval-{payload['approval_id']}"
            return self._open(item_id, InboxKind.APPROVAL, event, snapshot, approval=payload)
        if event.kind is RunEventKind.APPROVAL_RESOLVED:
            return self._remove(f"inbox-approval-{payload['approval_id']}")
        if event.kind is RunEventKind.QUESTION:
            item_id = f"inbox-question-{event.id}-{payload['question_id']}"
            question = {key: payload[key] for key in ("question_id", "text", "choices")}
            return self._open(item_id, InboxKind.QUESTION, event, snapshot, question=question)
        if event.kind is RunEventKind.STATE and payload.get("state") != "needs_you":
            return self._remove_run(event.id, InboxKind.QUESTION)
        if event.kind is RunEventKind.FINISHED:
            changes = self._remove_run(event.id, InboxKind.QUESTION)
            changes += self._remove_run(event.id, InboxKind.APPROVAL)
            result = {
                "outcome": payload.get("outcome"),
                "state": snapshot.state.value if snapshot is not None else None,
                "task_id": payload.get("task_id"),
                "sentence": payload.get("sentence"),
                "error": payload.get("error"),
                "retry_of": snapshot.spec.retry_of if snapshot is not None else None,
                "retried_by": None,
                "cost_usd": round(snapshot.cost_usd, 6) if snapshot is not None else None,
                "note": None,  # "Resumed after the agent restarted." (BackgroundService)
            }
            item_id = f"inbox-result-{event.id}"
            self._closed.pop(item_id, None)  # a resumed run may finish again
            self._items.pop(item_id, None)
            return changes + self._open(item_id, InboxKind.RESULT, event, snapshot,
                                        result=result)
        return []

    def _open(self, item_id: str, kind: InboxKind, event: RunEvent,
              snapshot: RunSnapshot | None, **body: Any) -> list[InboxChange]:
        if item_id in self._closed:
            return []
        now = self._clock.wall_ms()
        existing = self._items.get(item_id)
        item = InboxItem(
            id=item_id, kind=kind, run_id=event.id,
            workspace_id=snapshot.spec.workspace_id if snapshot is not None else "default",
            title=run_title(snapshot) if snapshot is not None else (
                existing.title if existing else "Agent task"),
            created_ms=existing.created_ms if existing else now, updated_ms=now,
            background=snapshot.background if snapshot is not None else bool(
                existing and existing.background),
            **body,
        )
        self._items[item_id] = item
        return [InboxChange("upsert", item)] + self._enforce_cap()

    def _remove(self, item_id: str) -> list[InboxChange]:
        self._remember_closed(item_id)
        item = self._items.pop(item_id, None)
        return [InboxChange("remove", item)] if item is not None else []

    def _remove_run(self, run_id: str, kind: InboxKind) -> list[InboxChange]:
        changes: list[InboxChange] = []
        for item in [i for i in self._items.values() if i.run_id == run_id and i.kind is kind]:
            changes += self._remove(item.id)
        return changes

    def _remember_closed(self, item_id: str) -> None:
        self._closed[item_id] = None
        while len(self._closed) > _MAX_CLOSED_IDS:
            self._closed.pop(next(iter(self._closed)))

    # ---- the owner's actions ----------------------------------------------------------

    def close(self, item_id: str) -> InboxChange | None:
        changes = self._remove(item_id)
        return changes[0] if changes else None

    def dismiss(self, item_id: str) -> InboxChange | None:
        return self.close(item_id)

    def set_retried_by(self, run_id: str, retry_id: str) -> list[InboxChange]:
        return self.update_result(run_id, retried_by=retry_id)

    def update_result(self, run_id: str, **fields: Any) -> list[InboxChange]:
        item = self._items.get(f"inbox-result-{run_id}")
        if item is None or item.result is None:
            return []
        updated = replace(item, result={**item.result, **fields},
                          updated_ms=self._clock.wall_ms())
        self._items[item.id] = updated
        return [InboxChange("upsert", updated)]

    def add(self, item: InboxItem) -> list[InboxChange]:
        """Insert an item the service built itself (a run stopped by a quit)."""
        self._closed.pop(item.id, None)
        self._items[item.id] = item
        return [InboxChange("upsert", item)] + self._enforce_cap()

    # ---- limits -----------------------------------------------------------------------

    def prune(self) -> list[InboxChange]:
        cutoff = self._clock.wall_ms() - self._keep
        old = [item.id for item in self._items.values()
               if item.kind is InboxKind.RESULT and item.updated_ms < cutoff]
        changes: list[InboxChange] = []
        for item_id in old:
            changes += self._remove(item_id)
        return changes + self._enforce_cap()

    def _enforce_cap(self) -> list[InboxChange]:
        changes: list[InboxChange] = []
        while len(self._items) > self._max:
            oldest = sorted(self._items.values(),
                            key=lambda i: (i.kind is not InboxKind.RESULT, i.created_ms))[0]
            changes += self._remove(oldest.id)
        return changes
