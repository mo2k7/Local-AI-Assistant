"""Owner approval for one consequential tool action (shared by every tool that asks).

A tool builds an ``ApprovalRequest`` describing exactly what will happen and awaits an
``ApprovalRequester`` (bound to the current prompt by the orchestrator). Anything other
than an explicit, valid owner answer is ``"deny"``.
"""

from __future__ import annotations

from collections.abc import Awaitable, Callable
from dataclasses import dataclass
from typing import Literal, get_args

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
