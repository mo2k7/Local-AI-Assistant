"""Receipts on the wire (R2, backend-plan 03 §7.2–§7.5): host facts only, from the sealed
record. Problem titles and texts are host templates; op notes are host text; names are
sanitised data. Undo availability comes from the host."""

from __future__ import annotations

from dataclasses import replace
from typing import get_args

import pytest

from agent_host.contracts.ports.file_undo import UndoCheck
from agent_host.contracts.types.receipts import (
    ApprovalEntry, CommandEntry, CreatedEntry, FileOpEntry, ProblemCode, ProblemEntry,
    ReceiptRecord, TaskCounts, UndoFingerprint, UndoRefusal, UndoSpec,
)
from agent_host.core.services.receipt_rules import summary
from agent_host.core.services.receipt_wire import (
    PROBLEM_TEMPLATES, problem_wire, receipt_wire, summary_wire,
)

T0 = 1_792_746_000_000
TASK = "task-6f1c2a9e4b7d4e0f8a1b2c3d4e5f6a7b"
RECEIPT_KEYS = {
    "schema", "task_id", "parent_task_id", "plan_ids", "session_id", "request_id", "origin",
    "title", "mode", "deep_think", "state", "outcome", "ending", "started_at_ms", "ended_at_ms",
    "undone_at_ms", "stopped_at_step", "counts", "problems", "operations", "operations_dropped",
    "commands", "commands_dropped", "approvals", "approvals_dropped", "created",
    "created_dropped", "saved", "undo_checked_at_ms",
}
COUNT_KEYS = {
    "planned", "performed", "moved", "renamed", "copied", "trashed", "created", "skipped",
    "locked", "kept", "folders", "undone", "undo_eligible", "commands", "commands_failed",
    "approvals", "approvals_denied", "notes_created", "problems", "failed_calls",
}


def _record(**changes) -> ReceiptRecord:
    base = ReceiptRecord(
        schema_version=1, task_id=TASK, origin="prompt", parent_task_id=None,
        plan_ids=("plan-4f2a9c1b7e3d",), request_id="request-1", session_id="session-1",
        title="Tidy Downloads", mode="direct", deep_think=False, state="finished",
        ending="completed", terminal_error=None, started_at_ms=T0, ended_at_ms=T0 + 134_000,
        undone_at_ms=None, stopped_at_step=None, oplog_offset=None, last_write_ms=T0 + 134_000,
        ops=(), ops_dropped=0, undo_records=0, commands=(), commands_dropped=0, approvals=(),
        approvals_dropped=0, created=(), created_dropped=0, problems=(), counts=TaskCounts(),
        usage=None)
    return replace(base, **changes)


def _op(seq: int, status: str, *, problem=None, cause="op", kind="move") -> FileOpEntry:
    return FileOpEntry(op_id=f"op-{seq:032x}", seq=seq, kind=kind, source=f"/Users/o/in/{seq}.pdf",
                       destination=f"/Users/o/out/{seq}.pdf", status=status, at_ms=T0 + seq,
                       step=2, cause=cause, plan_id="plan-4f2a9c1b7e3d", plan_index=seq - 1,
                       problem=problem)


def test_a_finished_receipt_has_every_wire_field_and_no_undo_yet():
    wire = receipt_wire(_record(counts=TaskCounts(planned=1, performed=1, moved=1)),
                        now_ms=T0 + 200_000, saved=True)
    assert set(wire) == RECEIPT_KEYS  # usage is absent when it wasn't recorded
    assert wire["schema"] == 1 and wire["task_id"] == TASK and wire["plan_ids"] == ["plan-4f2a9c1b7e3d"]
    assert (wire["state"], wire["outcome"], wire["ending"]) == ("finished", "succeeded", "completed")
    assert set(wire["counts"]) == COUNT_KEYS and wire["counts"]["moved"] == 1
    assert wire["counts"]["undo_eligible"] == 0  # nothing offers undo before files.undo
    assert wire["saved"] is True and wire["undo_checked_at_ms"] is None


def test_usage_is_sent_only_when_it_was_recorded():
    usage = {"input_tokens": 1200, "output_tokens": 80}
    wire = receipt_wire(_record(usage=usage), now_ms=T0, saved=False)
    assert wire["usage"] == usage and wire["saved"] is False


def test_a_running_task_has_no_outcome():
    wire = receipt_wire(_record(state="running", ending="running", ended_at_ms=None), now_ms=T0, saved=False)
    assert wire["outcome"] is None and wire["ended_at_ms"] is None


