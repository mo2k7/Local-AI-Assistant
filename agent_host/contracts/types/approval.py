"""Owner approval for one consequential tool action (shared by every tool that asks).

A tool builds an ``ApprovalRequest`` describing exactly what will happen and awaits an
``ApprovalRequester`` (bound to the current prompt by the orchestrator). Anything other
than an explicit, valid owner answer is ``"deny"``.
"""

from __future__ import annotations

import asyncio
import contextvars
from contextlib import contextmanager
from collections.abc import Awaitable, Callable, Iterator
from dataclasses import dataclass
from agent_host.contracts.ports.clock import Clock
from typing import Final, Literal, get_args

Risk = Literal["low", "medium", "high"]
ApprovalDecision = Literal["once", "always", "deny"]
DECISIONS: frozenset[str] = frozenset(get_args(ApprovalDecision))


@dataclass(frozen=True)
class ApprovalRequest:
    tool: str  # "shell" | "files" | ...
    title: str  # one line, e.g. "Run command"
    detail: str  # exact command or change list; never truncated
    reasons: tuple[str, ...]  # e.g. ("network", "writes outside allowed folders: /opt/x")
    risk: Risk
    offers_always: bool
    requires_owner_auth: bool  # Touch ID or the login password

    def __post_init__(self) -> None:
        if self.risk not in get_args(Risk):
            raise ValueError(f"Unknown approval risk: {self.risk!r}")
        if not self.tool or not self.title or not self.detail:
            raise ValueError("An approval request needs a tool, a title and a detail")


ApprovalRequester = Callable[[ApprovalRequest], Awaitable[ApprovalDecision]]


@dataclass(frozen=True)
class PermissionClass:
    """How a ``request_permission`` call for one tool is classified.

    ``action_class`` scopes a session grant (a grant for ``files.read`` never covers
    ``files.apply``); ``required=False`` means no permission prompt is needed at all.
    ``deferred=True`` means the tool asks the owner itself, on its own approval card,
    when it runs: ``request_permission`` is answered without a card and stores no grant.
    """

    action_class: str = "default"
    required: bool = True
    deferred: bool = False
    # What to tell the model about how this action is actually gated (optional).
    note: str = ""


def grant_key(tool: str, permission: PermissionClass) -> str:
    """Session-grant key; ``"default"`` keeps the historical per-tool key."""
    if permission.action_class == "default":
        return tool
    return f"{tool}:{permission.action_class}"


APPROVAL_TIMEOUT_ENV: Final = "AI_AGENT_APPROVAL_TIMEOUT_S"
APPROVAL_TIMEOUT_DEFAULT_S: Final = 120.0
APPROVAL_TIMEOUT_MIN_S: Final = 30.0
APPROVAL_TIMEOUT_MAX_S: Final = 600.0

# Keys only the host may put in a card's arguments (Ruling 21, generalised; P1-D6).
# Reserved and stripped from model arguments from P1 on, before any phase sends them:
# action_id (P4), digest / preapproved / via (P5, requested by P5), ref (P7, requested by
# P7); task_id stays reserved. plan_id is NOT a host key: it is a real files-apply argument.
HOST_CARD_KEYS: Final[frozenset[str]] = frozenset(
    {"approval_id", "expires_at_ms", "timeout_ms", "task_id", "action_id",
     "digest", "preapproved", "via", "ref"}
)

ApprovalResolution = Literal["once", "always", "deny", "timedOut", "disconnected", "undelivered"]
ApprovalVia = Literal["card", "stop", "host", "plan_review"]
RESOLUTIONS: frozenset[str] = frozenset(get_args(ApprovalResolution))
VIAS: frozenset[str] = frozenset(get_args(ApprovalVia))


