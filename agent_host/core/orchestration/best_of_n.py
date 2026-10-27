"""Best-of-N: run one task 2-4 ways, compare, keep the best.

Variants run in Plan mode, so they are write-free: read-only commands only, and any change
is proposed, never applied. Each variant gets a labelled approach note (Direct, Thorough,
Cautious, Inventive by default) and may use its own model. Choosing a winner stops every
other live variant first, then hands the winner to the lander exactly once. Until the VM's
clone-and-land exists, the lander lets the winner act under the normal approval cards.
"""

from __future__ import annotations

import asyncio
import re
import uuid
from collections.abc import Sequence
from dataclasses import dataclass, field, replace
from typing import Final

from agent_host.contracts.ports.clock import Clock
from agent_host.contracts.ports.runs import RunEndedError, RunManagerPort, RunNotFoundError
from agent_host.contracts.ports.spend import SpendGatePort
from agent_host.contracts.ports.variant_lander import VariantLanderPort
from agent_host.contracts.types.domain import ExecutionMode
from agent_host.contracts.types.errors import SpendLimitReachedError
from agent_host.contracts.types.mission import (
    Approach, BestOfGroup, BestOfState, BestOfVariant, RunComparison,
)
from agent_host.contracts.types.runs import MAX_TASK_CHARS, RunId, RunSpec, RunState
from agent_host.core.mission.compare import compare_runs
from agent_host.core.mission.facts import RunFactsBook

MIN_VARIANTS: Final = 2
MAX_VARIANTS: Final = 4
MAX_GROUPS: Final = 50
LETTERS: Final = "ABCD"
DEFAULT_APPROACHES: Final = (Approach.DIRECT, Approach.THOROUGH, Approach.CAUTIOUS,
                             Approach.INVENTIVE)
NOTES: Final = {
    Approach.DIRECT: "Take the most direct route to a correct result.",
    Approach.THOROUGH: "Be thorough: check edge cases and verify the result before you answer.",
    Approach.CAUTIOUS: ("Be cautious: prefer the smallest, safest change and say what you "
                        "would leave alone."),
    Approach.INVENTIVE: ("Try a different approach from the obvious one and say why it could "
                         "be better."),
}
_GROUP_ID: Final = re.compile(r"^bestof-[0-9a-f]{32}$")
_READY: Final = frozenset({RunState.DONE, RunState.NEEDS_YOU})
_NOT_READY: Final = frozenset({RunState.QUEUED, RunState.WORKING, RunState.PAUSED})


class GroupNotFoundError(LookupError):
    """No best-of-N group has this id (or it was evicted)."""


def is_group_id(value: object) -> bool:
    return isinstance(value, str) and bool(_GROUP_ID.fullmatch(value))


def variant_task(task: str, letter: str, approach: Approach, n: int) -> str:
    suffix = (f"\n\n[Best-of-{n} variant {letter} · {approach.value.title()}] "
              f"{NOTES[approach]} Propose your result; changes are applied only if the owner "
              "picks this variant.")
    return task[:MAX_TASK_CHARS - len(suffix)] + suffix


@dataclass
class _Group:
    group_id: str
    spec: RunSpec
    variants: tuple[BestOfVariant, ...]
    created_ms: int
    chosen: RunId | None = None
    follow_up: RunId | None = None
    cancelled: bool = False
    lock: asyncio.Lock = field(default_factory=asyncio.Lock)


