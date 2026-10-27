"""Where the Inbox survives a restart (Session 2). ``agent_host/adapters/background/``."""

from __future__ import annotations

from typing import Protocol

from agent_host.contracts.types.inbox import InboxSnapshot


class InboxStorePort(Protocol):
    def load(self) -> InboxSnapshot:
        """The saved Inbox; an empty one when missing or damaged."""
        ...

    def save(self, snapshot: InboxSnapshot) -> None: ...
