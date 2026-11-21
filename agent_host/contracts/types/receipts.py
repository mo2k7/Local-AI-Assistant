"""Receipt, file-operation and undo value types (D-04, D-05). Stdlib only."""

from __future__ import annotations

import uuid
from collections.abc import Mapping
from dataclasses import dataclass
from typing import Final, Literal

from agent_host.contracts.types.approval import ApprovalVia

TaskOutcome = Literal["succeeded", "partlySucceeded", "failed", "stoppedByYou", "undone"]
TaskState = Literal["running", "finished"]
# How the prompt task ended; "running" until finish().
TaskEnding = Literal[
    "running", "completed", "cancelled", "timed_out", "disconnected", "interrupted",
]
# Set by the orchestrator's error branches; "step_timeout" is RequestTimeoutError (a model,
# tool or database call that ran past its own timeout).
TerminalError = Literal["step_timeout", "rate_limited", "model_error", "malformed_response",
                        "internal", "spend_limit"]
FileOpKind = Literal["move", "rename", "copy", "trash", "create"]
FileOpStatus = Literal["done", "skipped", "locked", "kept", "undone"]          # persisted
WireOpStatus = Literal["done", "skipped", "locked", "kept", "undone", "cantUndo"]  # on the wire
OpCause = Literal["op", "overwrite", "model_undo"]
UndoAction = Literal["move_back", "to_trash", "put_back"]
UndoReason = Literal["changed", "occupied", "expired", "outside_roots", "blocked", "too_large",
                     "cap", "interrupted", "cross_volume"]
PERMANENT_UNDO_REASONS: Final = frozenset({"changed", "expired", "too_large", "cap",
                                           "interrupted"})
UndoWireState = Literal["available", "unavailable", "undone", "unknown"]
UndoFailure = Literal["permission", "disk_full", "io"]
UndoActor = Literal["owner", "model"]
EntryKind = Literal["file", "dir", "link", "other"]
CommandStatus = Literal["running", "ok", "fail", "stopped", "denied", "notRun"]
CommandDecision = Literal["auto_read_only", "allow_store", "once", "always", "deny", "refused",
                          "access_edit", "access_full",
                          "plan_mode_blocked", "no_engine", "classifier_error"]
ApprovalWireDecision = Literal["once", "always", "deny", "timeout"]
# ApprovalVia is P1's (contracts/types/approval.py): "card" | "stop" | "host" | "plan_review".
# Receipts import it; there is no second definition.
CreatedKind = Literal["note", "folder", "file"]
ProblemKind = Literal["fail", "warn", "stopped", "denied"]
ProblemCode = Literal[
    "interrupted", "timed_out", "disconnected", "model_error", "rate_limited", "internal",
    "changed_since_plan", "not_found", "permission", "conflict", "trash_failed", "disk_full",
    "lost_access", "outside_roots", "op_failed", "receipt_not_saved", "ops_truncated",
    "spend_limit",
]
ReceiptRetention = Literal["days7", "days30", "days90", "forever"]

RETENTION_DAYS: Final[Mapping[str, int | None]] = {
    "days7": 7, "days30": 30, "days90": 90, "forever": None,
}
DEFAULT_RECEIPT_RETENTION: Final[ReceiptRetention] = "days30"
UNDO_WINDOW_MS: Final = 24 * 60 * 60 * 1000
RECEIPT_SCHEMA_VERSION: Final = 1


