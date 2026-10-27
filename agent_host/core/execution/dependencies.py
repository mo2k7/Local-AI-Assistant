"""DependencyIndex: transitive invalidation across records, results and procedures (Session 7,
spec §14, §16).

Owners (``record``, ``result``, ``procedure``) declare dependencies on keys (``record:<id>``,
``source:<hash>``, ``group:<id>``, ``taxonomy:<hash>``, ``scope:<wire>``, ``model:<id>``,
``tool:<name>``). ``invalidate(key)`` marks every owner that depends on the key and then everything
that depends on those owners, breadth first, once each. An owner whose dependency list was not
proven complete also depends on its whole scope (``scope:<wire>``), so any change there
invalidates it (broader invalidation when completeness is unknown).
"""

from __future__ import annotations

from collections import deque
from collections.abc import Callable, Mapping
from dataclasses import dataclass
from typing import Final

from agent_host.contracts.ports.memory_arch import DependencyStorePort

MAX_CASCADE: Final = 10_000

Invalidator = Callable[[str], bool]        # owner id -> True when it was valid and now isn't


@dataclass(frozen=True)
class InvalidationReport:
    key: str
    invalidated: tuple[tuple[str, str], ...]    # (owner kind, owner id), in cascade order

    @property
    def count(self) -> int:
        return len(self.invalidated)


class DependencyIndex:
    def __init__(self, deps: DependencyStorePort,
                 invalidators: Mapping[str, Invalidator]) -> None:
        self._deps, self._invalidators = deps, dict(invalidators)

    def register(self, owner_kind: str, invalidator: Invalidator) -> None:
        self._invalidators[owner_kind] = invalidator

    def invalidate(self, key: str) -> InvalidationReport:
        seen: set[tuple[str, str]] = set()
        order: list[tuple[str, str]] = []
        queue = deque([key])
        while queue and len(order) < MAX_CASCADE:
            current = queue.popleft()
            for owner_kind, owner_id, _dep in self._deps.dependents_of(current):
                marker = (owner_kind, owner_id)
                if marker in seen:
                    continue
                seen.add(marker)
                invalidator = self._invalidators.get(owner_kind)
                if invalidator is not None and invalidator(owner_id):
                    order.append(marker)
                queue.append(f"{owner_kind}:{owner_id}")    # whoever depends on it, next
        return InvalidationReport(key, tuple(order))

    def count(self, key: str) -> int:
        """``KnowledgeService``'s ``invalidate`` callback shape."""
        return self.invalidate(key).count
