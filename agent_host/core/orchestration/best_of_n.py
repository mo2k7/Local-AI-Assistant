"""Best-of-N: run one task 2-4 ways, compare, keep the best.

Variants run in Plan mode, so they are write-free: read-only commands only, and any change
is proposed, never applied. Each variant gets a labelled approach note (Direct, Thorough,
Cautious, Inventive by default) and may use its own model. Choosing a winner stops every
other live variant first, then hands the winner to the lander exactly once. Until the VM's
clone-and-land exists, the lander lets the winner act under the normal approval cards.

With real edits (landing 2) the variants run in the group's own mode, each held: it changes
files only in its own clone (``HeldEditsPort``), never in a Read Only workspace. Choosing
stops every variant (the winner too, so its copy can't change), lands the winner's changes
only if they are still exactly what the owner reviewed (the diff's digest), then discards
the others and checks their copies are gone.
"""

from __future__ import annotations

import asyncio
import re
import uuid
from collections.abc import Awaitable, Callable, Sequence
from dataclasses import dataclass, field, replace
from typing import Final, Protocol

from agent_host.contracts.ports.clock import Clock
from agent_host.contracts.ports.held_edits import HeldEditsPort, SendShellEvent
from agent_host.contracts.ports.runs import RunEndedError, RunManagerPort, RunNotFoundError
from agent_host.contracts.ports.spend import SpendGatePort
from agent_host.contracts.ports.variant_lander import VariantLanderPort
from agent_host.contracts.types.agent_environment import AccessMode
from agent_host.contracts.types.domain import ExecutionMode
from agent_host.contracts.types.held_edits import HeldDiff, HeldLanding, held_workspace_id
from agent_host.contracts.types.errors import AdapterError, SpendLimitReachedError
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
#: How long choosing waits for the app to remove the losing copies before reporting any left.
DISCARD_WAIT_S: Final = 10.0
STOP_WAIT_S: Final = 10.0
_NOT_READY: Final = frozenset({RunState.QUEUED, RunState.WORKING, RunState.PAUSED})


class ModeSource(Protocol):
    """Where the owner's chosen access mode of a workspace comes from (``AccessModes``)."""

    def mode_for(self, workspace_id: str) -> AccessMode | None: ...


class GroupNotFoundError(LookupError):
    """No best-of-N group has this id (or it was evicted)."""


def is_group_id(value: object) -> bool:
    return isinstance(value, str) and bool(_GROUP_ID.fullmatch(value))


def variant_task(task: str, letter: str, approach: Approach, n: int, *,
                 edits: bool = False) -> str:
    landing = ("Make the changes only in your own copy of the files; they reach the real folder "
               "only if the owner picks this variant." if edits else
               "Propose your result; changes are applied only if the owner picks this variant.")
    suffix = (f"\n\n[Best-of-{n} variant {letter} · {approach.value.title()}] "
              f"{NOTES[approach]} {landing}")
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
    edits: bool = False
    landing: HeldLanding | None = None
    clones_left: int = 0
    review_candidate: RunId | None = None
    lock: asyncio.Lock = field(default_factory=asyncio.Lock)


