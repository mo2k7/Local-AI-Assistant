"""Mission control, the daily spend cap, run comparison and best-of-N (power features
Session 3). Stdlib only.

Every type crosses the IPC boundary through ``to_wire``. Money is US dollars, rounded to six
places on the wire. Wire: ``docs/mission-protocol.md``.
"""

from __future__ import annotations

from dataclasses import dataclass
from enum import StrEnum
from typing import Any, Final, Literal, get_args

from agent_host.contracts.types.domain import ExecutionMode
from agent_host.contracts.types.held_edits import HeldLanding
from agent_host.contracts.types.runs import RunId, RunState
from agent_host.contracts.types.workspace_layout import LayoutIntent

USD_PLACES: Final = 6


def usd(value: float) -> float:
    return round(float(value), USD_PLACES)


# ---------------------------------------------------------------------------
# Daily spend
# ---------------------------------------------------------------------------


@dataclass(frozen=True)
class SpendStatus:
    """Today's model spend against the owner's daily limit (``None`` = no limit)."""

    day: str                 # local calendar day, "YYYY-MM-DD"
    spent_usd: float
    limit_usd: float | None
    blocked: bool            # spent >= limit
    estimated: bool          # a call had unknown counts or an unknown model
    reset: bool              # the stored total was unreadable and restarted at 0

    def __post_init__(self) -> None:
        if self.blocked and self.limit_usd is None:
            raise ValueError("blocked needs a limit")

    def to_wire(self) -> dict[str, Any]:
        return {"day": self.day, "spent_usd": usd(self.spent_usd),
                "limit_usd": None if self.limit_usd is None else usd(self.limit_usd),
                "blocked": self.blocked, "estimated": self.estimated, "reset": self.reset}


@dataclass(frozen=True)
class SpendCheck:
    allowed: bool
    status: SpendStatus


# ---------------------------------------------------------------------------
# Mission control
# ---------------------------------------------------------------------------


@dataclass(frozen=True)
class MissionRow:
    """One run on the overview."""

    run_id: RunId
    task: str
    state: RunState
    step: str
    step_index: int
    started_ms: int
    ended_ms: int | None
    tokens: int
    cost_usd: float
    files_touched: int
    approvals_waiting: int
    workspace_id: str
    background: bool
    intent: LayoutIntent | None
    group_id: str | None      # the best-of-N group the run is a variant of
    variant: str | None       # "B · Thorough"
    parent: RunId | None = None          # the run that started it as an agent (lead + workers)
    lead_session: str | None = None      # the chat session that started it as an agent

    def to_wire(self) -> dict[str, Any]:
        return {"run_id": self.run_id, "task": self.task, "state": self.state.value,
                "step": self.step, "step_index": self.step_index,
                "started_ms": self.started_ms, "ended_ms": self.ended_ms,
                "tokens": self.tokens, "cost_usd": usd(self.cost_usd),
                "files_touched": self.files_touched,
                "approvals_waiting": self.approvals_waiting,
                "workspace_id": self.workspace_id, "background": self.background,
                "intent": None if self.intent is None else self.intent.value,
                "group_id": self.group_id, "variant": self.variant,
                "parent": self.parent, "lead_session": self.lead_session}


@dataclass(frozen=True)
class MissionTotals:
    live: int
    working: int
    needs_you: int
    queued: int
    paused: int
    ended: int
    tokens: int
    cost_usd: float
    approvals_waiting: int
    files_touched: int

    def to_wire(self) -> dict[str, Any]:
        return {"live": self.live, "working": self.working, "needs_you": self.needs_you,
                "queued": self.queued, "paused": self.paused, "ended": self.ended,
                "tokens": self.tokens, "cost_usd": usd(self.cost_usd),
                "approvals_waiting": self.approvals_waiting,
                "files_touched": self.files_touched}


