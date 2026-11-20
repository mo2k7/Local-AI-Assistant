"""Agent runs: first-class, concurrent agent tasks (power features Session 1). Stdlib only.

A run is one task the agent works on by itself, with its own conversation, shell session,
journal entry and budget. Many runs work at once; the owner watches them on the Run board,
steers one at a time and stops any of them.

The wire contract is ``docs/runs-protocol.md`` (fixtures under ``tests/fixtures/runs/``).
Every type here crosses the IPC boundary through ``to_wire``; parsers for owner input
(``RunSpec.from_wire``, ``RunBudget.from_wire``) validate and never trust their input.
Owner text (tasks, steers, pinned rules) never enters the audit log: only its hash does.
"""

from __future__ import annotations

import math
import re
from collections.abc import Mapping
from dataclasses import dataclass, field
from enum import StrEnum
from typing import Any, Final, NewType

from agent_host.contracts.types.domain import ExecutionMode
from agent_host.contracts.types.json_values import copy_json_object

RunId = NewType("RunId", str)

MAX_TASK_CHARS: Final = 20_000
MAX_STEER_CHARS: Final = 4_000
MAX_RULE_CHARS: Final = 500
MAX_PINNED_RULES: Final = 20
MAX_SKILLS: Final = 16
MAX_CHECKPOINTS_IN_SNAPSHOT: Final = 20
MAX_MODEL_CHARS: Final = 120
# Files attached to a run's task: shaped here like `prompt`'s input_paths; the prompt handler
# decides each path (blocked set, allowed roots, existence) when the run's prompt starts.
MAX_INPUT_PATHS: Final = 100
MAX_INPUT_PATH_CHARS: Final = 4_096
MAX_STEP_CHARS: Final = 200
MAX_REASON_CHARS: Final = 500
MAX_ERROR_CHARS: Final = 2_000

_WORKSPACE_ID_RE: Final = re.compile(r"^[A-Za-z0-9][A-Za-z0-9._-]{0,63}$")
_SKILL_RE: Final = re.compile(r"^[a-z0-9][a-z0-9-]{0,63}$")
_RUN_ID_RE: Final = re.compile(r"^run-[a-f0-9]{32}$")
_SESSION_RE: Final = re.compile(r"^[A-Za-z0-9][A-Za-z0-9._:-]{0,99}$")
DEFAULT_WORKSPACE_ID: Final = "general"
SKILL_MODES: Final = frozenset({"code", "research", "assistant"})


def is_run_id(value: object) -> bool:
    """True for a backend-minted run id (``run-`` + 32 hex digits)."""
    return isinstance(value, str) and bool(_RUN_ID_RE.fullmatch(value))


_RUN_PROMPT_RE: Final = re.compile(r"^(run-[a-f0-9]{32})(?:\.[1-9][0-9]{0,5})?$")


def run_prompt_id(run_id: RunId, attempt: int) -> str:
    """The request id of a run's ``attempt``-th prompt: the run id, then ``<run id>.<n>``.

    A rewind or resume starts the run's prompt again in the same conversation, and the
    conversation store refuses a request's event id reused with new content.
    """
    return run_id if attempt <= 1 else f"{run_id}.{attempt}"


def run_id_of(request_id: object) -> RunId | None:
    """The run a prompt request id belongs to, or None (a chat prompt)."""
    if not isinstance(request_id, str):
        return None
    match = _RUN_PROMPT_RE.fullmatch(request_id)
    return RunId(match.group(1)) if match else None


class RunState(StrEnum):
    QUEUED = "queued"          # admitted, waiting for a free run slot
    WORKING = "working"
    NEEDS_YOU = "needs_you"    # waiting on the owner: an approval card or a question
    PAUSED = "paused"
    DONE = "done"
    FAILED = "failed"
    STOPPED = "stopped"

    @property
    def is_terminal(self) -> bool:
        return self in _TERMINAL_STATES


_TERMINAL_STATES: Final = frozenset({RunState.DONE, RunState.FAILED, RunState.STOPPED})


class BudgetLimit(StrEnum):
    TOKENS = "tokens"
    TIME = "time"
    COST = "cost"


