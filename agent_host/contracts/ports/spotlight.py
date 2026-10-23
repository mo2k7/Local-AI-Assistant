"""System search boundary; callers still validate every returned path."""

from collections.abc import Sequence
from pathlib import Path
from typing import Protocol


class SpotlightPort(Protocol):
    async def query(self, text: str, roots: Sequence[Path], limit: int) -> list[Path]: ...
