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
        self.stop_reasons: dict[RunId, str] = {}
        self.log: list[tuple[str, str]] = []
        self.fail_start_after: int | None = None
        self.clients: list[object | None] = []
        self.answers: list[tuple[RunId, str, str]] = []
        self.answered_elsewhere: set[str] = set()
        self.sessions: dict[RunId, str] = {}
        self._queue: asyncio.Queue[RunEvent] = asyncio.Queue()
        self._seq: dict[RunId, int] = {}
        self._log: dict[RunId, list[RunEvent]] = {}
        self._changed: dict[RunId, asyncio.Event] = {}

    # -- RunManagerPort -------------------------------------------------------------------

    async def start(self, spec: RunSpec, *, client: object | None = None) -> RunId:
        if self.fail_start_after is not None and len(self.started) >= self.fail_start_after:
            raise RuntimeError("too_many_runs")
        self.started.append(spec)
        self.clients.append(client)
        snap = snapshot(spec)
        self.add(snap)
        self.log.append(("start", snap.id))
        return snap.id

    async def stop(self, run_id: RunId, *, reason: str = "Stopped by you") -> RunSnapshot:
        snap = self.get(run_id)
        self.log.append(("stop", run_id))
        if not snap.state.is_terminal:
            self.stopped.append(run_id)
            self.stop_reasons[run_id] = reason
            snap = self.set_state(run_id, RunState.STOPPED, ended_ms=9_000, reason=reason)
        return snap

    def list(self) -> list[RunSnapshot]:
        return [self.runs[run_id] for run_id in self.order]

    def get(self, run_id: RunId) -> RunSnapshot:
        try:
            return self.runs[run_id]
        except KeyError:
            raise RunNotFoundError(run_id) from None

    def session_of(self, run_id: RunId) -> str | None:
        return self.sessions.get(run_id)

    async def subscribe(self, run_id: RunId, *,  # type: ignore[override]
                        from_seq: int = 0) -> AsyncIterator[RunEvent]:
        """Replay this run's emitted events after ``from_seq``, then follow; ends after
        ``finished`` (the RunManagerPort contract)."""
        self.get(run_id)
        seen = from_seq
        while True:
            for event in [e for e in self._log.get(run_id, []) if e.seq > seen]:
                seen = event.seq
                yield event
                if event.kind is RunEventKind.FINISHED:
                    return
            changed = self._changed.setdefault(run_id, asyncio.Event())
            await changed.wait()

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

    async def answer(self, run_id: RunId, question_id: str, choice: str) -> None:
        """Like the run manager: Stop ends a run waiting on its question, as stopped; a
        question someone already answered is unknown."""
        if question_id in self.answered_elsewhere:
            from agent_host.contracts.ports.runs import UnknownQuestionError
            raise UnknownQuestionError(question_id)
        self.answers.append((run_id, question_id, choice))
        if choice == "Stop":
            self.set_state(run_id, RunState.STOPPED, reason="Stopped at the budget", ended_ms=7_000)
            self.emit(run_id, RunEventKind.FINISHED, outcome="stopped", task_id="task-1")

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
        self._log.setdefault(run_id, []).append(event)
        self._queue.put_nowait(event)
        if (changed := self._changed.pop(run_id, None)) is not None:
            changed.set()
        return event

    def finish_with(self, run_id: RunId, text: str, *,
                    state: RunState = RunState.DONE) -> None:
        """The run writes ``text`` and ends in ``state`` (events + snapshot)."""
        self.emit(run_id, RunEventKind.TEXT, delta=text)
        self.set_state(run_id, state, ended_ms=5_000)
        outcome = {RunState.DONE: "done", RunState.FAILED: "failed"}.get(state, "stopped")
        self.emit(run_id, RunEventKind.FINISHED, outcome=outcome, task_id="task-1")


async def eventually(predicate: Any, *, timeout: float = 20.0, what: str = "condition") -> None:
    """Wait for ``predicate()`` with a deadline generous enough for a loaded machine; returns
    as soon as it holds, so fast runs stay fast."""
    loop = asyncio.get_running_loop()
    deadline = loop.time() + timeout
    while not predicate():
        if loop.time() > deadline:
            raise AssertionError(f"timed out after {timeout:g} s waiting for {what}")
        await asyncio.sleep(0.01)
