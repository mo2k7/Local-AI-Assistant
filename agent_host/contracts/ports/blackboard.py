"""The shared blackboard store: one Markdown page per workspace (power features Session 1)."""

from __future__ import annotations

from typing import Protocol


class BlackboardStore(Protocol):
    def read(self, workspace_id: str) -> str:
        """The page, or "" when nothing was posted yet."""
        ...

    def append(self, workspace_id: str, entry: str) -> int:
        """Add an entry; returns the page size in characters."""
        ...