class BestOfN:
    def __init__(self, runs: RunManagerPort, spend: SpendGatePort, lander: VariantLanderPort,
                 facts: RunFactsBook, clock: Clock) -> None:
        self._runs, self._spend, self._lander = runs, spend, lander
        self._facts, self._clock = facts, clock
        self._groups: dict[str, _Group] = {}
        self._by_run: dict[str, tuple[str, str]] = {}

    # -- starting ---------------------------------------------------------------------------

    async def start(self, spec: RunSpec, n: int, *,
                    approaches: Sequence[Approach] | None = None,
                    models: Sequence[str | None] | None = None,
                    client: object | None = None) -> BestOfGroup:
        if isinstance(n, bool) or not isinstance(n, int) \
                or not MIN_VARIANTS <= n <= MAX_VARIANTS:
            raise ValueError(f"n must be {MIN_VARIANTS} to {MAX_VARIANTS}")
        if spec.mode is ExecutionMode.PLAN:
            raise ValueError("variants already plan; pick direct or teacher for the winner")
        chosen_approaches = tuple(approaches) if approaches is not None \
            else DEFAULT_APPROACHES[:n]
        chosen_models = tuple(models) if models is not None else (None,) * n
        if len(chosen_approaches) != n or len(chosen_models) != n:
            raise ValueError("approaches and models must list one entry per variant")
        if not all(isinstance(a, Approach) for a in chosen_approaches):
            raise ValueError("unknown approach")
        check = self._spend.check()
        if not check.allowed:
            raise SpendLimitReachedError(check.status.spent_usd, check.status.limit_usd or 0.0)
        variants: list[BestOfVariant] = []
        try:
            for letter, approach, model in zip(LETTERS, chosen_approaches, chosen_models):
                variant_spec = replace(spec, task=variant_task(spec.task, letter, approach, n),
                                       mode=ExecutionMode.PLAN, model=model or spec.model)
                run_id = await self._runs.start(variant_spec, client=client)
                variants.append(BestOfVariant(run_id, letter, approach, variant_spec.model))
        except BaseException:
            for variant in variants:
                await self._stop_quietly(variant.run_id)
            raise
        group = _Group("bestof-" + uuid.uuid4().hex, spec, tuple(variants),
                       self._clock.wall_ms())
        self._groups[group.group_id] = group
        for variant in variants:
            self._by_run[variant.run_id] = (group.group_id, variant.label)
        self._evict()
        return self._view(group)

    # -- reading ----------------------------------------------------------------------------

    def get(self, group_id: str) -> BestOfGroup:
        return self._view(self._group(group_id))

    def list(self) -> list[BestOfGroup]:
        return [self._view(group) for group in self._groups.values()]

    def group_of(self, run_id: str) -> tuple[str, str] | None:
        return self._by_run.get(run_id)

    def compare(self, group_id: str) -> tuple[RunComparison, ...]:
        group = self._group(group_id)
        sides = []
        for variant in group.variants:
            try:
                snap = self._runs.get(variant.run_id)
            except RunNotFoundError:
                continue
            sides.append((snap, self._facts.get(variant.run_id), None))
        return tuple(compare_runs(sides[0], other) for other in sides[1:])

    # -- choosing ---------------------------------------------------------------------------

    async def choose(self, group_id: str, run_id: str, *,
                     client: object | None = None) -> BestOfGroup:
        group = self._group(group_id)
        async with group.lock:
            if group.chosen is not None:
                if group.chosen == run_id:
                    return self._view(group)
                raise ValueError("already_chosen")
            if group.cancelled:
                raise ValueError("cancelled")
            if run_id not in {v.run_id for v in group.variants}:
                raise ValueError("not_in_group")
            self._ready(self._runs.get(RunId(run_id)).state)
            for variant in group.variants:
                if variant.run_id != run_id:
                    await self._stop_quietly(variant.run_id)
            winner = self._runs.get(RunId(run_id))
            self._ready(winner.state)
            facts = self._facts.get(run_id)
            result = await self._lander.land(self._view(group), group.spec, winner,
                                             "" if facts is None else facts.answer,
                                             client=client)
            group.chosen = RunId(run_id)
            group.follow_up = result.run_id if result.kind == "follow_up" else None
            return self._view(group)

    async def cancel(self, group_id: str) -> BestOfGroup:
        group = self._group(group_id)
        async with group.lock:
            if group.chosen is None:
                group.cancelled = True
                for variant in group.variants:
                    await self._stop_quietly(variant.run_id)
            return self._view(group)

    # -- internals --------------------------------------------------------------------------

    @staticmethod
    def _ready(state: RunState) -> None:
        if state in _NOT_READY:
            raise ValueError("variant_not_ready")
        if state not in _READY:
            raise ValueError("variant_failed")

    async def _stop_quietly(self, run_id: RunId) -> None:
        try:
            snap = self._runs.get(run_id)
            if not snap.state.is_terminal:
                await self._runs.stop(run_id)
        except (RunNotFoundError, RunEndedError):
            pass

    def _group(self, group_id: str) -> _Group:
        group = self._groups.get(group_id)
        if group is None:
            raise GroupNotFoundError(group_id)
        return group

    def _state(self, group: _Group) -> BestOfState:
        if group.chosen is not None:
            return BestOfState.CHOSEN
        if group.cancelled:
            return BestOfState.CANCELLED
        for variant in group.variants:
            try:
                state = self._runs.get(variant.run_id).state
            except RunNotFoundError:
                continue
            if not state.is_terminal and state is not RunState.NEEDS_YOU:
                return BestOfState.RUNNING
        return BestOfState.COMPARING

    def _view(self, group: _Group) -> BestOfGroup:
        return BestOfGroup(
            group_id=group.group_id, task=group.spec.task,
            workspace_id=group.spec.workspace_id, mode=group.spec.mode,
            state=self._state(group), variants=group.variants, chosen_run_id=group.chosen,
            follow_up_run_id=group.follow_up, created_ms=group.created_ms)

    def _evict(self) -> None:
        while len(self._groups) > MAX_GROUPS:
            finished = [gid for gid, g in self._groups.items()
                        if g.chosen is not None or g.cancelled]
            victim = finished[0] if finished else next(iter(self._groups))
            for variant in self._groups.pop(victim).variants:
                self._by_run.pop(variant.run_id, None)
