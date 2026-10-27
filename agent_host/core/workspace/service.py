"""The layout service: one ``LayoutTracker`` per run, fed by the run manager's events.

A run's first event opens its layout: the workspace's remembered layout, else the task
rules, else chat (and a cheap model hint is asked in the background; it may replace the
first layout only if nothing else changed it). Tool calls feed the tracker (one vote per
call, on ``executing``). When a run ends, its final layout is remembered for its workspace.
Every change is published as ``run.layout``. Ended runs' layouts stay readable for
``keep_ended_ms`` or until ``max_trackers`` forces the oldest ended ones out.
"""

from __future__ import annotations

import asyncio
import logging
from collections.abc import Awaitable, Callable
from dataclasses import dataclass
from typing import Final

from agent_host.contracts.ports.clock import Clock
from agent_host.contracts.ports.layout import LayoutHintPort, LayoutMemoryPort
from agent_host.contracts.ports.runs import RunManagerPort, RunNotFoundError
from agent_host.contracts.types.runs import RunEvent, RunEventKind, RunState
from agent_host.contracts.types.workspace_layout import (
    LayoutIntent, LayoutReason, RunLayout, layout_for,
)
from agent_host.core.workspace.classifier import classify, intent_of_tool, signals_from_task
from agent_host.core.workspace.tracker import LayoutTracker

KEEP_ENDED_MS: Final = 10 * 60 * 1000
MAX_TRACKERS: Final = 256
HINT_TIMEOUT_S: Final = 2.0
_log = logging.getLogger(__name__)


@dataclass
class _Entry:
    tracker: LayoutTracker
    workspace_id: str
    ended_at_ms: int | None = None