def _optional_positive_int(name: str, value: object) -> int | None:
    if value is None:
        return None
    if isinstance(value, bool) or not isinstance(value, int) or value <= 0:
        raise ValueError(f"{name} must be a positive integer or null")
    return value


def _optional_positive_float(name: str, value: object) -> float | None:
    if value is None:
        return None
    if isinstance(value, bool) or not isinstance(value, (int, float)):
        raise ValueError(f"{name} must be a positive number or null")
    number = float(value)
    if not math.isfinite(number) or number <= 0:
        raise ValueError(f"{name} must be a positive number or null")
    return number


@dataclass(frozen=True)
class RunBudget:
    """Per-run caps, checked before every model call. ``None`` means no cap."""

    max_tokens: int | None = None
    max_seconds: int | None = None
    max_cost_usd: float | None = None

    def __post_init__(self) -> None:
        _optional_positive_int("max_tokens", self.max_tokens)
        _optional_positive_int("max_seconds", self.max_seconds)
        _optional_positive_float("max_cost_usd", self.max_cost_usd)

    def exceeded(self, *, tokens: int, seconds: float, cost_usd: float) -> BudgetLimit | None:
        """The first cap the run has reached, in the order tokens, time, cost."""
        if self.max_tokens is not None and tokens >= self.max_tokens:
            return BudgetLimit.TOKENS
        if self.max_seconds is not None and seconds >= self.max_seconds:
            return BudgetLimit.TIME
        if self.max_cost_usd is not None and cost_usd >= self.max_cost_usd:
            return BudgetLimit.COST
        return None

    def cap(self, limit: BudgetLimit) -> float | None:
        return {BudgetLimit.TOKENS: self.max_tokens, BudgetLimit.TIME: self.max_seconds,
                BudgetLimit.COST: self.max_cost_usd}[limit]

    def to_wire(self) -> dict[str, Any]:
        return {"max_tokens": self.max_tokens, "max_seconds": self.max_seconds,
                "max_cost_usd": self.max_cost_usd}

    @classmethod
    def from_wire(cls, value: object) -> RunBudget:
        if value is None:
            return cls()
        if not isinstance(value, Mapping):
            raise ValueError("budget must be an object")
        unknown = set(value) - {"max_tokens", "max_seconds", "max_cost_usd"}
        if unknown:
            raise ValueError("budget has unknown fields")
        return cls(
            max_tokens=_optional_positive_int("max_tokens", value.get("max_tokens")),
            max_seconds=_optional_positive_int("max_seconds", value.get("max_seconds")),
            max_cost_usd=_optional_positive_float("max_cost_usd", value.get("max_cost_usd")),
        )


def _check_task_text(name: str, value: object, limit: int) -> str:
    if not isinstance(value, str) or not value.strip():
        raise ValueError(f"{name} must be a non-empty string")
    if len(value) > limit:
        raise ValueError(f"{name} is longer than {limit} characters")
    return value


def _check_input_paths(value: object) -> tuple[str, ...]:
    if not isinstance(value, (list, tuple)):
        raise ValueError("input_paths must be a list of paths")
    if len(value) > MAX_INPUT_PATHS:
        raise ValueError(f"input_paths has more than {MAX_INPUT_PATHS} paths")
    for index, path in enumerate(value):
        if not isinstance(path, str) or not path.strip() or "\x00" in path:
            raise ValueError(f"input_paths[{index}] must be a non-empty path")
        if len(path) > MAX_INPUT_PATH_CHARS:
            raise ValueError(f"input_paths[{index}] is longer than {MAX_INPUT_PATH_CHARS} characters")
    return tuple(value)


def _optional_run_id(name: str, value: object) -> RunId | None:
    if value is None:
        return None
    if not is_run_id(value):
        raise ValueError(f"{name} must be a run id or null")
    return RunId(str(value))