class ReceiptLimits:
    """Hard caps (P2-D19). Class attributes so tests can read them; never mutated."""

    MAX_OPS_RECORDED: Final = 10_000
    MAX_UNDO_RECORDS: Final = 2_000          # D-05
    MAX_COMMANDS: Final = 500
    MAX_COMMAND_CHARS: Final = 8_000
    MAX_APPROVALS: Final = 500
    MAX_CREATED: Final = 500
    MAX_PROBLEMS: Final = 200
    MAX_TITLE_CHARS: Final = 80
    MAX_NAME_CHARS: Final = 120
    MAX_RECEIPTS: Final = 10_000
    TASK_FILE_MAX_BYTES: Final = 16 * 1024 * 1024
    INDEX_MAX_BYTES: Final = 16 * 1024 * 1024
    HASH_MAX_FILE_BYTES: Final = 256 * 1024 * 1024   # D-05
    HASH_BUDGET_BYTES: Final = 4 * 1024 * 1024 * 1024  # per files call (P2-D16)
    HASH_BUDGET_SECONDS: Final = 20.0
    FOLDER_CHILDREN_CAP: Final = 10_000      # D-05
    CHECK_UNDO_SECONDS: Final = 2.0          # P2-D11
    FILES_UNDO_MAX_OPS: Final = 2_000
    TASK_LIST_MAX: Final = 100
    TASK_LIST_DEFAULT: Final = 50


def new_op_id() -> str:
    return "op-" + uuid.uuid4().hex


def new_problem_id() -> str:
    return "problem-" + uuid.uuid4().hex


@dataclass(frozen=True)
class UndoFingerprint:
    """State of one item as the task left it (D-05). Content hashes, never content."""

    kind: EntryKind
    dev: int
    ino: int
    size: int
    mtime_ns: int
    sha256: str | None = None              # regular files <= HASH_MAX_FILE_BYTES
    child_count: int | None = None         # folders; .DS_Store excluded
    child_names_sha256: str | None = None  # folders; sha256("\0".join(sorted(names)))
    link_target_sha256: str | None = None  # symlinks
    tree_sha256: str | None = None         # recursive directory digest; absent in older receipts


@dataclass(frozen=True)
class UndoRefusal:
    reason: UndoReason
    at_ms: int


@dataclass(frozen=True)
class UndoSpec:
    """How to reverse one op, captured at change time. Persisted in the sealed receipt."""

    action: UndoAction
    path: str                      # where the item is now (as the task left it)
    original: str | None           # where undo puts it back; None for to_trash
    fingerprint: UndoFingerprint | None
    until_ms: int                  # change time + UNDO_WINDOW_MS (wall clock)
    # Set at record time only: changed / blocked / too_large / cap / interrupted.
    not_undoable: UndoReason | None = None
    workspace_id: str | None = None        # host binding at the time of the change


@dataclass(frozen=True)
class FileOpEntry:
    op_id: str
    seq: int                       # per-task recording order, 1-based; undo runs newest first
    kind: FileOpKind
    source: str
    destination: str
    status: FileOpStatus
    at_ms: int
    step: int
    cause: OpCause = "op"
    plan_id: str | None = None
    plan_index: int | None = None
    direct_action: str | None = None         # create_folder | rename | copy | undo
    problem: ProblemCode | None = None       # for skipped / locked / kept
    undo: UndoSpec | None = None             # None for skipped / locked / kept
    refusal: UndoRefusal | None = None       # last owner-undo refusal (permanent reasons only)
    undone_at_ms: int | None = None
    undone_by: UndoActor | None = None
    trashed_to: str | None = None            # where an undo of copy/create put the item


@dataclass(frozen=True)
class CommandEntry:
    run_id: str
    # The normalised model command (the shell plugin's `_Plan.command`), never the display,
    # hardened or sudo form: P6's shell.rerun re-classifies exactly this text (requested by P6).
    # <= MAX_COMMAND_CHARS, sealed only.
    command: str
    command_truncated: bool
    cwd: str
    decision: CommandDecision
    status: CommandStatus
    step: int
    started_at_ms: int
    background: bool = False
    exit_code: int | None = None
    duration_ms: int | None = None
    note: str | None = None        # host template text only
    timeout_s: int | None = None   # the run's timeout (P6 re-runs with it; requested by P6)
    timed_out: bool = False        # set by finish_command (requested by P6)
    rerun_of: str | None = None    # run_id this command re-ran (P6 ShellToolContext.rerun_of)


@dataclass(frozen=True)
class CommandUpdate:
    status: CommandStatus
    exit_code: int | None
    duration_ms: int
    note: str | None
    timed_out: bool = False