@dataclass(frozen=True)
class ApprovalOutcome:
    """How one T0 card ended. Built by the host only; never from model or app text.

    ``decision`` is the effective resolution (after ``_decide``), not what the app asked for.
    Ids, enums and integers only: never the title, detail, command or reasons.
    """

    approval_id: str          # "approval-<uuid4>"
    request_id: str           # the prompt's request id (envelope id); task_id comes in P2
    tool: str                 # ApprovalRequest.tool
    decision: ApprovalResolution
    via: ApprovalVia
    owner_authenticated: bool # True only when decision is once/always and the answer carried it
    at_ms: int                # wall clock at resolution (Clock.wall_ms)
    waited_ms: int            # monotonic ms from the deadline computation to resolution
    timeout_ms: int           # the window this card had
    rule_id: str | None = None  # P4 (requested by P4): the "always" rule saved or found

    def __post_init__(self) -> None:
        if not self.approval_id.startswith("approval-") or len(self.approval_id) > 64:
            raise ValueError("approval_id must be an 'approval-' id")
        if self.decision not in RESOLUTIONS:
            raise ValueError(f"Unknown approval resolution: {self.decision!r}")
        if self.via not in VIAS:
            raise ValueError(f"Unknown approval via: {self.via!r}")
        for name in ("at_ms", "waited_ms", "timeout_ms"):
            value = getattr(self, name)
            if isinstance(value, bool) or not isinstance(value, int) or value < 0:
                raise ValueError(f"{name} must be an int >= 0")
        if self.decision in ("once", "always") and self.via not in ("card", "plan_review"):
            raise ValueError("Only the owner (card or plan review) can approve")
        if self.decision in ("timedOut", "disconnected", "undelivered") and self.via != "host":
            raise ValueError("Host resolutions must say via='host'")
        if self.via == "stop" and self.decision != "deny":
            raise ValueError("Stop always denies")
        if self.owner_authenticated and self.decision not in ("once", "always"):
            raise ValueError("owner_authenticated is recorded only on an approval")
        if self.rule_id is not None and self.decision != "always":
            raise ValueError("rule_id is set only on an always answer")

    @property
    def effective(self) -> ApprovalDecision:
        """What the tool receives: ``once``/``always`` as decided, anything else ``deny``."""
        return self.decision if self.decision in ("once", "always") else "deny"  # type: ignore[return-value]

    def to_wire(self) -> dict[str, object]:
        """``approval.resolved`` payload minus ``task_seq`` and ``task_id`` (added by the
        bridge in P1, by P2's ``TaskJournal.emit`` from P2 on). ``rule_id`` only when set (P4)."""
        wire: dict[str, object] = {"approval_id": self.approval_id, "decision": self.decision,
                                   "via": self.via, "at_ms": self.at_ms}
        if self.rule_id is not None:
            wire["rule_id"] = self.rule_id
        return wire

    def to_audit(self, *, risk: str) -> dict[str, object]:
        """The ``approval_resolved`` audit record (D-22: ids, enums, numbers only)."""
        return {"approval_id": self.approval_id, "request_id": self.request_id,
                "tool": self.tool, "risk": risk, "decision": self.decision, "via": self.via,
                "owner_authenticated": self.owner_authenticated,
                "waited_ms": self.waited_ms, "timeout_ms": self.timeout_ms}


# P2's receipt hook. It also gets the request, because a receipt row needs the card's risk and
# host-built title (requested by P2).
ApprovalOutcomeSink = Callable[[ApprovalOutcome, ApprovalRequest], None]


_APPROVAL_WAIT_BUDGET: contextvars.ContextVar[list[int] | None] = contextvars.ContextVar(
    "approval_wait_budget", default=None,
)


@contextmanager
def approval_wait_budget() -> Iterator[None]:
    """M5: a shared 15-minute wait budget, scoped to exactly one prompt context."""
    token = _APPROVAL_WAIT_BUDGET.set([900_000])
    try:
        yield
    finally:
        _APPROVAL_WAIT_BUDGET.reset(token)


def current_approval_wait_budget() -> list[int] | None:
    return _APPROVAL_WAIT_BUDGET.get()


class ApprovalFuture(asyncio.Future[bool]):
    """Pending answer with a host-owned deadline, checked again by the IPC handler."""
    def __init__(self, *, clock: Clock, deadline_ms: int) -> None:
        super().__init__()
        self._approval_clock = clock
        self._approval_deadline_ms = deadline_ms

    @property
    def approval_expired(self) -> bool:
        return self._approval_clock.monotonic_ms() >= self._approval_deadline_ms
