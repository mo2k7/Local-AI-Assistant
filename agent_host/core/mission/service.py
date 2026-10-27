"""Mission control: one overview of every run, with totals and today's spend.

``snapshot`` lists every live run (``needs_you`` first, then ``working``, ``paused``,
``queued``; oldest first within each) and one page of ended runs (newest first). Ended runs
are never dropped: ``ended_total`` counts them all and ``ended_cursor`` pages through them.
Each change (a run event, a spend change) bumps ``version``; at most one ``mission.changed``
broadcast per ``coalesce_ms`` carries the version, totals and spend as numbers only. The
per-run live numbers come from the run manager's own ``run.state`` notifications.
"""

from __future__ import annotations

import asyncio
import logging
from collections.abc import Awaitable, Callable, Iterable
from typing import Any, Final, Protocol

from agent_host.contracts.ports.clock import Clock
from agent_host.contracts.ports.runs import RunManagerPort
from agent_host.contracts.types.mission import (
    MissionRow, MissionSnapshot, MissionTotals, SpendStatus, usd,
)
from agent_host.contracts.types.runs import RunEvent, RunSnapshot, RunState, is_run_id
from agent_host.contracts.types.workspace_layout import LayoutIntent

MAX_ENDED_PAGE: Final = 200
DEFAULT_ENDED_PAGE: Final = 50
_LIVE_ORDER: Final = {RunState.NEEDS_YOU: 0, RunState.WORKING: 1, RunState.PAUSED: 2,
                      RunState.QUEUED: 3}
_log = logging.getLogger(__name__)


class _SpendSource(Protocol):
    def status(self) -> SpendStatus: ...


class _Layouts(Protocol):
    def intent_of(self, run_id: str) -> LayoutIntent | None: ...


class _Groups(Protocol):
    def group_of(self, run_id: str) -> tuple[str, str] | None: ...


Broadcast = Callable[[str, str, dict[str, Any]], Awaitable[int]]


class MissionControl:
    def __init__(self, runs: RunManagerPort, spend: _SpendSource, clock: Clock, *,
                 broadcast: Broadcast, layouts: _Layouts | None = None,
                 groups: _Groups | None = None, coalesce_ms: int = 500) -> None:
        self._runs, self._spend, self._clock = runs, spend, clock
        self._broadcast, self._layouts, self._groups = broadcast, layouts, groups
        self._coalesce_s = coalesce_ms / 1000
        self._version = 0
        self._flush_task: asyncio.Task[None] | None = None

    def set_groups(self, groups: _Groups) -> None:
        self._groups = groups

    # -- reading ----------------------------------------------------------------------------

    def snapshot(self, *, ended_limit: int = DEFAULT_ENDED_PAGE,
                 ended_cursor: str | None = None) -> MissionSnapshot:
        if isinstance(ended_limit, bool) or not isinstance(ended_limit, int) \
                or not 1 <= ended_limit <= MAX_ENDED_PAGE:
            raise ValueError(f"ended_limit must be 1 to {MAX_ENDED_PAGE}")
        after = None if ended_cursor is None else _parse_cursor(ended_cursor)
        snaps = self._runs.list()
        live = sorted((s for s in snaps if not s.state.is_terminal),
                      key=lambda s: (_LIVE_ORDER.get(s.state, 9), s.started_ms))
        ended = sorted((s for s in snaps if s.state.is_terminal), key=_ended_key, reverse=True)
        if after is not None:
            ended = [s for s in ended if _ended_key(s) < after]
        page = ended[:ended_limit]
        cursor = (f"{_ended_key(page[-1])[0]}:{page[-1].id}"
                  if len(ended) > ended_limit and page else None)
        return MissionSnapshot(
            version=self._version, at_ms=self._clock.wall_ms(),
            live=tuple(self._row(s) for s in live), ended=tuple(self._row(s) for s in page),
            ended_total=sum(1 for s in snaps if s.state.is_terminal), ended_cursor=cursor,
            totals=_totals(snaps), spend=self._spend.status())

    def _row(self, snap: RunSnapshot) -> MissionRow:
        group = self._groups.group_of(snap.id) if self._groups is not None else None
        return MissionRow(
            run_id=snap.id, task=snap.spec.task, state=snap.state, step=snap.step,
            step_index=snap.step_index, started_ms=snap.started_ms, ended_ms=snap.ended_ms,
            tokens=snap.tokens, cost_usd=snap.cost_usd, files_touched=snap.files_touched,
            approvals_waiting=snap.approvals_waiting, workspace_id=snap.spec.workspace_id,
            background=snap.background,
            intent=self._layouts.intent_of(snap.id) if self._layouts is not None else None,
            group_id=None if group is None else group[0],
            variant=None if group is None else group[1],
            parent=snap.spec.parent, lead_session=snap.spec.lead_session)

    # -- change events ----------------------------------------------------------------------

    def on_event(self, event: RunEvent) -> None:
        self._changed()

    def on_spend(self, status: SpendStatus) -> None:
        self._changed()

    def _changed(self) -> None:
        self._version += 1
        if self._flush_task is None or self._flush_task.done():
            self._flush_task = asyncio.get_running_loop().create_task(self._flush())

    async def _flush(self) -> None:
        await asyncio.sleep(self._coalesce_s)
        status = self._spend.status()
        payload = {"version": self._version, "totals": _totals(self._runs.list()).to_wire(),
                   "spend": {"spent_usd": usd(status.spent_usd),
                             "limit_usd": None if status.limit_usd is None
                             else usd(status.limit_usd),
                             "blocked": status.blocked}}
        try:
            await self._broadcast("mission", "changed", payload)
        except Exception:
            _log.warning("mission.changed broadcast failed")

    async def close(self) -> None:
        task, self._flush_task = self._flush_task, None
        if task is not None and not task.done():
            task.cancel()
            await asyncio.gather(task, return_exceptions=True)


def _ended_key(snap: RunSnapshot) -> tuple[int, str]:
    return (snap.ended_ms if snap.ended_ms is not None else snap.started_ms, str(snap.id))


def _parse_cursor(cursor: object) -> tuple[int, str]:
    if not isinstance(cursor, str) or ":" not in cursor:
        raise ValueError("ended_cursor is invalid")
    ended, run_id = cursor.split(":", 1)
    if not ended.isdigit() or not is_run_id(run_id):
        raise ValueError("ended_cursor is invalid")
    return int(ended), run_id


def _totals(snaps: Iterable[RunSnapshot]) -> MissionTotals:
    snaps = list(snaps)
    count = {state: sum(1 for s in snaps if s.state is state) for state in RunState}
    return MissionTotals(
        live=sum(1 for s in snaps if not s.state.is_terminal),
        working=count[RunState.WORKING], needs_you=count[RunState.NEEDS_YOU],
        queued=count[RunState.QUEUED], paused=count[RunState.PAUSED],
        ended=sum(1 for s in snaps if s.state.is_terminal),
        tokens=sum(s.tokens for s in snaps), cost_usd=sum(s.cost_usd for s in snaps),
        approvals_waiting=sum(s.approvals_waiting for s in snaps),
        files_touched=sum(s.files_touched for s in snaps))