@dataclass(frozen=True)
class RunSpec:
    """What the owner asked for. Immutable for the life of the run."""

    task: str
    workspace_id: str = DEFAULT_WORKSPACE_ID
    mode: ExecutionMode = ExecutionMode.DIRECT
    skills: tuple[str, ...] = ()
    skill_mode: str = "assistant"     # code | research | assistant (Session 2)
    budget: RunBudget = field(default_factory=RunBudget)
    parent: RunId | None = None       # the lead run that delegated this one (Session 3)
    model: str | None = None          # None: the backend's default model
    deep_think: bool = False
    retry_of: RunId | None = None     # the failed run this one retries (Session 2)
    continues: RunId | None = None    # a finished run whose conversation this one carries on
    continues_session: str | None = None  # or an existing chat session to carry on
    # The chat session whose agent delegated this run (Session 3, lead + workers). Set by the
    # host only, never by run.start; a child has one lead (this or ``parent``).
    lead_session: str | None = None
    input_paths: tuple[str, ...] = ()  # files attached to the task (checked at prompt time)
    # A best-of-N variant with real edits (Session 3): it changes files only in its own clone
    # until the owner chooses it. Set by the host only, never by run.start.
    held_edits: bool = False

    def __post_init__(self) -> None:
        _check_task_text("task", self.task, MAX_TASK_CHARS)
        if not isinstance(self.workspace_id, str) or not _WORKSPACE_ID_RE.fullmatch(
                self.workspace_id):
            raise ValueError("workspace_id must be 1-64 letters, digits, '.', '_' or '-'")
        if not isinstance(self.mode, ExecutionMode):
            raise ValueError("mode must be an ExecutionMode")
        if not isinstance(self.skills, tuple) or len(self.skills) > MAX_SKILLS:
            raise ValueError(f"skills must be a tuple of at most {MAX_SKILLS} names")
        if len(set(self.skills)) != len(self.skills) or not all(
                isinstance(s, str) and _SKILL_RE.fullmatch(s) for s in self.skills):
            raise ValueError("skills must be distinct lowercase names")
        if self.skill_mode not in SKILL_MODES:
            raise ValueError("skill_mode must be code, research or assistant")
        if not isinstance(self.budget, RunBudget):
            raise ValueError("budget must be a RunBudget")
        _optional_run_id("parent", self.parent)
        _optional_run_id("retry_of", self.retry_of)
        _optional_run_id("continues", self.continues)
        if self.continues_session is not None and (
                not isinstance(self.continues_session, str)
                or not _SESSION_RE.fullmatch(self.continues_session)):
            raise ValueError("continues_session must be a session id")
        if self.continues is not None and self.continues_session is not None:
            raise ValueError("continue a run or a session, not both")
        if self.lead_session is not None and (
                not isinstance(self.lead_session, str)
                or not _SESSION_RE.fullmatch(self.lead_session)):
            raise ValueError("lead_session must be a session id")
        if self.lead_session is not None and self.parent is not None:
            raise ValueError("a delegated run has one lead: a run or a chat session")
        if self.model is not None and (
                not isinstance(self.model, str) or not self.model.strip()
                or len(self.model) > MAX_MODEL_CHARS):
            raise ValueError("model must be a short non-empty string or null")
        if not isinstance(self.deep_think, bool):
            raise ValueError("deep_think must be a boolean")
        if not isinstance(self.input_paths, tuple):
            raise ValueError("input_paths must be a tuple of paths")
        _check_input_paths(self.input_paths)
        if not isinstance(self.held_edits, bool):
            raise ValueError("held_edits must be a boolean")

    def to_wire(self) -> dict[str, Any]:
        wire: dict[str, Any] = {
            "task": self.task, "workspace_id": self.workspace_id, "mode": self.mode.value,
            "skills": list(self.skills), "skill_mode": self.skill_mode,
            "budget": self.budget.to_wire(),
            "parent": self.parent, "model": self.model, "deep_think": self.deep_think,
            "retry_of": self.retry_of, "continues": self.continues,
            "continues_session": self.continues_session}
        # Only on runs a chat delegated, so existing fixtures stay unchanged.
        if self.lead_session is not None:
            wire["lead_session"] = self.lead_session
        if self.input_paths:  # only when set, so snapshots without attachments don't change
            wire["input_paths"] = list(self.input_paths)
        if self.held_edits:   # only on best-of-N variants with real edits
            wire["held_edits"] = True
        return wire

    @classmethod
    def from_wire(cls, value: object) -> RunSpec:
        """Parse ``run.start`` params. Unknown fields are refused, not ignored."""
        if not isinstance(value, Mapping):
            raise ValueError("run spec must be an object")
        unknown = set(value) - _SPEC_FIELDS
        if unknown:
            raise ValueError("run spec has unknown fields")
        mode_raw = value.get("mode", ExecutionMode.DIRECT.value)
        try:
            mode = ExecutionMode(mode_raw)
        except ValueError:
            raise ValueError("mode must be direct, plan or teacher") from None
        skills_raw = value.get("skills", [])
        if not isinstance(skills_raw, list):
            raise ValueError("skills must be a list")
        return cls(
            task=_check_task_text("task", value.get("task"), MAX_TASK_CHARS),
            workspace_id=value.get("workspace_id", DEFAULT_WORKSPACE_ID),
            mode=mode,
            skills=tuple(skills_raw),
            skill_mode=value.get("skill_mode", "assistant"),
            budget=RunBudget.from_wire(value.get("budget")),
            parent=_optional_run_id("parent", value.get("parent")),
            model=value.get("model"),
            deep_think=value.get("deep_think", False),
            retry_of=_optional_run_id("retry_of", value.get("retry_of")),
            continues=_optional_run_id("continues", value.get("continues")),
            continues_session=value.get("continues_session"),
            input_paths=_check_input_paths(value.get("input_paths", [])),
        )


