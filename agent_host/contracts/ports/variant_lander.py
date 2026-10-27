"""How a chosen best-of-N variant's result reaches the real folder (Session 3).

Today (``FollowUpLander``): variants ran write-free, so the winner acts under the normal
approval cards — its pending plan card if it is waiting on one, else a follow-up run that
carries out its approach. With the VM's clone-and-land, a lander lands the winner's clone.
"""

from __future__ import annotations

from typing import Protocol

from agent_host.contracts.types.mission import BestOfGroup, LandResult
from agent_host.contracts.types.runs import RunSnapshot, RunSpec


class VariantLanderPort(Protocol):
    async def land(self, group: BestOfGroup, original: RunSpec, winner: RunSnapshot,
                   answer: str, *, client: object | None = None) -> LandResult:
        """Called once per group, after every other variant has been stopped."""
        ...