@dataclass(frozen=True)
class MissionSnapshot:
    """Every live run, plus one page of ended runs (newest first)."""

    version: int
    at_ms: int
    live: tuple[MissionRow, ...]
    ended: tuple[MissionRow, ...]
    ended_total: int
    ended_cursor: str | None      # pass back for the next page; None = no more
    totals: MissionTotals
    spend: SpendStatus

    def to_wire(self) -> dict[str, Any]:
        return {"version": self.version, "at_ms": self.at_ms,
                "live": [row.to_wire() for row in self.live],
                "ended": [row.to_wire() for row in self.ended],
                "ended_total": self.ended_total, "ended_cursor": self.ended_cursor,
                "totals": self.totals.to_wire(), "spend": self.spend.to_wire()}


# ---------------------------------------------------------------------------
# Comparing runs
# ---------------------------------------------------------------------------

DiffOp = Literal["same", "added", "removed"]


@dataclass(frozen=True)
class DiffLine:
    op: DiffOp
    text: str

    def __post_init__(self) -> None:
        if self.op not in get_args(DiffOp):
            raise ValueError("unknown diff op")

    def to_wire(self) -> dict[str, Any]:
        return {"op": self.op, "text": self.text}


@dataclass(frozen=True)
class ComparedRun:
    run_id: RunId
    task: str
    state: RunState
    model: str | None
    tokens: int
    cost_usd: float
    duration_ms: int | None
    files_touched: int
    approvals: int
    steps: int
    answer: str

    def to_wire(self) -> dict[str, Any]:
        return {"run_id": self.run_id, "task": self.task, "state": self.state.value,
                "model": self.model, "tokens": self.tokens, "cost_usd": usd(self.cost_usd),
                "duration_ms": self.duration_ms, "files_touched": self.files_touched,
                "approvals": self.approvals, "steps": self.steps, "answer": self.answer}


@dataclass(frozen=True)
class RunComparison:
    a: ComparedRun
    b: ComparedRun
    answer_diff: tuple[DiffLine, ...]
    answer_diff_truncated: bool
    files_only_a: tuple[str, ...]
    files_only_b: tuple[str, ...]
    files_both: tuple[str, ...]
    files_known: bool             # both runs' changed paths came from their task journal

    def to_wire(self) -> dict[str, Any]:
        return {"a": self.a.to_wire(), "b": self.b.to_wire(),
                "answer_diff": [line.to_wire() for line in self.answer_diff],
                "answer_diff_truncated": self.answer_diff_truncated,
                "files_only_a": list(self.files_only_a),
                "files_only_b": list(self.files_only_b),
                "files_both": list(self.files_both), "files_known": self.files_known}


# ---------------------------------------------------------------------------
# Best-of-N
# ---------------------------------------------------------------------------


class Approach(StrEnum):
    DIRECT = "direct"
    THOROUGH = "thorough"
    CAUTIOUS = "cautious"
    INVENTIVE = "inventive"


class BestOfState(StrEnum):
    RUNNING = "running"        # a variant is still working
    COMPARING = "comparing"    # every variant ended or waits on the owner
    CHOSEN = "chosen"
    CANCELLED = "cancelled"


@dataclass(frozen=True)
class BestOfVariant:
    run_id: RunId
    letter: str
    approach: Approach
    model: str | None

    @property
    def label(self) -> str:
        return f"{self.letter} · {self.approach.value.title()}"

    def to_wire(self) -> dict[str, Any]:
        return {"run_id": self.run_id, "letter": self.letter,
                "approach": self.approach.value, "model": self.model, "label": self.label}