@pytest.mark.parametrize("status,problem,cause,note", [
    ("done", None, "op", None),
    ("skipped", "not_found", "op", "Skipped: it wasn't there"),
    ("locked", "permission", "op", "Skipped: macOS didn't allow it"),
    ("kept", "conflict", "op", "Kept: the destination already had one"),
    ("skipped", "trash_failed", "op", "Skipped: couldn't move it to the Trash"),
    ("skipped", "disk_full", "op", "Skipped: the disk is full"),
    ("skipped", "outside_roots", "op", "Skipped: outside the allowed folders"),
    ("skipped", None, "op", "Skipped after an earlier problem"),
    ("skipped", "op_failed", "op", "Skipped: it couldn't be changed"),
    ("done", None, "overwrite", "Replaced: moved to the Trash"),
    ("undone", None, "op", None),
])
def test_each_op_carries_its_host_note(status, problem, cause, note):
    entry = _op(1, status, problem=problem, cause=cause, kind="trash" if cause == "overwrite" else "move")
    [op] = receipt_wire(_record(ops=(entry,)), now_ms=T0, saved=True)["operations"]
    assert op == {"op_id": entry.op_id, "kind": entry.kind, "source": entry.source,
                  "destination": entry.destination, "status": status, "note": note, "step": 2,
                  "plan_id": "plan-4f2a9c1b7e3d", "cause": cause, "at_ms": T0 + 1, "undo": None}


def test_operations_keep_recording_order():
    ops = (_op(1, "done"), _op(2, "skipped", problem="not_found"), _op(3, "done"))
    wire = receipt_wire(_record(ops=ops, ops_dropped=4), now_ms=T0, saved=True)
    assert [op["op_id"] for op in wire["operations"]] == [op.op_id for op in ops]
    assert wire["operations_dropped"] == 4


def test_every_problem_code_has_a_host_template():
    assert set(PROBLEM_TEMPLATES) == set(get_args(ProblemCode))


def test_a_problem_names_its_item_from_the_path_and_counts_in_the_plural():
    one = problem_wire(ProblemEntry("problem-" + "1" * 32, "not_found", 2, 1, "/Users/o/in/Invoice.pdf"))
    assert one == {"id": "problem-" + "1" * 32, "code": "not_found", "kind": "warn", "step": 2,
                   "count": 1, "title": "Not found",
                   "text": "Invoice.pdf wasn't there any more, so it was skipped.",
                   "path": "/Users/o/in/Invoice.pdf"}
    many = problem_wire(ProblemEntry("problem-" + "2" * 32, "not_found", 2, 3, "/Users/o/in/a.pdf"))
    assert many["text"] == "3 items weren't there any more, so they were skipped."
    conflict = problem_wire(ProblemEntry("problem-" + "3" * 32, "conflict", 2, 1, "/Users/o/out/a.pdf"))
    assert conflict["text"] == "Something named a.pdf was already in out, so both were kept."
    stopped = problem_wire(ProblemEntry("problem-" + "4" * 32, "spend_limit", 3, 1, None))
    assert (stopped["kind"], stopped["title"]) == ("fail", "Daily limit reached")


def test_a_name_can_never_rewrite_a_problem_line():
    # A file named with a right-to-left override and a newline is shown escaped, never obeyed.
    entry = ProblemEntry("problem-" + "5" * 32, "permission", 1, 1, "/Users/o/in/‮gpj.exe\nok")
    text = problem_wire(entry)["text"]
    assert "‮" not in text and "\n" not in text and "\\u202e" in text


def test_commands_approvals_and_created_items_on_the_wire():
    command = CommandEntry(run_id="shell-1", command="ls -la ~/Downloads", command_truncated=False,
                           cwd="/Users/o", decision="auto_read_only", status="ok", step=1,
                           started_at_ms=T0 + 10, exit_code=0, duration_ms=412)
    approval = ApprovalEntry(approval_id="approval-1", tool="files", risk="high",
                             what="Apply file changes", decision="once", auto_denied=False,
                             via_owner_auth=False, via="card", at_ms=T0 + 50, step=2)
    note = CreatedEntry(kind="note", name="Q3 plan", location="Notes", detail="New note",
                        at_ms=T0 + 60, step=3, note_id="note-1", session_id="session-1")
    folder = CreatedEntry(kind="folder", name="Invoices", location="/Users/o/Documents",
                          detail="New folder", at_ms=T0 + 70, step=3, op_id="op-" + "a" * 32,
                          path="/Users/o/Documents/Invoices")
    wire = receipt_wire(_record(commands=(command,), approvals=(approval,), created=(note, folder)),
                        now_ms=T0, saved=True)
    assert wire["commands"] == [{
        "run_id": "shell-1", "command": "ls -la ~/Downloads", "command_truncated": False,
        "cwd": "/Users/o", "exit_code": 0, "duration_ms": 412, "status": "ok", "note": None,
        "decision": "auto_read_only", "step": 1, "background": False, "started_at_ms": T0 + 10}]
    assert wire["approvals"] == [{
        "approval_id": "approval-1", "tool": "files", "risk": "high", "what": "Apply file changes",
        "decision": "once", "auto_denied": False, "via_owner_auth": False, "via": "card",
        "at_ms": T0 + 50, "step": 2}]
    assert [item["ref"] for item in wire["created"]] == [
        {"note_id": "note-1", "session_id": "session-1"},
        {"op_id": "op-" + "a" * 32, "path": "/Users/o/Documents/Invoices"}]
    assert wire["created"][0] == {"kind": "note", "name": "Q3 plan", "location": "Notes",
                                  "detail": "New note", "at_ms": T0 + 60, "step": 3,
                                  "ref": {"note_id": "note-1", "session_id": "session-1"}}


