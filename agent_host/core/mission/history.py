"""Run reports and comparisons that outlive the run manager's memory (Session 3, item 1).

When a run ends, its ids and numbers go to the run index (``RunArchivePort``). A report or a
comparison uses the live snapshot and facts first; for a run the run manager no longer holds (a
restart) it uses the index, and for one whose facts were pushed out of the facts window the
conversation store, read back through ``RunConversationPort`` (the run's own prompts only).
"""

from __future__ import annotations

import asyncio
import logging
from collections import Counter
from types import MappingProxyType
from typing import Final

from agent_host.contracts.ports.run_archive import (
    RunArchivePort, RunConversation, RunConversationPort,
)
from agent_host.contracts.ports.runs import RunManagerPort, RunNotFoundError
from agent_host.contracts.types.errors import AdapterError
from agent_host.contracts.types.mission import ArchivedRun
from agent_host.contracts.types.runs import (
    MAX_TASK_CHARS, RunEvent, RunEventKind, RunId, RunSnapshot, RunSpec, RunState,
)
from agent_host.core.mission.facts import RunFacts, RunFactsBook
from agent_host.core.mission.report import BUDGET_STOP_REASON, HelperResult

UNKNOWN_TASK: Final = "Run report"
_log = logging.getLogger(__name__)


def _cut_short(snap: RunSnapshot) -> bool:
    return snap.state is RunState.STOPPED and snap.reason == BUDGET_STOP_REASON


def _facts(run_id: RunId, conversation: RunConversation | None, *, approvals: int,
           denied: int, outcome: str | None) -> RunFacts | None:
    if conversation is None:
        return None
    return RunFacts(run_id=run_id, answer=conversation.answer,
                    answer_truncated=conversation.answer_truncated, steps=conversation.steps,
                    tools=MappingProxyType(dict(Counter(conversation.steps))),
                    approvals=approvals, approvals_denied=denied, finished_outcome=outcome)


class RunHistory:
    def __init__(self, runs: RunManagerPort, facts: RunFactsBook, archive: RunArchivePort,
                 conversation: RunConversationPort) -> None:
        self._runs, self._facts = runs, facts
        self._archive, self._conversation = archive, conversation

    # -- recording --------------------------------------------------------------------------

    async def on_event(self, event: RunEvent) -> None:
        """Run after the facts book, so the run's approval counts are in."""
        if event.kind is not RunEventKind.FINISHED:
            return
        try:
            snap = self._runs.get(event.id)
        except RunNotFoundError:
            return
        try:
            await asyncio.to_thread(self._archive.record, self._entry(snap))
        except AdapterError:
            _log.warning("the run index couldn't be saved")

    async def catch_up(self) -> int:
        """At start, before the event pump: record every ended run the index lacks. Session 7's
        restore brings a run that was working at quit back STOPPED without a FINISHED event and
        doesn't restore it again on the next launch, so this is its only chance to be kept."""
        missing = [snap for snap in self._runs.list()
                   if snap.state.is_terminal and self._archive.get(snap.id) is None]
        if not missing:
            return 0

        def record_all() -> int:
            for snap in missing:
                self._archive.record(self._entry(snap))
            return len(missing)

        try:
            return await asyncio.to_thread(record_all)
        except AdapterError:
            _log.warning("the run index couldn't be saved")
            return 0

    def _entry(self, snap: RunSnapshot) -> ArchivedRun:
        facts = self._facts.get(snap.id)
        return ArchivedRun(
            run_id=snap.id, session_id=self._runs.session_of(snap.id), state=snap.state,
            started_ms=snap.started_ms, ended_ms=snap.ended_ms, tokens=snap.tokens,
            cost_usd=snap.cost_usd, files_touched=snap.files_touched,
            approvals=facts.approvals if facts else 0,
            approvals_denied=facts.approvals_denied if facts else 0,
            model=snap.spec.model, workspace_id=snap.spec.workspace_id, parent=snap.spec.parent,
            lead_session=snap.spec.lead_session, task_id=snap.task_id,
            cut_short=_cut_short(snap))

    # -- reading ----------------------------------------------------------------------------

    async def _read(self, session_id: str | None, run_id: RunId) -> RunConversation | None:
        if session_id is None:
            return None
        try:
            return await asyncio.to_thread(self._conversation.read, session_id, run_id)
        except AdapterError:
            _log.warning("a run's conversation couldn't be read")
            return None

    async def side(self, run_id: RunId) -> tuple[RunSnapshot, RunFacts | None]:
        """A run's snapshot and facts, live when the run manager still holds it. Raises
        ``RunNotFoundError`` for a run neither holds."""
        try:
            snap = self._runs.get(run_id)
        except RunNotFoundError:
            archived = self._archive.get(run_id)
            if archived is None:
                raise
            conversation = await self._read(archived.session_id, run_id)
            return self._snapshot(archived, conversation), _facts(
                run_id, conversation, approvals=archived.approvals,
                denied=archived.approvals_denied, outcome=archived.state.value)
        facts = self._facts.get(run_id)
        if facts is None and snap.state.is_terminal:        # older than the facts window
            archived = self._archive.get(run_id)
            facts = _facts(run_id, await self._read(self._runs.session_of(run_id), run_id),
                           approvals=archived.approvals if archived else 0,
                           denied=archived.approvals_denied if archived else 0,
                           outcome=snap.state.value)
        return snap, facts

    async def helpers_of(self, lead: RunId) -> tuple[HelperResult, ...]:
        """The agents a run started, live or from the index, oldest first."""
        live = [s for s in self._runs.list() if s.spec.parent == lead]
        found: list[tuple[int, str, HelperResult]] = []
        for snap in live:
            _, facts = await self.side(snap.id)
            found.append((snap.started_ms, snap.id, HelperResult.of(snap, facts)))
        held = {snap.id for snap in live}
        for archived in self._archive.children_of(lead):
            if archived.run_id in held:
                continue
            conversation = await self._read(archived.session_id, archived.run_id)
            found.append((archived.started_ms, archived.run_id, HelperResult(
                task=(conversation.task if conversation and conversation.task else "Agent"),
                state=archived.state, cost_usd=archived.cost_usd,
                answer=conversation.answer if conversation else "",
                cut_short=archived.cut_short)))
        return tuple(helper for _, _, helper in sorted(found, key=lambda item: item[:2]))

    def recent_costs(self, model: str | None, limit: int = 20) -> list[float]:
        """The costs of the last ``limit`` runs on ``model`` (any model when None: the owner's
        default) that finished done (estimates)."""
        done = [run.cost_usd for run in self._archive.all()
                if (model is None or run.model == model) and run.state is RunState.DONE]
        return done[-limit:]

    @staticmethod
    def _snapshot(archived: ArchivedRun, conversation: RunConversation | None) -> RunSnapshot:
        task = (conversation.task if conversation else "")[:MAX_TASK_CHARS] or UNKNOWN_TASK
        try:
            spec = RunSpec(task, workspace_id=archived.workspace_id, model=archived.model,
                           parent=archived.parent, lead_session=archived.lead_session)
        except ValueError:
            spec = RunSpec(UNKNOWN_TASK)
        return RunSnapshot(
            id=archived.run_id, spec=spec, state=archived.state, step="",
            started_ms=archived.started_ms, tokens=archived.tokens, cost_usd=archived.cost_usd,
            files_touched=archived.files_touched, approvals_waiting=0,
            ended_ms=archived.ended_ms,
            reason=BUDGET_STOP_REASON if archived.cut_short else "", task_id=archived.task_id)