@dataclass(frozen=True)
class BestOfGroup:
    group_id: str
    task: str
    workspace_id: str
    mode: ExecutionMode          # the mode the winner acts in
    state: BestOfState
    variants: tuple[BestOfVariant, ...]
    chosen_run_id: RunId | None
    follow_up_run_id: RunId | None
    created_ms: int
    edits: bool = False                    # variants changed files, each in its own copy
    landing: HeldLanding | None = None     # how the chosen version's changes landed
    clones_left: int = 0                   # losing copies the app hadn't removed yet

    def to_wire(self) -> dict[str, Any]:
        return {"group_id": self.group_id, "task": self.task,
                "workspace_id": self.workspace_id, "mode": self.mode.value,
                "state": self.state.value,
                "variants": [variant.to_wire() for variant in self.variants],
                "chosen_run_id": self.chosen_run_id,
                "follow_up_run_id": self.follow_up_run_id, "created_ms": self.created_ms,
                "edits": self.edits,
                "landing": None if self.landing is None else self.landing.to_wire(),
                "clones_left": self.clones_left}


LandKind = Literal["awaiting_approval", "follow_up", "landed"]


@dataclass(frozen=True)
class LandResult:
    """How the chosen variant's result reaches the real folder."""

    kind: LandKind
    run_id: RunId     # the run that acts: the winner itself, or its follow-up run

    def __post_init__(self) -> None:
        if self.kind not in get_args(LandKind):
            raise ValueError("unknown land kind")

    def to_wire(self) -> dict[str, Any]:
        return {"kind": self.kind, "run_id": self.run_id}


__all__ = [
    "Approach", "BestOfGroup", "BestOfState", "BestOfVariant", "ComparedRun", "DiffLine",
    "DiffOp", "LandKind", "LandResult", "MissionRow", "MissionSnapshot", "MissionTotals",
    "RunComparison", "SpendCheck", "SpendStatus", "USD_PLACES", "usd",
]


# ---------------------------------------------------------------------------
# Caps for the agents a chat starts (lead + workers)
# ---------------------------------------------------------------------------


@dataclass(frozen=True)
class HelperCaps:
    """Each agent a chat starts may spend at most ``per_helper_usd``, and all the agents of one
    chat request together at most ``per_request_usd``. ``None`` turns a cap off; ``0`` is the
    strictest setting: chats start no helper agents at all."""

    per_helper_usd: float | None
    per_request_usd: float | None

    @property
    def agents_off(self) -> bool:
        return self.per_helper_usd == 0 or self.per_request_usd == 0

    def to_wire(self) -> dict[str, Any]:
        return {"per_helper_usd": None if self.per_helper_usd is None else usd(self.per_helper_usd),
                "per_request_usd": None if self.per_request_usd is None
                else usd(self.per_request_usd)}


# ---------------------------------------------------------------------------
# The run index: reports and comparisons that outlive the run manager's memory
# ---------------------------------------------------------------------------


@dataclass(frozen=True)
class ArchivedRun:
    """What ``mission/runs.json`` keeps of an ended run: ids, enums and numbers, never text.
    The task, answer and steps come back from the run's own prompts in the conversation
    store (``session_id``)."""

    run_id: RunId
    session_id: str | None
    state: RunState
    started_ms: int
    ended_ms: int | None
    tokens: int
    cost_usd: float
    files_touched: int
    approvals: int
    approvals_denied: int
    model: str | None
    workspace_id: str
    parent: RunId | None
    lead_session: str | None
    task_id: str | None
    cut_short: bool               # stopped at its budget (lead + workers)
    interrupted: bool = False     # still working when the backend stopped: shown as stopped

    def to_record(self) -> dict[str, Any]:
        return {"run_id": self.run_id, "session_id": self.session_id,
                "state": self.state.value, "started_ms": self.started_ms,
                "ended_ms": self.ended_ms, "tokens": self.tokens,
                "cost_usd": usd(self.cost_usd), "files_touched": self.files_touched,
                "approvals": self.approvals, "approvals_denied": self.approvals_denied,
                "model": self.model, "workspace_id": self.workspace_id, "parent": self.parent,
                "lead_session": self.lead_session, "task_id": self.task_id,
                "cut_short": self.cut_short, "interrupted": self.interrupted}
