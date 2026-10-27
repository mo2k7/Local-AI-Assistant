"""Task-aware layout ports (power features Session 3)."""

from __future__ import annotations

from typing import Protocol

from agent_host.contracts.types.workspace_layout import LayoutIntent


class LayoutMemoryPort(Protocol):
    """The last layout used in each workspace. ``recall`` reads memory only (event loop
    safe); ``remember`` may write a file, so callers run it off the event loop."""

    def recall(self, workspace_id: str) -> LayoutIntent | None: ...

    def remember(self, workspace_id: str, intent: LayoutIntent) -> None:
        """Never raises: a failed write keeps the in-memory value."""
        ...


class LayoutHintPort(Protocol):
    async def hint(self, task: str) -> LayoutIntent | None:
        """A cheap model's guess for a task the rules couldn't place. Never raises."""
        ...