_SPEC_FIELDS: Final = frozenset({"task", "workspace_id", "mode", "skills", "skill_mode",
                                 "budget", "parent", "model", "deep_think", "retry_of",
                                 "continues", "continues_session", "input_paths"})


@dataclass(frozen=True)
class PinnedRule:
    """A standing constraint the owner added mid-run; part of every later model call."""

    rule_id: str
    text: str

    def __post_init__(self) -> None:
        _check_task_text("rule", self.text, MAX_RULE_CHARS)

    def to_wire(self) -> dict[str, Any]:
        return {"rule_id": self.rule_id, "text": self.text}


@dataclass(frozen=True)
class CheckpointRef:
    """A point the owner can rewind to: taken after each completed step."""

    checkpoint: str
    step: int
    label: str
    created_ms: int

    def to_wire(self) -> dict[str, Any]:
        return {"checkpoint": self.checkpoint, "step": self.step, "label": self.label,
                "created_ms": self.created_ms}


@dataclass(frozen=True)
class RunSnapshot:
    """The current state of one run, as the board shows it."""

    id: RunId
    spec: RunSpec
    state: RunState
    step: str                          # the live step, owner-facing ("Running tests")
    started_ms: int
    tokens: int
    cost_usd: float                    # an estimate from the model price table
    files_touched: int
    approvals_waiting: int
    step_index: int = 0                # model calls so far; "applied at step N" uses it
    ended_ms: int | None = None
    last_seq: int = 0
    reason: str = ""                   # why it needs you, failed or stopped
    error: str | None = None           # terminal error text, already sanitized
    background: bool = False           # keeps running when its client disconnects
    task_id: str | None = None         # the task journal / receipt id
    pinned_rules: tuple[PinnedRule, ...] = ()
    checkpoints: tuple[CheckpointRef, ...] = ()

    def to_wire(self) -> dict[str, Any]:
        return {
            "id": self.id, "spec": self.spec.to_wire(), "state": self.state.value,
            "step": self.step, "step_index": self.step_index, "started_ms": self.started_ms,
            "ended_ms": self.ended_ms, "tokens": self.tokens,
            "cost_usd": round(self.cost_usd, 6), "files_touched": self.files_touched,
            "approvals_waiting": self.approvals_waiting, "last_seq": self.last_seq,
            "reason": self.reason, "error": self.error, "background": self.background,
            "task_id": self.task_id,
            "pinned_rules": [rule.to_wire() for rule in self.pinned_rules],
            "checkpoints": [ref.to_wire() for ref in self.checkpoints],
        }


class RunEventKind(StrEnum):
    STATUS = "status"
    THOUGHT = "thought"
    TEXT = "text"
    TOOL = "tool"
    APPROVAL = "approval"
    APPROVAL_RESOLVED = "approval_resolved"
    QUESTION = "question"
    STEER = "steer"
    STEER_STATUS = "steer_status"
    PIN = "pin"
    CHECKPOINT = "checkpoint"
    BUDGET = "budget"
    STATE = "state"
    FINISHED = "finished"
    ERROR = "error"


