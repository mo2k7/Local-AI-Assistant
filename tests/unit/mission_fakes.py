"""Session 3 test doubles: a scripted RunManagerPort and a manual clock."""

from __future__ import annotations

import asyncio
import uuid
from collections.abc import AsyncIterator
from dataclasses import replace
from typing import Any

from agent_host.contracts.ports.runs import RunNotFoundError
from agent_host.contracts.types.runs import (
    RunEvent, RunEventKind, RunId, RunSnapshot, RunSpec, RunState,
)


class Clock:
    def __init__(self, ms: int = 1_700_000_000_000) -> None:
        self.ms = ms

    def wall_ms(self) -> int:
        return self.ms

    def monotonic_ms(self) -> int:
        return self.ms


def new_run_id() -> RunId:
    return RunId("run-" + uuid.uuid4().hex)


def snapshot(spec: RunSpec, *, run_id: RunId | None = None, state: RunState = RunState.QUEUED,
             **fields: Any) -> RunSnapshot:
    values: dict[str, Any] = dict(step="", started_ms=1_000, tokens=0, cost_usd=0.0,
                                  files_touched=0, approvals_waiting=0)
    values.update(fields)
    return RunSnapshot(id=run_id or new_run_id(), spec=spec, state=state, **values)


class FakeRuns:
    """A scripted run manager. ``emit`` feeds ``watch_all``; ``log`` records calls in order."""

    def __init__(self) -> None:
        self.runs: dict[RunId, RunSnapshot] = {}
        self.order: list[RunId] = []
        self.started: list[RunSpec] = []
        self.stopped: list[RunId] = []
        self.log: list[tuple[str, str]] = []
        self.fail_start_after: int | None = None
        self._queue: asyncio.Queue[RunEvent] = asyncio.Queue()
        self._seq: dict[RunId, int] = {}

    # -- RunManagerPort -------------------------------------------------------------------

    async def start(self, spec: RunSpec, *, client: object | None = None) -> RunId:
        if self.fail_start_after is not None and len(self.started) >= self.fail_start_after:
            raise RuntimeError("too_many_runs")
        self.started.append(spec)
        snap = snapshot(spec)
        self.add(snap)
        self.log.append(("start", snap.id))
        return snap.id

    async def stop(self, run_id: RunId) -> RunSnapshot:
        snap = self.get(run_id)
        self.log.append(("stop", run_id))
        if not snap.state.is_terminal:
            self.stopped.append(run_id)
            snap = self.set_state(run_id, RunState.STOPPED, ended_ms=9_000)
        return snap

    def list(self) -> list[RunSnapshot]:
        return [self.runs[run_id] for run_id in self.order]

    def get(self, run_id: RunId) -> RunSnapshot:
        try:
            return self.runs[run_id]
        except KeyError:
            raise RunNotFoundError(run_id) from None

    def subscribe(self, run_id: RunId, *, from_seq: int = 0) -> AsyncIterator[RunEvent]:
        raise NotImplementedError

    async def watch_all(self) -> AsyncIterator[RunEvent]:  # type: ignore[override]
        while True:
            yield await self._queue.get()

    async def steer(self, *args: Any, **kwargs: Any) -> str:
        raise NotImplementedError

    async def pin(self, *args: Any, **kwargs: Any) -> Any:
        raise NotImplementedError

    async def unpin(self, *args: Any, **kwargs: Any) -> None:
        raise NotImplementedError

    async def rewind(self, *args: Any, **kwargs: Any) -> Any:
        raise NotImplementedError

    async def set_budget(self, *args: Any, **kwargs: Any) -> Any:
        raise NotImplementedError

    async def set_background(self, *args: Any, **kwargs: Any) -> Any:
        raise NotImplementedError

    async def answer(self, *args: Any, **kwargs: Any) -> None:
        raise NotImplementedError

    # -- scripting -------------------------------------------------------------------------

    def add(self, snap: RunSnapshot) -> RunSnapshot:
        if snap.id not in self.runs:
            self.order.append(snap.id)
        self.runs[snap.id] = snap
        return snap

    def set_state(self, run_id: RunId, state: RunState, **fields: Any) -> RunSnapshot:
        snap = replace(self.runs[run_id], state=state, **fields)
        self.runs[run_id] = snap
        return snap

    def finish(self, run_id: RunId, **fields: Any) -> RunSnapshot:
        fields.setdefault("ended_ms", 5_000)
        return self.set_state(run_id, RunState.DONE, **fields)

    def event(self, run_id: RunId, kind: RunEventKind, **payload: Any) -> RunEvent:
        seq = self._seq.get(run_id, 0) + 1
        self._seq[run_id] = seq
        return RunEvent(id=run_id, seq=seq, kind=kind, payload=payload, at_ms=seq)

    def emit(self, run_id: RunId, kind: RunEventKind, **payload: Any) -> RunEvent:
        event = self.event(run_id, kind, **payload)
        self._queue.put_nowait(event)
        return event