@dataclass(frozen=True)
class CommandHistoryEntry:
    """One command as `shell.history` lists it (requested by P6). Built from a receipt's
    CommandEntry plus its task's ids; `command` is never shown to the model again."""

    run_id: str
    task_id: str
    session_id: str
    command: str
    cwd: str
    started_at_ms: int
    duration_ms: int
    exit_code: int | None
    timed_out: bool
    stopped: bool                  # status == "stopped"
    refused: bool                  # status == "notRun"
    denied: bool                   # status == "denied"
    background: bool
    timeout_s: int
    rerun_of: str | None


@dataclass(frozen=True)
class CommandPage:
    entries: tuple[CommandHistoryEntry, ...]
    next_before_ms: int | None    # pass back as before_ms; None = no older entries
    unreadable_tasks: int         # damaged receipt files skipped (count only)


@dataclass(frozen=True)
class ApprovalEntry:
    approval_id: str               # "approval-<uuid>"
    tool: str                      # tool name (host enum)
    risk: Literal["low", "medium", "high"]
    what: str                      # host-built card title, sanitised, <= MAX_NAME_CHARS
    decision: ApprovalWireDecision
    auto_denied: bool              # denied without an owner answer (undelivered, disconnect)
    via_owner_auth: bool
    via: ApprovalVia
    at_ms: int
    step: int


@dataclass(frozen=True)
class CreatedEntry:
    kind: CreatedKind
    name: str                      # sanitised display name, <= MAX_NAME_CHARS
    location: str                  # parent folder path, or "Notes"
    detail: str                    # host template ("New folder", "New note")
    at_ms: int
    step: int
    note_id: str | None = None
    session_id: str | None = None
    op_id: str | None = None
    path: str | None = None


@dataclass(frozen=True)
class ProblemEntry:
    problem_id: str
    code: ProblemCode
    step: int
    count: int                     # how many items this problem covers (>= 1)
    path: str | None = None        # first affected path (host data)


@dataclass(frozen=True)
class TaskCounts:
    planned: int = 0
    performed: int = 0
    moved: int = 0
    renamed: int = 0
    copied: int = 0
    trashed: int = 0
    created: int = 0
    skipped: int = 0
    locked: int = 0
    kept: int = 0
    folders: int = 0
    undone: int = 0
    undo_eligible: int = 0
    commands: int = 0
    commands_failed: int = 0
    approvals: int = 0
    approvals_denied: int = 0
    notes_created: int = 0
    problems: int = 0
    failed_calls: int = 0


@dataclass(frozen=True)
class TaskSummary:
    """One index row (task.list)."""

    task_id: str
    origin: Literal["prompt", "shell_rerun"]
    parent_task_id: str | None
    session_id: str
    title: str
    mode: Literal["direct", "plan", "teacher"]
    state: TaskState
    outcome: TaskOutcome | None
    started_at_ms: int
    ended_at_ms: int | None
    undone_at_ms: int | None
    stopped_at_step: int | None
    first_problem: ProblemCode | None
    counts: TaskCounts


@dataclass(frozen=True)
class ReceiptRecord:
    """The whole sealed receipt of one task (schema_version 1)."""

    schema_version: int
    task_id: str
    origin: Literal["prompt", "shell_rerun"]
    parent_task_id: str | None
    plan_ids: tuple[str, ...]
    request_id: str
    session_id: str
    title: str
    mode: Literal["direct", "plan", "teacher"]
    deep_think: bool
    state: TaskState
    ending: TaskEnding
    terminal_error: TerminalError | None
    started_at_ms: int
    ended_at_ms: int | None
    undone_at_ms: int | None
    stopped_at_step: int | None
    oplog_offset: int | None
    last_write_ms: int
    ops: tuple[FileOpEntry, ...]
    ops_dropped: int
    undo_records: int
    commands: tuple[CommandEntry, ...]
    commands_dropped: int
    approvals: tuple[ApprovalEntry, ...]
    approvals_dropped: int
    created: tuple[CreatedEntry, ...]
    created_dropped: int
    problems: tuple[ProblemEntry, ...]
    counts: TaskCounts
    usage: Mapping[str, object] | None
