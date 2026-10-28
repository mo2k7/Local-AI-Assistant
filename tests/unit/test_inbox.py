"""The Inbox: one list of every question, approval and finished result across runs."""

from __future__ import annotations

from dataclasses import replace

import pytest

from agent_host.contracts.types.inbox import InboxKind, MAX_INBOX_ITEMS
from agent_host.contracts.types.runs import (
    RunEvent, RunEventKind, RunId, RunSnapshot, RunSpec, RunState,
)
from agent_host.core.background.inbox import Inbox

RUN = RunId("run-" + "a" * 32)
OTHER = RunId("run-" + "b" * 32)
DAY_MS = 24 * 60 * 60 * 1000


class _Clock:
    def __init__(self) -> None:
        self.now = 1_000_000

    def wall_ms(self) -> int:
        return self.now

    def monotonic_ms(self) -> int:
        return self.now


def snapshot(run: RunId = RUN, *, task: str = "Compare M4 laptop prices\nmore detail",
             state: RunState = RunState.WORKING, background: bool = True,
             retry_of: RunId | None = None) -> RunSnapshot:
    return RunSnapshot(id=run, spec=RunSpec(task=task, workspace_id="proj", retry_of=retry_of),
                       state=state, step="", started_ms=1, tokens=10, cost_usd=0.25,
                       files_touched=0, approvals_waiting=0, background=background,
                       task_id="task-1")


def event(kind: RunEventKind, payload: dict, run: RunId = RUN, seq: int = 1) -> RunEvent:
    return RunEvent(id=run, seq=seq, kind=kind, payload=payload)


APPROVAL = {"approval_id": "approval-1", "tool": "shell", "title": "Run command",
            "detail": "npm test", "risk": "medium", "requires_owner_auth": False,
            "expires_at_ms": 2_000_000}
QUESTION = {"question_id": "q-1", "text": "Budget reached", "choices": ["Continue", "Stop"]}
FINISHED = {"outcome": "succeeded", "task_id": "task-1", "sentence": "Compared 4 prices."}


@pytest.fixture
def inbox() -> tuple[Inbox, _Clock]:
    clock = _Clock()
    return Inbox(clock=clock), clock


def test_inbox_merges_questions_approvals_results(inbox) -> None:
    box, clock = inbox
    [change] = box.apply(event(RunEventKind.APPROVAL, APPROVAL), snapshot())
    assert change.action == "upsert" and change.item.kind is InboxKind.APPROVAL
    clock.now += 1
    box.apply(event(RunEventKind.QUESTION, QUESTION, run=OTHER), snapshot(OTHER, task="Other"))
    clock.now += 1
    done = snapshot(state=RunState.DONE)
    box.apply(event(RunEventKind.FINISHED, FINISHED, seq=9), done)
    kinds = [item.kind for item in box.items()]
    assert kinds == [InboxKind.RESULT, InboxKind.QUESTION]  # finishing cleared its approval
    result = box.items()[0]
    assert result.id == f"inbox-result-{RUN}" and result.title == "Compare M4 laptop prices"
    assert result.workspace_id == "proj" and result.background is True
    assert result.result == {"outcome": "succeeded", "state": "done", "task_id": "task-1",
                             "sentence": "Compared 4 prices.", "error": None,
                             "retry_of": None, "retried_by": None, "cost_usd": 0.25,
                             "note": None}
    assert list(result.to_wire()) == ["id", "kind", "run_id", "workspace_id", "title",
                                      "created_ms", "updated_ms", "background", "question",
                                      "approval", "result"]
    question = box.items()[1].to_wire()
    assert question["question"] == QUESTION and question["approval"] is None


def test_approval_resolved_elsewhere_closes_item_once(inbox) -> None:
    box, _ = inbox
    box.apply(event(RunEventKind.APPROVAL, APPROVAL), snapshot())
    resolved = event(RunEventKind.APPROVAL_RESOLVED,
                     {"approval_id": "approval-1", "decision": "approved"}, seq=2)
    [change] = box.apply(resolved, snapshot())
    assert change.action == "remove" and change.item.id == "inbox-approval-approval-1"
    assert box.apply(resolved, snapshot()) == []
    # A late copy of the original card doesn't bring it back.
    assert box.apply(event(RunEventKind.APPROVAL, APPROVAL), snapshot()) == []
    assert box.items() == []


def test_question_closes_when_the_run_leaves_needs_you(inbox) -> None:
    box, _ = inbox
    box.apply(event(RunEventKind.QUESTION, QUESTION), snapshot(state=RunState.NEEDS_YOU))
    still = event(RunEventKind.STATE, {"state": "needs_you", "reason": "Budget reached"}, seq=2)
    assert box.apply(still, snapshot(state=RunState.NEEDS_YOU)) == []
    moved = event(RunEventKind.STATE, {"state": "working", "reason": ""}, seq=3)
    [change] = box.apply(moved, snapshot())
    assert change.action == "remove" and box.items() == []


def test_close_and_dismiss_are_idempotent(inbox) -> None:
    box, _ = inbox
    box.apply(event(RunEventKind.QUESTION, QUESTION), snapshot())
    item_id = box.items()[0].id
    assert box.close(item_id) is not None and box.close(item_id) is None
    box.apply(event(RunEventKind.FINISHED, FINISHED), snapshot(state=RunState.DONE))
    result_id = box.items()[0].id
    assert box.dismiss(result_id) is not None and box.dismiss(result_id) is None


def test_failed_result_carries_the_error_and_retry_link(inbox) -> None:
    box, _ = inbox
    failed = {"outcome": "failed", "task_id": "task-2", "error": "Tests failed"}
    box.apply(event(RunEventKind.FINISHED, failed),
              snapshot(state=RunState.FAILED, retry_of=OTHER))
    item = box.items()[0]
    assert item.result["error"] == "Tests failed" and item.result["sentence"] is None
    assert item.result["retry_of"] == OTHER
    [change] = box.set_retried_by(RUN, OTHER)
    assert change.item.result["retried_by"] == OTHER


def test_inbox_caps_and_prunes(inbox) -> None:
    box, clock = inbox
    for index in range(MAX_INBOX_ITEMS + 1):
        run = RunId(f"run-{index:032x}")
        clock.now += 1
        box.apply(event(RunEventKind.FINISHED, FINISHED, run=run),
                  snapshot(run, state=RunState.DONE))
    assert len(box.items()) == MAX_INBOX_ITEMS
    assert f"inbox-result-run-{0:032x}" not in {item.id for item in box.items()}
    clock.now += 1
    box.apply(event(RunEventKind.APPROVAL, APPROVAL), snapshot())
    assert box.items()[0].kind is InboxKind.APPROVAL  # needs-you items are never dropped first
    assert len(box.items()) == MAX_INBOX_ITEMS
    clock.now += 31 * DAY_MS
    removed = box.prune()
    assert {change.item.kind for change in removed} == {InboxKind.RESULT}
    assert [item.kind for item in box.items()] == [InboxKind.APPROVAL]


def test_restore_round_trips_items(inbox) -> None:
    box, clock = inbox
    box.apply(event(RunEventKind.FINISHED, FINISHED), snapshot(state=RunState.DONE))
    saved = box.items()
    fresh = Inbox(clock=clock)
    fresh.restore(saved)
    assert fresh.items() == saved
    assert replace(saved[0], title="x") != saved[0]
