"""How a run's work is carried out: the seam between the RunManager and the agent loop."""

from __future__ import annotations

from dataclasses import dataclass
from typing import TYPE_CHECKING, Final, Protocol

from agent_host.contracts.types.runs import RunState

if TYPE_CHECKING:
    from agent_host.core.runs.run_manager import RunHandle


# A stop the owner didn't ask for (the backend shut down or restarted under a working agent):
# never "Stopped by you". The run can be resumed.
RESTARTED_REASON: Final = "Stopped when the agent restarted"
RESTORED_REASON: Final = "The app closed while this agent was working"


@dataclass(frozen=True)
class RunOutcome:
    """How one execution of a run ended. ``requeue``: the backend was busy, try again later."""

    state: RunState
    reason: str = ""
    error: str | None = None
    sentence: str | None = None
    requeue: bool = False


class RunExecutor(Protocol):
    async def execute(self, run: RunHandle) -> RunOutcome:
        """Work on the run until it ends; never raises for an ordinary failure."""
        ...

    async def stop(self, run: RunHandle) -> None:
        """Stop the run's current execution through the existing Stop path."""
        ...
