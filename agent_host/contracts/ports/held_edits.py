"""Best-of-N with real edits (power features Session 3, landing 2).

Each variant edits only its own clone (a held workspace in Session 5's clone-and-land). Core
reads what a variant changed, lands the owner's chosen variant and discards the rest through
``HeldEditsPort``; the shell adapter implements it on the workspace registry and the lander.
"""

from __future__ import annotations

from collections.abc import Awaitable, Callable, Mapping
from typing import Any, Protocol

from agent_host.contracts.types.held_edits import (  # noqa: F401  (re-exported)
    HeldChange, HeldChangeKind, HeldDiff, HeldLanding, held_workspace_id,
)

SendShellEvent = Callable[[str, Mapping[str, Any]], Awaitable[bool]]


class HeldEditsPort(Protocol):
    def available(self) -> bool:
        """Variants can edit their own copies here (the agent's environment is on)."""
        ...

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
