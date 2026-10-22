"""Opaque encrypted progress storage. Callers never choose filesystem paths."""

from typing import Protocol


class ComputerCheckpoints(Protocol):
    def save(self, checkpoint_id: str, payload: dict[str, object]) -> None: ...

    def load(self, checkpoint_id: str) -> dict[str, object]: ...
