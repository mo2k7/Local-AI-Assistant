"""Best-of-N with real edits: what a variant changed, and how its landing went
(power features Session 3, landing 2). Stdlib only."""

from __future__ import annotations

from dataclasses import dataclass
from typing import Any, Literal

HeldChangeKind = Literal["added", "changed", "deleted", "link"]


def held_workspace_id(run_id: str) -> str:
    """A held variant's workspace (its clone), named after the run so that every start of its
    prompt (a resume or rewind is ``<run id>.<n>``) edits the same copy."""
    return f"held-{run_id}"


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
