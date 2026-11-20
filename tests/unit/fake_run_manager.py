"""An in-memory ``RunManagerPort`` for background/Inbox tests (Session 1's semantics)."""

from __future__ import annotations

import asyncio
from collections.abc import AsyncIterator
from dataclasses import replace
from typing import Any

from agent_host.contracts.ports.runs import RunEndedError, RunNotFoundError
from agent_host.contracts.types.runs import (
    PinnedRule, RunBudget, RunEvent, RunEventKind, RunId, RunSnapshot, RunSpec, RunState,
    SteerHow,
)


class FakeRunManager:
    def __init__(self) -> None:
        self.runs: dict[RunId, RunSnapshot] = {}
        self.clients: dict[RunId, object | None] = {}
        self.started: list[RunSpec] = []
        self.answers: list[tuple[RunId, str, str]] = []
        self.resumed: list[RunId] = []
        self._watchers: list[asyncio.Queue[RunEvent]] = []
        self._seq: dict[RunId, int] = {}
        self._next = 0

    # ---- RunManagerPort ---------------------------------------------------------------

    async def start(self, spec: RunSpec, *, client: object | None = None) -> RunId:
        self._next += 1
        run_id = RunId(f"run-{self._next:032x}")
        self.runs[run_id] = RunSnapshot(
            id=run_id, spec=spec, state=RunState.WORKING, step="", started_ms=1_000,
            tokens=0, cost_usd=0.0, files_touched=0, approvals_waiting=0)
        self.clients[run_id] = client
        self.started.append(spec)
        return run_id

    async def stop(self, run_id: RunId) -> RunSnapshot:
        await self.finish(run_id, RunState.STOPPED)
        return self.runs[run_id]

    def list(self) -> list[RunSnapshot]:
        return list(self.runs.values())

    def get(self, run_id: RunId) -> RunSnapshot:
        if run_id not in self.runs:
            raise RunNotFoundError(run_id)
        return self.runs[run_id]

    def session_of(self, run_id: RunId) -> str | None:
        return None

    def subscribe(self, run_id: RunId, *, from_seq: int = 0) -> AsyncIterator[RunEvent]:
        raise NotImplementedError

    async def watch_all(self) -> AsyncIterator[RunEvent]:  # type: ignore[override]
        queue: asyncio.Queue[RunEvent] = asyncio.Queue()
        self._watchers.append(queue)
        try:
            while True:
                yield await queue.get()
        finally:
            self._watchers.remove(queue)

    async def steer(self, run_id: RunId, text: str, how: SteerHow) -> str:
        return "steer-0"

    async def pin(self, run_id: RunId, text: str) -> PinnedRule:
        return PinnedRule("rule-0", text)

    async def unpin(self, run_id: RunId, rule_id: str) -> None:
        return None

    async def rewind(self, run_id: RunId, checkpoint: str) -> RunSnapshot:
        return self.get(run_id)

    async def set_budget(self, run_id: RunId, budget: RunBudget) -> RunSnapshot:
        self.runs[run_id] = replace(self.get(run_id), spec=replace(self.get(run_id).spec,
                                                                     budget=budget))
        return self.runs[run_id]

    async def set_background(self, run_id: RunId, on: bool = True) -> RunSnapshot:
        # As RunManager.set_background: an ended run takes the flag too (pinned in
        # test_run_manager), so Background pressed as a run's last step lands still works.
        snapshot = self.get(run_id)
        self.runs[run_id] = replace(snapshot, background=on)
        return self.runs[run_id]

    async def resume(self, run_id: RunId) -> RunSnapshot:
        """As RunManager.resume: only a stopped or failed run goes on, with its history."""
        snapshot = self.get(run_id)
        if snapshot.state not in (RunState.STOPPED, RunState.FAILED):
            raise ValueError("Only a stopped or failed run can be resumed")
        self.resumed.append(run_id)
        await self.emit(run_id, RunEventKind.STATE, {"state": "working", "reason": "Resumed"},
                        state=RunState.WORKING, ended_ms=None, reason="", error=None)
        return self.runs[run_id]

    async def answer(self, run_id: RunId, question_id: str, choice: str) -> None:
        if self.get(run_id).state.is_terminal:
            raise RunEndedError(run_id)
        self.answers.append((run_id, question_id, choice))
        await self.emit(run_id, RunEventKind.STATE, {"state": "working", "reason": ""},
                        state=RunState.WORKING)

    # ---- test drivers -----------------------------------------------------------------

    async def emit(self, run_id: RunId, kind: RunEventKind, payload: dict[str, Any], *,
                   state: RunState | None = None, **changes: Any) -> None:
        if state is not None or changes:
            self.runs[run_id] = replace(self.runs[run_id],
                                        **({"state": state} if state else {}), **changes)
        self._seq[run_id] = self._seq.get(run_id, 0) + 1
        event = RunEvent(id=run_id, seq=self._seq[run_id], kind=kind, payload=payload)
        for queue in list(self._watchers):
            queue.put_nowait(event)
        await asyncio.sleep(0)

    async def finish(self, run_id: RunId, state: RunState, *, error: str | None = None,
                     sentence: str | None = None, **changes: Any) -> None:
        outcome = {RunState.DONE: "done", RunState.FAILED: "failed"}.get(state, "stopped")
        payload: dict[str, Any] = {"outcome": outcome, "task_id": f"task-{run_id[-4:]}"}
        if error is not None:
            payload["error"] = error
        if sentence is not None:
            payload["sentence"] = sentence
        await self.emit(run_id, RunEventKind.FINISHED, payload, state=state, error=error,
                        ended_ms=9_000, **changes)

    def restore(self, snapshot: RunSnapshot) -> RunId:
        """As Session 7's durable restore at startup (before the Inbox starts): a run that was
        working when the backend went down comes back STOPPED with the restore reason, with
        its id, spec, spend and background flag."""
        from agent_host.core.runs.run_manager import RESTORED_REASON

        self.runs[snapshot.id] = replace(snapshot, state=RunState.STOPPED, ended_ms=9_000,
                                         reason=RESTORED_REASON)
        return snapshot.id

    async def disconnect(self, client: object) -> None:
        for run_id, snapshot in list(self.runs.items()):
            if self.clients.get(run_id) is client and not snapshot.background \
                    and not snapshot.state.is_terminal:
                await self.finish(run_id, RunState.STOPPED)
