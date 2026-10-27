"""Best-of-N with real edits (power features Session 3, landing 2).

Each variant edits only its own clone (a held workspace in Session 5's clone-and-land). Core
reads what a variant changed, lands the owner's chosen variant and discards the rest through
``HeldEditsPort``; the shell adapter implements it on the workspace registry and the lander.
"""

from __future__ import annotations

from collections.abc import Awaitable, Callable, Mapping
from dataclasses import dataclass
from typing import Any, Literal, Protocol

HeldChangeKind = Literal["added", "changed", "deleted", "link"]


def held_workspace_id(run_id: str) -> str:
    """A held variant's workspace (its clone), named after the run so that every start of its
    prompt (a resume or rewind is ``<run id>.<n>``) edits the same copy."""
    return f"held-{run_id}"
SendShellEvent = Callable[[str, Mapping[str, Any]], Awaitable[bool]]


@dataclass(frozen=True)
class HeldChange:
    root: str
    relative: str
    kind: HeldChangeKind
    diff: str | None          # a unified text diff, when both sides are small UTF-8 text
    note: str | None = None   # why there is no diff ("binary or larger than 256 KB")

    def to_wire(self) -> dict[str, Any]:
        return {"root": self.root, "relative": self.relative, "kind": self.kind,
                "diff": self.diff, "note": self.note}


@dataclass(frozen=True)
class HeldDiff:
    changes: tuple[HeldChange, ...]
    digest: str               # sha256 over every path, kind and diff: what the owner reviewed
    truncated: bool           # more changes than are shown

    def to_wire(self) -> dict[str, Any]:
        return {"changes": [c.to_wire() for c in self.changes], "digest": self.digest,
                "truncated": self.truncated}


@dataclass(frozen=True)
class HeldLanding:
    landed: int
    refused: int
    conflicts: int
    undo_tokens: tuple[str, ...]
    summary: str

    def to_wire(self) -> dict[str, Any]:
        return {"landed": self.landed, "refused": self.refused, "conflicts": self.conflicts,
                "undo_tokens": list(self.undo_tokens), "summary": self.summary}


class HeldEditsPort(Protocol):
    def diff(self, workspace_id: str) -> HeldDiff:
        """What the variant changed in its copy. Raises ``AdapterError``."""
        ...

    async def release(self, workspace_id: str, *, task_id: str, run_id: str, request_id: str,
                      session_id: str, send: SendShellEvent | None,
                      expected_digest: str) -> HeldLanding:
        """Land the chosen variant's changes through the lander (audit and the
        ``shell.landed`` event included), only if they are still exactly what the owner
        reviewed (``expected_digest`` from ``diff``) and none were left unshown. Raises
        ``AdapterError``, landing nothing."""
        ...

    def discard(self, workspace_id: str) -> tuple[str, ...]:
        """Forget a losing variant's changes; returns its clone folders for the app to delete."""
        ...

    def remaining(self, clones: tuple[str, ...]) -> tuple[str, ...]:
        """Which of these clone folders still exist (under the app's workspaces folder)."""
        ...