class LayoutService:
    def __init__(self, runs: RunManagerPort, memory: LayoutMemoryPort,
                 hint: LayoutHintPort | None, publish: Callable[[RunLayout], Awaitable[None]],
                 *, clock: Clock, keep_ended_ms: int = KEEP_ENDED_MS,
                 max_trackers: int = MAX_TRACKERS, hint_timeout_s: float = HINT_TIMEOUT_S
                 ) -> None:
        self._runs, self._memory, self._hint, self._publish = runs, memory, hint, publish
        self._clock = clock
        self._keep_ended_ms, self._max = keep_ended_ms, max_trackers
        self._hint_timeout_s = hint_timeout_s
        self._entries: dict[str, _Entry] = {}
        self._background: set[asyncio.Task[None]] = set()

    # -- reading ----------------------------------------------------------------------------

    def get(self, run_id: str) -> RunLayout:
        entry = self._entries.get(run_id)
        if entry is None:
            raise RunNotFoundError(run_id)
        return entry.tracker.current

    async def layout(self, run_id: str) -> RunLayout:
        """The run's layout, opening it now if the run's first event hasn't arrived yet."""
        return (await self._require(run_id)).tracker.current

    def intent_of(self, run_id: str) -> LayoutIntent | None:
        entry = self._entries.get(run_id)
        return None if entry is None else entry.tracker.current.intent

    # -- run events -------------------------------------------------------------------------

    async def on_event(self, event: RunEvent) -> None:
        entry = self._entries.get(event.id) or await self._open(event.id)
        if entry is None:
            return
        if event.kind is RunEventKind.TOOL and event.payload.get("status") == "executing":
            intent = intent_of_tool(str(event.payload.get("name", "")),
                                    str(event.payload.get("summary", "")))
            await self._emit(entry.tracker.observe(intent))
        elif event.kind is RunEventKind.FINISHED or (
                event.kind is RunEventKind.STATE and _terminal(event.payload.get("state"))):
            self._end(entry)

    async def run(self, stop: asyncio.Event) -> None:
        """Consume ``watch_all`` until ``stop`` is set (standalone use; composition shares
        one pump between the mission services)."""
        async def pump() -> None:
            async for event in self._runs.watch_all():
                try:
                    await self.on_event(event)
                except Exception:
                    _log.exception("layout event failed")

        pumping, stopping = asyncio.create_task(pump()), asyncio.create_task(stop.wait())
        await asyncio.wait({pumping, stopping}, return_when=asyncio.FIRST_COMPLETED)
        for task in (pumping, stopping):
            task.cancel()
        await asyncio.gather(pumping, stopping, return_exceptions=True)

    # -- owner actions ----------------------------------------------------------------------

    async def pin(self, run_id: str) -> RunLayout:
        return await self._owner(run_id, lambda t: t.pin(), remember=True)

    async def unpin(self, run_id: str) -> RunLayout:
        return await self._owner(run_id, lambda t: t.unpin(), remember=False)

    async def choose(self, run_id: str, intent: LayoutIntent) -> RunLayout:
        return await self._owner(run_id, lambda t: t.choose(intent), remember=True)

    async def undo(self, run_id: str) -> RunLayout | None:
        entry = await self._require(run_id)
        layout = entry.tracker.undo()
        if layout is not None:
            await self._emit(layout)
            self._remember(entry.workspace_id, layout.intent)
        return layout

    async def settle(self) -> None:
        """Wait for background hints and memory writes (tests and shutdown).

        Only unfinished work is awaited: gather of all-done tasks never suspends, so waiting
        on a finished task whose ``discard`` callback hadn't run yet looped forever."""
        while pending := [task for task in self._background if not task.done()]:
            await asyncio.gather(*pending, return_exceptions=True)

    # -- internals --------------------------------------------------------------------------

    async def _owner(self, run_id: str, change: Callable[[LayoutTracker], RunLayout], *,
                     remember: bool) -> RunLayout:
        entry = await self._require(run_id)
        before = entry.tracker.current.layout_seq
        layout = change(entry.tracker)
        if layout.layout_seq != before:
            await self._emit(layout)
            if remember:
                self._remember(entry.workspace_id, layout.intent)
        return layout

    async def _require(self, run_id: str) -> _Entry:
        entry = self._entries.get(run_id) or await self._open(run_id)
        if entry is None:
            raise RunNotFoundError(run_id)
        return entry

    async def _open(self, run_id: str) -> _Entry | None:
        try:
            snap = self._runs.get(run_id)  # type: ignore[arg-type]
        except RunNotFoundError:
            return None
        spec = snap.spec
        remembered = self._memory.recall(spec.workspace_id)
        if remembered is not None:
            intent, reason = remembered, LayoutReason.REMEMBERED
        else:
            ruled = classify(signals_from_task(spec.task, spec.mode, spec.skill_mode))
            intent = ruled or LayoutIntent.CHAT
            reason = LayoutReason.CLASSIFIED if ruled else LayoutReason.DEFAULT
        tracker = LayoutTracker(run_id, layout_for(run_id, intent, reason=reason, pinned=False,
                                                   layout_seq=1, can_undo=False))
        entry = _Entry(tracker, spec.workspace_id)
        self._entries[run_id] = entry
        self._evict()
        await self._emit(tracker.current)
        if reason is LayoutReason.DEFAULT and self._hint is not None:
            self._spawn(self._apply_hint(run_id, spec.task))
        if snap.state.is_terminal:
            self._end(entry)
        return entry

    async def _apply_hint(self, run_id: str, task: str) -> None:
        assert self._hint is not None
        try:
            intent = await asyncio.wait_for(self._hint.hint(task), self._hint_timeout_s)
        except Exception:
            return
        entry = self._entries.get(run_id)
        if entry is None or intent is None:
            return
        await self._emit(entry.tracker.refine_initial(intent, LayoutReason.HINT))

    def _end(self, entry: _Entry) -> None:
        if entry.ended_at_ms is None:
            entry.ended_at_ms = self._clock.wall_ms()
            self._remember(entry.workspace_id, entry.tracker.current.intent)

    def _evict(self) -> None:
        now = self._clock.wall_ms()
        for run_id, entry in list(self._entries.items()):
            if entry.ended_at_ms is not None and now - entry.ended_at_ms > self._keep_ended_ms:
                del self._entries[run_id]
        if len(self._entries) <= self._max:
            return
        ended = sorted((e.ended_at_ms, run_id) for run_id, e in self._entries.items()
                       if e.ended_at_ms is not None)
        for _, run_id in ended[:len(self._entries) - self._max]:
            del self._entries[run_id]

    def _remember(self, workspace_id: str, intent: LayoutIntent) -> None:
        self._spawn(asyncio.to_thread(self._memory.remember, workspace_id, intent))

    def _spawn(self, work: Awaitable[None]) -> None:
        task = asyncio.ensure_future(work)
        self._background.add(task)
        task.add_done_callback(self._background.discard)

    async def _emit(self, layout: RunLayout | None) -> None:
        if layout is None:
            return
        try:
            await self._publish(layout)
        except Exception:
            _log.warning("run.layout publish failed")


def _terminal(state: object) -> bool:
    try:
        return RunState(str(state)).is_terminal
    except ValueError:
        return False