class BestOfN:
    def __init__(self, runs: RunManagerPort, spend: SpendGatePort, lander: VariantLanderPort,
                 facts: RunFactsBook, clock: Clock, *, held: HeldEditsPort | None = None,
                 access: ModeSource | None = None,
                 on_discarded: Callable[[str, tuple[str, ...]], Awaitable[None]] | None = None,
                 discard_wait_s: float = DISCARD_WAIT_S) -> None:
        self._runs, self._spend, self._lander = runs, spend, lander
        self._facts, self._clock = facts, clock
        self._held, self._access = held, access
        self._on_discarded, self._discard_wait_s = on_discarded, discard_wait_s
        self._groups: dict[str, _Group] = {}
        self._by_run: dict[str, tuple[str, str]] = {}
        self._eviction_lock = asyncio.Lock()

    # -- starting ---------------------------------------------------------------------------

    async def start(self, spec: RunSpec, n: int, *,
                    approaches: Sequence[Approach] | None = None,
                    models: Sequence[str | None] | None = None,
                    client: object | None = None, edits: bool = False) -> BestOfGroup:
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
        if edits:
            if self._held is None or not self._held.available():
                raise ValueError("edits_unavailable")
            if self._access is not None and \
                    self._access.mode_for(spec.workspace_id) == AccessMode.READ_ONLY:
                raise ValueError("read_only")
        check = self._spend.check()
        if not check.allowed:
            raise SpendLimitReachedError(check.status.spent_usd, check.status.limit_usd or 0.0)
        group_id = "bestof-" + uuid.uuid4().hex
        variants: list[BestOfVariant] = []
        try:
            for letter, approach, model in zip(LETTERS, chosen_approaches, chosen_models):
                variant_spec = replace(
                    spec, task=variant_task(spec.task, letter, approach, n, edits=edits),
                    mode=spec.mode if edits else ExecutionMode.PLAN, held_edits=edits,
                    model=model or spec.model)
                run_id = await self._runs.start(variant_spec, client=client)
                variants.append(BestOfVariant(run_id, letter, approach, variant_spec.model))
        except BaseException:
            for variant in variants:
                await self._stop_quietly(variant.run_id, wait=edits)
            if edits and variants:
                await self._discard(group_id, variants)
            raise
        group = _Group(group_id, spec, tuple(variants),
                       self._clock.wall_ms(), edits=edits)
        self._groups[group.group_id] = group
        for variant in variants:
            self._by_run[variant.run_id] = (group.group_id, variant.label)
        await self._evict()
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

    def diff(self, group_id: str, run_id: str) -> HeldDiff:
        """What one variant changed in its own copy."""
        group = self._group(group_id)
        if not group.edits or self._held is None:
            raise ValueError("not_edits")
        if run_id not in {v.run_id for v in group.variants}:
            raise ValueError("not_in_group")
        return self._held.diff(held_workspace_id(run_id))

    # -- choosing ---------------------------------------------------------------------------

    async def choose(self, group_id: str, run_id: str, *,
                     client: object | None = None, expected_digest: str | None = None,
                     send: SendShellEvent | None = None) -> BestOfGroup:
        group = self._group(group_id)
        if group.edits:
            return await self._choose_edits(group, run_id, expected_digest, send)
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

    async def _choose_edits(self, group: _Group, run_id: str, expected_digest: str | None,
                            send: SendShellEvent | None) -> BestOfGroup:
        assert self._held is not None
        async with group.lock:
            if group.chosen is not None:
                if group.chosen == run_id:
                    return self._view(group)
                raise ValueError("already_chosen")
            if group.cancelled:
                raise ValueError("cancelled")
            if run_id not in {v.run_id for v in group.variants}:
                raise ValueError("not_in_group")
            if not expected_digest:
                raise ValueError("review_first")
            candidate = RunId(run_id)
            state = self._runs.get(candidate).state
            if state is not RunState.STOPPED or candidate != group.review_candidate:
                self._ready(state)
            group.review_candidate = candidate
            for variant in group.variants:   # every one, the winner too: no copy may change
                await self._stop_quietly(variant.run_id, wait=True)
            winner = self._runs.get(RunId(run_id))
            landing = await self._held.release(
                held_workspace_id(run_id), task_id=winner.task_id or held_workspace_id(run_id),
                run_id=run_id, request_id=run_id, session_id=self._runs.session_of(winner.id) or "",
                send=send, expected_digest=expected_digest)
            group.chosen, group.landing = RunId(run_id), landing
            # Every copy goes, the winner's too now its changes are in the real folder (the
            # app would keep a held copy pinned); clones_left counts the others' still there.
            clones = await self._discard(group.group_id, group.variants)
            group.clones_left = len(await self._wait_gone(clones))
            return self._view(group)

    async def _wait_gone(self, clones: tuple[str, ...]) -> tuple[str, ...]:
        """The app removes the losing copies; wait a little, then report any still there."""
        assert self._held is not None
        deadline = asyncio.get_running_loop().time() + self._discard_wait_s
        left = self._held.remaining(clones)
        while left and asyncio.get_running_loop().time() < deadline:
            await asyncio.sleep(0.05)
            left = self._held.remaining(left)
        return left

    async def cancel(self, group_id: str) -> BestOfGroup:
        group = self._group(group_id)
        async with group.lock:
            if group.chosen is None and not group.cancelled:
                for variant in group.variants:
                    await self._stop_quietly(variant.run_id, wait=group.edits)
                if group.edits:   # nothing lands: every copy goes
                    await self._discard(group.group_id, group.variants)
                group.cancelled = True
            return self._view(group)

    async def _discard(self, group_id: str, variants: Sequence[BestOfVariant]) -> tuple[str, ...]:
        """Release the copies and notify the app, which owns their disk cleanup."""
        if self._held is None:
            return ()
        losers = tuple(held_workspace_id(v.run_id) for v in variants)
        clones = tuple(c for ws in losers for c in self._held.discard(ws))
        if self._on_discarded is not None and losers:
            await self._on_discarded(group_id, losers)
        return clones

    # -- internals --------------------------------------------------------------------------

    @staticmethod
    def _ready(state: RunState) -> None:
        if state in _NOT_READY:
            raise ValueError("variant_not_ready")
        if state not in _READY:
            raise ValueError("variant_failed")

    async def _stop_quietly(self, run_id: RunId, *, wait: bool = False) -> None:
        try:
            snap = self._runs.get(run_id)
            if not snap.state.is_terminal:
                snap = await self._runs.stop(run_id)
            if wait and not snap.state.is_terminal:
                # Stop can return as soon as the executor acknowledges the request.
                async with asyncio.timeout(STOP_WAIT_S):
                    async for _ in self._runs.subscribe(run_id, from_seq=snap.last_seq):
                        if self._runs.get(run_id).state.is_terminal:
                            break
                if not self._runs.get(run_id).state.is_terminal:
                    raise TimeoutError
        except TimeoutError:
            raise AdapterError("a version is still stopping; try again once it stops",
                               source="best_of_n") from None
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
            follow_up_run_id=group.follow_up, created_ms=group.created_ms, edits=group.edits,
            landing=group.landing, clones_left=group.clones_left)

    async def _evict(self) -> None:
        async with self._eviction_lock:
            while len(self._groups) > MAX_GROUPS:
                finished = [gid for gid, g in self._groups.items()
                            if g.chosen is not None or g.cancelled]
                victim = finished[0] if finished else next(iter(self._groups))
                group = self._groups[victim]
                if group.chosen is None and not group.cancelled:
                    # Stop an open group's runs before releasing their copies.
                    await self.cancel(victim)
                self._groups.pop(victim)
                for variant in group.variants:
                    self._by_run.pop(variant.run_id, None)
