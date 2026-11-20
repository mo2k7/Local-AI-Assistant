"""The destructive-operation journal tags each event with its task (receipt crash recovery,
docs/backend-plan/03 §6.2.6): inside a task an event carries the task id; outside, it doesn't.
Recovery reads from the position the task started at, never a partial line."""

from __future__ import annotations

import json
from pathlib import Path

from agent_host.contracts.types.task_context import TaskContext, bind_task, reset_task
from agent_host.core.reliability import OperationJournal


def test_events_are_tagged_inside_a_task_and_not_outside(tmp_path: Path) -> None:
    journal = OperationJournal(tmp_path / "ops.jsonl")
    journal.record({"op": "move", "phase": "after_mutation"})
    token = bind_task(TaskContext("task-" + "a" * 32, "req-1", "s-1", "prompt", 0))
    try:
        journal.record({"op": "copy", "phase": "after_mutation"})
        journal.record({"op": "trash", "task_id": "task-" + "b" * 32})  # an explicit id wins
    finally:
        reset_task(token)
    lines = [json.loads(line) for line in (tmp_path / "ops.jsonl").read_text().splitlines()]
    assert "task_id" not in lines[0]
    assert lines[1]["task_id"] == "task-" + "a" * 32 and lines[2]["task_id"] == "task-" + "b" * 32


def test_position_and_read_from_skip_a_partial_line(tmp_path: Path) -> None:
    journal = OperationJournal(tmp_path / "ops.jsonl")
    assert journal.position() == 0  # missing
    journal.record({"op": "first"})
    start = journal.position()
    journal.record({"op": "second"})
    journal.record({"op": "third"})
    assert [e["op"] for e in journal.read_from(start, 1 << 20)] == ["second", "third"]
    assert [e["op"] for e in journal.read_from(start + 3, 1 << 20)] == ["third"]  # mid-line: next whole one
    assert [e["op"] for e in journal.read_from(0, 1 << 20)] == ["first", "second", "third"]
    with (tmp_path / "ops.jsonl").open("a") as stream:
        stream.write("not json\n")
    assert [e["op"] for e in journal.read_from(start, 1 << 20)] == ["second", "third"]  # malformed ignored
    assert list(journal.read_from(0, 10)) == []  # past the byte budget nothing more is read
