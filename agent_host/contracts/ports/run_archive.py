"""The run index and the conversation reader (power features Session 3, item 1).

A run's report and comparison outlive the run manager's memory (a restart, or a run pushed out
of the facts window): ``RunArchivePort`` keeps each ended run's ids and numbers, and
``RunConversationPort`` reads its task, answer and steps back from its own prompts in the
encrypted conversation store.
"""

from __future__ import annotations

from dataclasses import dataclass
from typing import Protocol

from agent_host.contracts.types.mission import ArchivedRun
from agent_host.contracts.types.runs import RunId


@dataclass(frozen=True)
class RunConversation:
    task: str                     # the run's first prompt
    answer: str                   # its last answer, at most 64,000 characters
    answer_truncated: bool
    steps: tuple[str, ...]        # the tools it ran, in order (at most 200)


class RunArchivePort(Protocol):
    def record(self, run: ArchivedRun) -> None:
        """Keep (or replace) one run: when first seen, and again when it ends. Raises
        ``AdapterError``."""
        ...

    def get(self, run_id: RunId) -> ArchivedRun | None: ...

    def all(self) -> tuple[ArchivedRun, ...]:
        """Every kept run, oldest first."""
        ...

    def children_of(self, run_id: RunId) -> tuple[ArchivedRun, ...]:
        """The runs this run started as agents, oldest first."""
        ...


class RunConversationPort(Protocol):
    def read(self, session_id: str, run_id: RunId) -> RunConversation | None:
        """This run's own prompts in that session, or None when none are kept. Raises
        ``AdapterError``."""
        ...
