"""The records behind docs/redesign-protocol.md §15's receipt examples: the doc test projects
them through the real wire code and requires the doc to match exactly."""

from __future__ import annotations

from agent_host.contracts.types.receipts import (
    ApprovalEntry, CommandEntry, FileOpEntry, ReceiptRecord, TaskCounts, UndoFingerprint,
    UndoSpec, UNDO_WINDOW_MS,
)

T0 = 1792746000000
TASK = "task-6f1c2a9e4b7d4e0f8a1b2c3d4e5f6a7b"
PLAN = "plan-4f2a9c1b7e3d"
COUNTS = TaskCounts(planned=3, performed=3, moved=2, trashed=1, folders=1, commands=1, approvals=1)


def _op(op_id: str, seq: int, kind: str, source: str, destination: str, at_ms: int) -> FileOpEntry:
    return FileOpEntry(op_id=op_id, seq=seq, kind=kind, source=source, destination=destination,  # type: ignore[arg-type]
                       status="done", at_ms=at_ms, step=2, plan_id=PLAN, plan_index=seq - 1,
                       undo=UndoSpec(action="put_back" if kind == "trash" else "move_back",
                                     path=destination, original=source, until_ms=at_ms + UNDO_WINDOW_MS,
                                     fingerprint=UndoFingerprint("file", 1, seq, 10, 10, sha256="a" * 64)))


RECORD = ReceiptRecord(
    schema_version=1, task_id=TASK, origin="prompt",
    parent_task_id="task-0a1b2c3d4e5f60718293a4b5c6d7e8f9", plan_ids=(PLAN,),
    request_id="5B1F0C2E-8D4A-4C1B-9E2F-7A6B5C4D3E21",
    session_id="a1c4e2f0-5b6d-4e7f-8a9b-0c1d2e3f4a5b", title="Tidy Downloads", mode="direct",
    deep_think=False, state="finished", ending="completed", terminal_error=None,
    started_at_ms=T0, ended_at_ms=T0 + 134000, undone_at_ms=None, stopped_at_step=None,
    oplog_offset=None, last_write_ms=T0 + 134000,
    ops=(
        _op("op-1f2e3d4c5b6a79880716253443526170", 1, "move", "/Users/owner/Downloads/Invoice-0412.pdf",
            "/Users/owner/Documents/Invoices/Invoice-0412.pdf", T0 + 52000),
        _op("op-9a8b7c6d5e4f30211203f4e5d6c7b8a9", 2, "move", "/Users/owner/Downloads/Invoice-0413.pdf",
            "/Users/owner/Documents/Invoices/Invoice-0413.pdf", T0 + 52000),
        _op("op-0b1c2d3e4f5a6b7c8d9e0f1a2b3c4d5e", 3, "trash", "/Users/owner/Downloads/Setup.dmg",
            "/Users/owner/.Trash/Setup.dmg", T0 + 53000),
    ),
    ops_dropped=0, undo_records=3,
    commands=(CommandEntry(run_id="shell-0b7c1f6e-3d2a-4c55-9e1b-7a8f2d4c6e10", command="ls -la ~/Downloads",
                           command_truncated=False, cwd="/Users/owner", decision="auto_read_only",
                           status="ok", step=1, started_at_ms=T0 + 10000, exit_code=0, duration_ms=412),),
    commands_dropped=0,
    approvals=(ApprovalEntry(approval_id="approval-7c0e4b1a-2f3d-4e5c-8b9a-1d2e3f4a5b6c", tool="files",
                             risk="high", what="Apply file changes", decision="once", auto_denied=False,
                             via_owner_auth=False, via="card", at_ms=T0 + 50000, step=2),),
    approvals_dropped=0, created=(), created_dropped=0, problems=(), counts=COUNTS, usage=None)
