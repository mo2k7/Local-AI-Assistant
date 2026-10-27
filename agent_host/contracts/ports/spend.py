"""Daily spend cap ports (power features Session 3).

``SpendStorePort`` persists today's total and the owner's limit. ``SpendGatePort`` is what
the run manager (Session 1) asks before every model call: when ``check().allowed`` is
False, the run waits on the owner ("Daily limit reached: Continue / Stop").
"""

from __future__ import annotations

from dataclasses import dataclass
from typing import Protocol

from agent_host.contracts.types.mission import HelperCaps, SpendCheck


@dataclass(frozen=True)
class SpendState:
    day: str                  # local calendar day of ``spent_usd``
    spent_usd: float
    estimated: bool
    limit_usd: float | None


class SpendStorePort(Protocol):
    def load(self) -> SpendState | None:
        """None when nothing is stored. Raises ``AdapterError`` on unreadable data."""
        ...

    def save(self, state: SpendState) -> None:
        """Atomic. Raises ``AdapterError``."""
        ...

    def quarantine(self) -> None:
        """Move an unreadable file aside so the next save starts clean. Never raises."""
        ...


class SpendGatePort(Protocol):
    def check(self) -> SpendCheck: ...


class HelperCapsStorePort(Protocol):
    def load(self) -> HelperCaps | None:
        """None when nothing is stored. Raises ``AdapterError`` on unreadable data."""
        ...

    def save(self, caps: HelperCaps) -> None: ...

    def quarantine(self) -> None: ...
