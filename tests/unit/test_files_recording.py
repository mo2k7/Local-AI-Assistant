"""Receipts R1b (docs/backend-plan/03 §6.3.2): the files tool's changes land on the running
task's receipt as host facts. Real files in temporary folders, the real TaskJournal (memory
store). Undo specs come with R3 (`undo` stays None here)."""

from __future__ import annotations

from pathlib import Path
from typing import Any

import pytest

from agent_host.contracts.ports.receipt_retention import FixedReceiptRetention
from agent_host.contracts.types.task_context import bind_task, reset_task
from agent_host.core.services.task_journal import TaskJournal
from tests.unit.test_files_plan_undo import _apply, files, home  # noqa: F401


class _Clock:
    def wall_ms(self) -> int:
        return 1_793_059_200_000

    def monotonic_ms(self) -> int:
        return 1


@pytest.fixture
def task():
    journal = TaskJournal(ipc_bridge=None, clock=_Clock(), audit_logger=None, store=None,
                          retention=FixedReceiptRetention())
    ctx = journal.begin(request_id="req-1", session_id="s-1", client=None, prompt="Tidy",
                        mode="direct", deep_think=False)
    token = bind_task(ctx)
    yield journal, ctx.task_id
    reset_task(token)


def _record(journal: TaskJournal, task_id: str) -> Any:
    return journal._live[task_id].record


def test_plan_ops_are_recorded_with_their_kinds(files, home: Path, task) -> None:  # noqa: F811
    journal, task_id = task
    (home / "inbox/a.txt").write_text("a", encoding="utf-8")
    (home / "inbox/b.txt").write_text("b", encoding="utf-8")
    (home / "inbox/c.txt").write_text("c", encoding="utf-8")
    plan = _apply(files, [
        {"op": "move", "from": str(home / "inbox/a.txt"), "to": str(home / "archive/a.txt")},
        {"op": "copy", "from": str(home / "inbox/b.txt"), "to": str(home / "archive/b.txt")},
        {"op": "delete", "from": str(home / "inbox/c.txt")},
    ])
    record = _record(journal, task_id)
    assert [(op.kind, op.status, op.plan_id, op.plan_index) for op in record.ops] == [
        ("move", "done", plan, 0), ("copy", "done", plan, 1), ("trash", "done", plan, 2)]
    assert record.ops[0].source == str(home / "inbox/a.txt") and record.ops[0].destination == str(home / "archive/a.txt")
    assert record.ops[2].destination and "Trash" in record.ops[2].destination  # where it went
    assert record.counts.planned == 3 and record.problems == ()


def test_an_overwrite_records_the_replaced_item_going_to_the_trash_first(files, home: Path, task) -> None:  # noqa: F811
    journal, task_id = task
    (home / "inbox/report.txt").write_text("new", encoding="utf-8")
    (home / "archive/report.txt").write_text("old", encoding="utf-8")
    _apply(files, [{"op": "move", "from": str(home / "inbox/report.txt"),
                    "to": str(home / "archive/report.txt"), "overwrite_policy": "overwrite"}])
    ops = _record(journal, task_id).ops
    assert [(op.kind, op.cause) for op in ops] == [("trash", "overwrite"), ("move", "op")]
    assert ops[0].source == str(home / "archive/report.txt")


def test_files_changed_since_the_plan_is_a_problem_and_a_failed_call(files, home: Path, task) -> None:  # noqa: F811
    journal, task_id = task
    (home / "inbox/a.txt").write_text("a", encoding="utf-8")
    plan = files[1].execute("files", {"action": "propose", "ops": [
        {"op": "move", "from": str(home / "inbox/a.txt"), "to": str(home / "archive/a.txt")}]})["output"]
    (home / "inbox/a.txt").write_text("the owner changed it", encoding="utf-8")
    digest, _r, paths = files[0].changes.review_with_paths(plan["plan_id"])
    with pytest.raises(ValueError):
        files[0].changes.apply({"plan_id": plan["plan_id"]}, approved_digest=digest)
    record = _record(journal, task_id)
    assert [p.code for p in record.problems] == ["changed_since_plan"] and record.counts.failed_calls == 1
    assert record.ops == ()


def test_a_direct_new_folder_is_an_op_and_something_created(files, home: Path, task) -> None:  # noqa: F811
    journal, task_id = task
    out = files[1].execute("files", {"action": "create_folder", "path": str(home / "inbox/Receipts")})
    assert out["ok"] is True
    record = _record(journal, task_id)
    assert [(op.kind, op.direct_action, op.destination) for op in record.ops] == [
        ("create", "create_folder", str(home / "inbox/Receipts"))]
    assert [(c.kind, c.name, c.location, c.detail) for c in record.created] == [
        ("folder", "Receipts", str(home / "inbox"), "New folder")]
    assert record.created[0].op_id == record.ops[0].op_id and record.counts.planned == 1


def test_a_direct_rename_and_copy_are_recorded(files, home: Path, task) -> None:  # noqa: F811
    journal, task_id = task
    (home / "inbox/a.txt").write_text("a", encoding="utf-8")
    files[1].execute("files", {"action": "rename", "path": str(home / "inbox/a.txt"), "new_name": "b.txt"})
    files[1].execute("files", {"action": "copy", "path": str(home / "inbox/b.txt"), "to": str(home / "archive/b.txt")})
    assert [(op.kind, op.direct_action) for op in _record(journal, task_id).ops] == [
        ("rename", "rename"), ("copy", "copy")]


def test_outside_a_task_nothing_is_recorded_and_nothing_breaks(files, home: Path) -> None:  # noqa: F811
    (home / "inbox/a.txt").write_text("a", encoding="utf-8")
    _apply(files, [{"op": "move", "from": str(home / "inbox/a.txt"), "to": str(home / "archive/a.txt")}])
    assert (home / "archive/a.txt").exists()


def test_a_failed_op_records_its_problem(files, home: Path, task, monkeypatch: pytest.MonkeyPatch) -> None:  # noqa: F811
    """An op the disk refuses: skipped with not_found, its problem first on the receipt."""
    journal, task_id = task
    (home / "inbox/a.txt").write_text("a", encoding="utf-8")

    def vanished(**_: Any) -> None:
        raise FileNotFoundError(2, "Source does not exist")

    monkeypatch.setattr(files[0].changes.engine, "_apply_move_rename", vanished)
    try:
        _apply(files, [{"op": "move", "from": str(home / "inbox/a.txt"), "to": str(home / "archive/a.txt")}])
    except ValueError:
        pass  # the plan reports the failure; the receipt still records it
    record = _record(journal, task_id)
    assert record.counts.planned == 1
    assert [op.status for op in record.ops] == ["skipped"] and record.ops[0].problem == "not_found"
    assert [p.code for p in record.problems] == ["not_found"]