# Payload keys per kind: (required, optional). The wire carries exactly these keys.
EVENT_PAYLOAD_KEYS: Final[Mapping[RunEventKind, tuple[frozenset[str], frozenset[str]]]] = {
    RunEventKind.STATUS: (frozenset({"text"}), frozenset()),
    RunEventKind.THOUGHT: (frozenset({"delta"}), frozenset()),
    RunEventKind.TEXT: (frozenset({"delta"}), frozenset()),
    RunEventKind.TOOL: (frozenset({"name", "status", "summary"}), frozenset()),
    RunEventKind.APPROVAL: (frozenset({"approval_id", "tool", "title", "detail", "risk",
                                       "requires_owner_auth", "expires_at_ms"}), frozenset()),
    RunEventKind.APPROVAL_RESOLVED: (frozenset({"approval_id", "decision"}), frozenset()),
    RunEventKind.QUESTION: (frozenset({"question_id", "text", "choices"}), frozenset()),
    RunEventKind.STEER: (frozenset({"steer_id", "text", "how"}), frozenset()),
    RunEventKind.STEER_STATUS: (frozenset({"steer_id", "status", "step"}), frozenset()),
    RunEventKind.PIN: (frozenset({"rule_id", "text", "pinned"}), frozenset()),
    RunEventKind.CHECKPOINT: (frozenset({"checkpoint", "step", "label"}), frozenset()),
    RunEventKind.BUDGET: (frozenset({"limit", "used", "cap"}), frozenset()),
    RunEventKind.STATE: (frozenset({"state", "reason"}), frozenset()),
    RunEventKind.FINISHED: (frozenset({"outcome", "task_id"}), frozenset({"sentence", "error"})),
    RunEventKind.ERROR: (frozenset({"message"}), frozenset()),
}


@dataclass(frozen=True)
class RunEvent:
    """One timeline item of one run. ``seq`` starts at 1 and has no gaps per run."""

    id: RunId
    seq: int
    kind: RunEventKind
    payload: Mapping[str, Any]
    at_ms: int = 0

    def __post_init__(self) -> None:
        if isinstance(self.seq, bool) or not isinstance(self.seq, int) or self.seq < 1:
            raise ValueError("seq must be an int >= 1")
        if not isinstance(self.kind, RunEventKind):
            raise ValueError("kind must be a RunEventKind")
        body = copy_json_object(self.payload)
        required, optional = EVENT_PAYLOAD_KEYS[self.kind]
        keys = set(body)
        if not required <= keys or keys - required - optional:
            raise ValueError(f"{self.kind.value} payload keys do not match the protocol")
        object.__setattr__(self, "payload", body)

    def to_wire(self) -> dict[str, Any]:
        return {"id": self.id, "seq": self.seq, "kind": self.kind.value,
                "payload": dict(self.payload), "at_ms": self.at_ms}


class SteerHow(StrEnum):
    NEXT_STEP = "next_step"   # injected before the next model call
    QUEUE = "queue"           # held until the current turn ends
    INTERRUPT = "interrupt"   # cancels the current step, then injected


class SteerStatus(StrEnum):
    SENT = "sent"
    QUEUED = "queued"
    INTERRUPTED = "interrupted"
    APPLIED = "applied"
    DROPPED = "dropped"       # the run ended before the note could land


class QuestionChoice(StrEnum):
    """Answers to a run's own question (today: "Budget reached")."""

    CONTINUE = "Continue"
    STOP = "Stop"


__all__ = [
    "BudgetLimit", "CheckpointRef", "DEFAULT_WORKSPACE_ID", "EVENT_PAYLOAD_KEYS",
    "MAX_PINNED_RULES", "MAX_RULE_CHARS", "MAX_SKILLS", "MAX_STEER_CHARS", "MAX_TASK_CHARS",
    "PinnedRule", "QuestionChoice", "RunBudget", "RunEvent", "RunEventKind", "RunId",
    "RunSnapshot", "RunSpec", "RunState", "SKILL_MODES", "SteerHow", "SteerStatus", "is_run_id",
]