def test_a_summary_row_names_its_first_problem_with_the_host_title():
    record = _record(problems=(ProblemEntry("problem-" + "6" * 32, "timed_out", 4, 1),),
                     ending="timed_out", counts=TaskCounts(problems=1))
    row = summary_wire(summary(record, now_ms=T0))
    assert row == {
        "task_id": TASK, "origin": "prompt", "parent_task_id": None, "session_id": "session-1",
        "title": "Tidy Downloads", "mode": "direct", "state": "finished", "outcome": "failed",
        "started_at_ms": T0, "ended_at_ms": T0 + 134_000, "undone_at_ms": None,
        "stopped_at_step": None, "first_problem": "timed_out",
        "first_problem_title": "Ran out of time", "counts": row["counts"]}
    assert set(row["counts"]) == COUNT_KEYS and row["counts"]["problems"] == 1


def test_receipt_projects_persisted_and_advisory_undo_states_separately():
    spec = UndoSpec("move_back", "/b", "/a", UndoFingerprint("file", 1, 2, 30, 40), T0)
    entries = [replace(_op(seq, "done"), undo=spec) for seq in range(1, 10)]
    entries[0] = replace(entries[0], status="undone")
    entries[1] = replace(entries[1], cause="overwrite", undo=replace(spec, until_ms=T0 - 1))
    entries[2] = replace(entries[2], undo=replace(spec, not_undoable="cap", fingerprint=None))
    entries[3] = replace(entries[3], refusal=UndoRefusal("changed", T0))
    entries[4] = replace(entries[4], undo=None)  # Older backend captured no undo spec.
    entries[5] = replace(entries[5], status="skipped", undo=None)
    record = _record(ops=tuple(entries))
    checks = {entries[6].op_id: UndoCheck("available"),
              entries[7].op_id: UndoCheck("unavailable", "occupied")}
    wire = receipt_wire(record, now_ms=T0, saved=True, include_undo=True,
                        checked_at_ms=T0, checks=checks)
    ops = wire["operations"]
    assert [op["status"] for op in ops] == [
        "undone", "cantUndo", "cantUndo", "cantUndo", "done", "skipped", "done", "done", "done",
    ]
    assert ops[1]["note"] is None
    assert [op["undo"] and (op["undo"]["state"], op["undo"]["reason"]) for op in ops] == [
        ("undone", None), ("unavailable", "expired"), ("unavailable", "cap"),
        ("unavailable", "changed"), None, None, ("available", None),
        ("unavailable", "occupied"), ("unknown", None),
    ]
    assert ops[6]["undo"] == {"state": "available", "reason": None, "until_ms": T0,
                              "checked_at_ms": T0}
    assert ops[8]["undo"]["checked_at_ms"] is None
    assert wire["undo_checked_at_ms"] == T0
    assert wire["counts"]["undo_eligible"] == 3
    assert summary_wire(summary(record, now_ms=T0, include_undo=True))["counts"] == wire["counts"]
    assert summary_wire(summary(record, now_ms=T0 + 1, include_undo=True))["counts"]["undo_eligible"] == 0

    unchecked = receipt_wire(record, now_ms=T0, saved=True, include_undo=True)
    assert unchecked["operations"][6]["undo"]["state"] == "available"
    assert unchecked["operations"][6]["undo"]["checked_at_ms"] is None

    running = receipt_wire(replace(record, state="running"), now_ms=T0, saved=False,
                           include_undo=True, checks=checks, checked_at_ms=T0)
    assert running["operations"][6]["undo"]["state"] == "unknown"
    assert running["undo_checked_at_ms"] is None

    legacy = receipt_wire(record, now_ms=T0, saved=True, checks=checks, checked_at_ms=T0)
    assert legacy["operations"][1]["status"] == "done"
    assert all(op["undo"] is None for op in legacy["operations"])
    assert legacy["counts"]["undo_eligible"] == 0 and legacy["undo_checked_at_ms"] is None


@pytest.mark.parametrize("fingerprint", [
    None,
    UndoFingerprint("dir", 1, 2, 30, 40, child_count=1, child_names_sha256="a" * 64),
])
def test_incomplete_legacy_fingerprint_never_offers_receipt_undo(fingerprint):
    op = replace(_op(1, "done"), undo=UndoSpec("to_trash", "/edited", None, fingerprint, T0))
    record = _record(ops=(op,))
    wire = receipt_wire(record, now_ms=T0, saved=True, include_undo=True)
    assert wire["counts"]["undo_eligible"] == 0
    assert wire["operations"][0]["status"] == "cantUndo"
    assert wire["operations"][0]["undo"]["reason"] == "interrupted"


def test_directory_with_recursive_digest_remains_eligible():
    fingerprint = UndoFingerprint("dir", 1, 2, 30, 40, tree_sha256="f" * 64)
    op = replace(_op(1, "done"), undo=UndoSpec("to_trash", "/folder", None, fingerprint, T0))
    wire = receipt_wire(_record(ops=(op,)), now_ms=T0, saved=True, include_undo=True)
    assert wire["counts"]["undo_eligible"] == 1
    assert wire["operations"][0]["undo"]["state"] == "available"
