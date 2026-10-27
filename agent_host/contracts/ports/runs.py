"""The run manager port: start, watch, steer and stop agent runs (power features Session 1).

``agent_host/core/runs/run_manager.py`` implements it. Sessions 2 (background runs, Inbox) and 3
(mission control, orchestration) code against this Protocol, never against the class.
Event loop only. Wire: ``docs/runs-protocol.md``.
"""

from __future__ import annotations

from collections.abc import AsyncIterator
from typing import Protocol

from agent_host.contracts.types.runs import (
    PinnedRule, RunBudget, RunEvent, RunId, RunSnapshot, RunSpec, SteerHow,
)


class RunNotFoundError(LookupError):
    """No run has this id (or it was evicted after it ended)."""


class RunEndedError(RuntimeError):
    """The run already ended; the operation needs a live run."""


class TooManyRunsError(RuntimeError):
    """``run.start`` while the live-run limit is reached."""


class UnknownQuestionError(LookupError):
    """``answer`` for a question the run doesn't have open, or a choice it doesn't offer."""


class UnknownCheckpointError(LookupError):
    """``rewind`` to a checkpoint the run doesn't have."""


class RunManagerPort(Protocol):
    async def start(self, spec: RunSpec, *, client: object | None = None) -> RunId:
        """Admit a run. It starts ``queued`` and works once a run slot is free.

        ``client`` is the owner connection whose app runs the run's tools (shell, approval
        cards). A run that is not ``background`` stops when that client disconnects.
        """
        ...

    async def stop(self, run_id: RunId, *, reason: str = "Stopped by you") -> RunSnapshot:
        """Stop the run through the existing Stop path. Idempotent for ended runs."""
        ...

    def list(self) -> list[RunSnapshot]:
        """Every known run in start order (oldest first)."""
        ...

    def get(self, run_id: RunId) -> RunSnapshot:
        """Raises ``RunNotFoundError``."""
        ...

    def session_of(self, run_id: RunId) -> str | None:
        """The conversation session a run's prompts are kept in; None for an unknown run, or
        one that hasn't started a prompt yet. Never raises."""
        ...

    def subscribe(self, run_id: RunId, *, from_seq: int = 0) -> AsyncIterator[RunEvent]:
        """Replay this run's events after ``from_seq``, then follow it live.

        Ends after the run's ``finished`` event. Raises ``RunNotFoundError`` on first use.
        """
        ...

    def watch_all(self) -> AsyncIterator[RunEvent]:
        """Every run's live events (no replay), in emit order. Never ends by itself."""
        ...

    async def steer(self, run_id: RunId, text: str, how: SteerHow) -> str:
        """Aim a note at the run. Returns the steer id; ``steer_status`` events follow."""
        ...

    async def pin(self, run_id: RunId, text: str) -> PinnedRule:
        """Add a standing rule to every later model call of the run."""
        ...

    async def unpin(self, run_id: RunId, rule_id: str) -> None: ...

    async def rewind(self, run_id: RunId, checkpoint: str) -> RunSnapshot:
        """Undo the files changed after the checkpoint, cut the conversation back, resume."""
        ...

    async def resume(self, run_id: RunId) -> RunSnapshot:
        """A stopped or failed run goes on with its whole history (nothing undone).
        Raises ``ValueError`` for a run that is still going or finished."""
        ...

    async def pause(self, run_id: RunId) -> RunSnapshot:
        """Pause after this step: the run waits (``PAUSED``) at its next step boundary."""
        ...

    async def continue_run(self, run_id: RunId) -> RunSnapshot:
        """A paused run goes on. Raises ``ValueError`` for a run that isn't paused."""
        ...

    async def set_budget(self, run_id: RunId, budget: RunBudget) -> RunSnapshot:
        """Replace the caps. A run waiting on "Budget reached" resumes if now under them."""
        ...

    async def set_background(self, run_id: RunId, on: bool = True) -> RunSnapshot: ...

    async def answer(self, run_id: RunId, question_id: str, choice: str) -> None:
        """Answer the run's open question (``QuestionChoice``). Approvals use tool.confirm."""
        ...
