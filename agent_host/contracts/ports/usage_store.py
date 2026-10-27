"""The usage ledger's store (Session 6): ``<state>/usage/usage.json``, counts only."""

from __future__ import annotations

from typing import Protocol

from agent_host.contracts.types.usage_ledger import UsageLedgerState


class UsageStorePort(Protocol):
    def load(self) -> UsageLedgerState | None:
        """None when nothing is stored. Raises ``AdapterError`` on unreadable data."""
        ...

    def save(self, state: UsageLedgerState) -> None:
        """Atomic. Raises ``AdapterError``."""
        ...

    def quarantine(self) -> None:
        """Move an unreadable file aside so the next save starts clean. Never raises."""
        ...
