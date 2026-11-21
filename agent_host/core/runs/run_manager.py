"""RunManager: many agent runs at once, each observable, steerable and stoppable.

Admission follows the concurrency governor: a run is ``queued`` until it fits. Every change
the board shows becomes a ``RunEvent`` in the run's own gapless sequence, kept (bounded) for
replay. Budgets are checked before every model call through the run's ``RunControl`` gate.
Event loop only. Wire: docs/runs-protocol.md.
"""

from __future__ import annotations

import asyncio
import hashlib
import logging
import uuid
import json
from collections import deque
from collections.abc import AsyncIterator, Awaitable, Callable, Sequence
from dataclasses import dataclass, field, replace
from typing import Any, Final

from agent_host.contracts.ports.clock import Clock
from agent_host.contracts.ports.run_durability import CheckpointMark, RunDurableState
from agent_host.contracts.ports.runs import (
    RunEndedError,
    RunNotFoundError,
    TooManyRunsError,
    UnknownCheckpointError,
    UnknownQuestionError,
)
from agent_host.contracts.ports.file_undo import PlanUndoResult
from agent_host.contracts.types.runs import (
    MAX_CHECKPOINTS_IN_SNAPSHOT,
    MAX_ERROR_CHARS,
    MAX_REASON_CHARS,
    MAX_STEP_CHARS,
    BudgetLimit,
    CheckpointRef,
    PinnedRule,
    QuestionChoice,
    RunBudget,
    RunEvent,
    RunEventKind,
    RunId,
    RunSnapshot,
    RunSpec,
    RunState,
    SteerHow,
    run_id_of,
    run_prompt_id,
)
from agent_host.contracts.types.projects import scope_for_workspace
from agent_host.contracts.types.usage import Usage, current_usage_snapshot
from agent_host.core.reliability import exempt_from_prompt_timeout
from agent_host.core.knowledge.task_state import interruption_note
from agent_host.core.runs.control import RESUME_TEXT, RunControl
from agent_host.core.runs.executor import RESTARTED_REASON, RESTORED_REASON, RunExecutor, RunOutcome
from agent_host.core.runs.pricing import estimate_cost_usd
from agent_host.core.runs.rewind import changes_not_undoable, proposed_plans_after, undo_tokens_after
from agent_host.core.tool_scheduler import ConcurrencyGovernor

logger = logging.getLogger(__name__)

Audit = Callable[[str, dict[str, Any]], Awaitable[None]]
UndoFile = Callable[[str], Awaitable[bool]]
#: (since_ms, direct-change tokens, proposed plans, the run's prompt ids) -> each change's
#: outcome, newest first (``RewindUndoPort``).
UndoSince = Callable[[int, list[str], list[str], frozenset[str]], Awaitable[Sequence[PlanUndoResult]]]

PUBLISH_INTERVAL_MS: Final = 500
MAX_REQUEUE_DELAY_S: Final = 10.0
MAX_SUBSCRIBER_BACKLOG: Final = 20_000
BUDGET_REASON: Final = "Budget reached"
DAILY_LIMIT_REASON: Final = "Daily limit reached"
APPROVAL_REASON: Final = "Waiting for your approval"
PAUSING_REASON: Final = "Pauses after this step"
_BUDGET_UNITS: Final = {BudgetLimit.TOKENS: "tokens", BudgetLimit.TIME: "seconds"}


def _sha256(text: str) -> str:
    return hashlib.sha256(text.encode("utf-8")).hexdigest()


#: Why an approved plan's change stayed, in the owner's words (FileUndoPort reasons).
_PLAN_KEPT_WHY: Final = {
    "changed": "it changed since", "occupied": "something else is in its place now",
    "expired": "it was more than 24 hours ago", "outside_roots": "its folder isn't one the agent may change now",
    "blocked": "that place is protected", "too_large": "it was too large to check", "cap": "too many changes to track",
    "interrupted": "the agent restarted since this change", "restarted": "the agent restarted since this change",
    "not_this_run": "another task made it", "permission": "macOS didn't allow it", "disk_full": "the disk is full",
    "io": "the disk couldn't do it", "cross_volume": "it's on another disk now",
    "read_only": "its workspace is Read Only now", "already_undone": "it was already undone",
}
_PLAN_KEPT_SHOWN: Final = 5


def _plan_problems(kept: list[PlanUndoResult]) -> list[str]:
    """One line per approved-plan change a rewind couldn't undo (first few, then a count)."""
    lines = [f"Can't undo {result.name}: {_PLAN_KEPT_WHY.get(result.reason or '', 'it could not be checked')}"
             for result in kept[:_PLAN_KEPT_SHOWN]]
    if len(kept) > _PLAN_KEPT_SHOWN:
        lines.append(f"and {len(kept) - _PLAN_KEPT_SHOWN} more approved changes")
    return lines


def _budget_text(limit: BudgetLimit, used: float, cap: float) -> str:
    if limit is BudgetLimit.COST:
        return f"Budget reached: ${used:.2f} of ${cap:.2f}."
    return f"Budget reached: {int(used):,} of {int(cap):,} {_BUDGET_UNITS[limit]}."


@dataclass
class _Question:
    question_id: str
    limit: BudgetLimit | None  # None: the daily spend limit (Session 3's spend gate)
    future: asyncio.Future[str]
    choices: tuple[str, ...] = (QuestionChoice.CONTINUE.value, QuestionChoice.STOP.value)


@dataclass
class _Run:
    id: RunId
    spec: RunSpec
    budget: RunBudget
    client: object | None
    started_ms: int
    control: RunControl = field(init=False)
    state: RunState = RunState.QUEUED
    step: str = "Queued"
    ended_ms: int | None = None
    working_since: int | None = None
    tokens: int = 0
    cost_usd: float = 0.0
    files_touched: int = 0
    approvals_waiting: int = 0
    reason: str = ""
    error: str | None = None
    background: bool = False
    task_id: str | None = None
    session_id: str | None = None
    seq: int = 0
    finished_seq: int = 0              # the latest `finished` event (a rewound run reopens)
    events: deque[RunEvent] = field(default_factory=deque)
    subscribers: set[asyncio.Queue[RunEvent | None]] = field(default_factory=set)
    driver: asyncio.Task[None] | None = None
    held: bool = False
    requeues: int = 0
    attempts: int = 0                  # prompts started: each has its own request id
    stop_reason: str = ""
    question: _Question | None = None
    current_tool: str | None = None
    rewinding: asyncio.Lock = field(default_factory=asyncio.Lock)
    pause_requested: bool = False      # Pause after this step: parks at the next boundary
    pause_release: asyncio.Event | None = None  # set while parked; Continue sets it
    meter_seen: tuple[int, int, int, int] = (0, 0, 0, 0)  # in, out, thinking, cached
    last_publish: int | None = None
    publish_pending: bool = False

    @property
    def occupies_slot(self) -> bool:
        return self.driver is not None and not self.driver.done()


class RunHandle:
    """What an executor may do with the run it executes."""

    def __init__(self, manager: RunManager, run: _Run) -> None:
        self._manager, self._run = manager, run

    @property
    def run_id(self) -> RunId:
        return self._run.id

    @property
    def spec(self) -> RunSpec:
        return replace(self._run.spec, budget=self._run.budget)

    @property
    def prompt_id(self) -> str:
        """The request id of the run's current prompt (one per start: see run_prompt_id)."""
        return run_prompt_id(self._run.id, self._run.attempts)

    @property
    def client(self) -> object | None:
        return self._run.client

    @property
    def control(self) -> RunControl:
        return self._run.control

    @property
    def background(self) -> bool:
        return self._run.background

    @property
    def stopping(self) -> bool:
        return bool(self._run.stop_reason)

    @property
    def session_id(self) -> str | None:
        return self._run.session_id

    @session_id.setter
    def session_id(self, value: str | None) -> None:
        self._run.session_id = value

    @property
    def task_id(self) -> str | None:
        return self._run.task_id

    @task_id.setter
    def task_id(self, value: str | None) -> None:
        self._run.task_id = value
        self._manager._publish(self._run, force=True)

    def emit(self, kind: RunEventKind, payload: dict[str, Any]) -> None:
        self._manager._emit(self._run, kind, payload)

    def set_step(self, text: str) -> None:
        step = " ".join(text.split())[:MAX_STEP_CHARS]
        if step and step != self._run.step:
            self._run.step = step
            self._manager._publish(self._run)

    def begin_invocation(self) -> None:
        """A new prompt starts for this run: a fresh request id, and its usage meter starts
        from zero."""
        self._run.attempts += 1
        self._run.meter_seen = (0, 0, 0, 0)

    def record_usage(self, usage: Usage) -> None:
        """Fold in the current prompt's cumulative usage (counts only what is new)."""
        self.record_usage_counts(usage.models[-1] if usage.models else "",
                                 usage.tokens_in or 0, usage.tokens_out or 0,
                                 usage.tokens_thinking or 0, usage.tokens_cached or 0)

    def record_usage_counts(self, model: str, tokens_in: int, tokens_out: int,
                            tokens_thinking: int, tokens_cached: int = 0) -> None:
        current = (tokens_in, tokens_out, tokens_thinking, tokens_cached)
        delta = tuple(max(0, now - seen) for now, seen in zip(current, self._run.meter_seen))
        self._run.meter_seen = tuple(max(now, seen) for now, seen in  # type: ignore[assignment]
                                     zip(current, self._run.meter_seen))
        if not any(delta):
            return
        model = model or self._run.spec.model or "default"
        self._run.tokens += sum(delta[:3])  # cached tokens are already part of the input
        self._run.cost_usd += estimate_cost_usd(model, *delta)
        self._manager._publish(self._run)

    def approvals(self, delta: int) -> None:
        run = self._run
        run.approvals_waiting = max(0, run.approvals_waiting + delta)
        if run.state.is_terminal:
            return
        if run.approvals_waiting and run.state is RunState.WORKING:
            self._manager._set_state(run, RunState.NEEDS_YOU, APPROVAL_REASON)
        elif not run.approvals_waiting and run.question is None and (
                run.state is RunState.NEEDS_YOU):
            self._manager._set_state(run, RunState.WORKING)
        else:
            self._manager._publish(run, force=True)

    def set_current_tool(self, name: str | None) -> None:
        """The tool the run is inside right now (steers to computer_use reach the session)."""
        self._run.current_tool = name

    def set_files_touched(self, count: int) -> None:
        if count != self._run.files_touched:
            self._run.files_touched = max(0, count)
            self._manager._publish(self._run, force=True)


class RunManager:
    """Implements ``RunManagerPort``."""

    def __init__(self, *, executor: RunExecutor, governor: ConcurrencyGovernor, clock: Clock,
                 audit: Audit | None = None, max_events: int = 5000, max_ended: int = 50,
                 max_live: int = 50, requeue_delay_ms: int = 1000,
                 spend_gate: Any | None = None,
                 computer_steer: Callable[[str], bool] | None = None,
                 undo_file: UndoFile | None = None,
                 undo_since: UndoSince | None = None,
                 external_load: Callable[[], float] | None = None) -> None:
        self._executor, self._governor, self._clock, self._audit = (
            executor, governor, clock, audit)
        # Session 3's daily spend cap: any object whose .check() has .allowed.
        self._spend_gate = spend_gate
        # Delivers a note to the live computer-use session (computer.steer{kind:"type"}).
        self._computer_steer = computer_steer
        # Undoes one files change by its undo_token (files{action:"undo"}); True if undone.
        self._undo_file = undo_file
        # The run's changes since a checkpoint, direct ones and approved plans, undone newest
        # first by the files engine (each re-checked; an owner action).
        self._undo_since = undo_since
        # Session 6: slots the owner's working chats hold on this governor (runs queue behind).
        self._external_load = external_load
        self._max_events, self._max_ended, self._max_live = max_events, max_ended, max_live
        self._requeue_delay_s = requeue_delay_ms / 1000
        self._runs: dict[RunId, _Run] = {}
        self._shutting_down = False
        self._watchers: set[asyncio.Queue[RunEvent | None]] = set()
        # Session 7: L2 durable task state (contracts/ports/run_durability.py). None keeps
        # runs in memory only, exactly as before.
        self._durable: Any | None = None

    # -- RunManagerPort --------------------------------------------------------------

    async def start(self, spec: RunSpec, *, client: object | None = None) -> RunId:
        if self._shutting_down:
            raise TooManyRunsError("The agent is shutting down and cannot accept another run.")
        if sum(not r.state.is_terminal for r in self._runs.values()) >= self._max_live:
            raise TooManyRunsError(f"At most {self._max_live} runs can be live at once")
        session_id = spec.continues_session
        if spec.continues is not None:
            earlier = self._get(spec.continues)
            if not earlier.state.is_terminal:
                raise ValueError("That run is still going: finish or stop it first")
            session_id = earlier.session_id
        run = _Run(id=RunId(f"run-{uuid.uuid4().hex}"), spec=spec, budget=spec.budget,
                   client=client, started_ms=self._clock.wall_ms(), session_id=session_id)
        run.events = deque(maxlen=self._max_events)
        run.control = RunControl(
            run.id, emit=lambda kind, payload: self._emit(run, kind, payload),
            clock=self._clock, gate=lambda step: self._gate(run, step))
        self._runs[run.id] = run
        self._set_state(run, RunState.QUEUED)
        self._pump()
        return run.id

    async def stop(self, run_id: RunId, *, reason: str = "Stopped by you") -> RunSnapshot:
        """``reason`` is fixed host text saying who stopped it (Session 3: a lead agent's
        ``cancel``, the owner's "Continue without the rest"); never model or task text."""
        run = self._get(run_id)
        await self._stop(run, reason)
        return self._snapshot(run)

    def list(self) -> list[RunSnapshot]:
        return [self._snapshot(run) for run in self._runs.values()]

    def get(self, run_id: RunId) -> RunSnapshot:
        return self._snapshot(self._get(run_id))

    def session_of(self, run_id: RunId) -> str | None:
        run = self._runs.get(run_id)
        return None if run is None else run.session_id

    def lead_session_of(self, run_id: RunId) -> str | None:
        """Session 7: the chat a delegated agent works for (its lead chat, or its lead run's
        thread), so its usage rolls up there. Plain reads of frozen specs: safe from the
        thread that made a model call."""
        run = self._runs.get(run_id)
        if run is None:
            return None
        spec = run.spec
        if spec.lead_session:
            return str(spec.lead_session)
        if spec.parent is not None:
            parent = self._runs.get(spec.parent)
            return None if parent is None else parent.session_id
        return None

    def helper_sessions_of(self, session_id: str) -> tuple[str, ...]:
        """The threads of the agents a chat (or a lead run's thread) delegated to."""
        return tuple(run.session_id for run_id, run in tuple(self._runs.items())
                     if run.session_id and self.lead_session_of(run_id) == session_id)

    async def subscribe(self, run_id: RunId, *, from_seq: int = 0) -> AsyncIterator[RunEvent]:
        run = self._get(run_id)
        queue: asyncio.Queue[RunEvent | None] = asyncio.Queue()
        run.subscribers.add(queue)
        last = from_seq
        try:
            for event in list(run.events):
                if event.seq > last:
                    last = event.seq
                    yield event
                    if (event.kind is RunEventKind.FINISHED and run.state.is_terminal
                            and event.seq >= run.finished_seq):
                        return
            if run.state.is_terminal and run.ended_ms is not None and not queue.qsize():
                return
            while True:
                queued = await queue.get()
                if queued is None:
                    return
                if queued.seq <= last:
                    continue
                last = queued.seq
                yield queued
                if queued.kind is RunEventKind.FINISHED:
                    return
        finally:
            run.subscribers.discard(queue)

    async def watch_all(self) -> AsyncIterator[RunEvent]:
        queue: asyncio.Queue[RunEvent | None] = asyncio.Queue()
        self._watchers.add(queue)
        try:
            while (event := await queue.get()) is not None:
                yield event
        finally:
            self._watchers.discard(queue)

    async def steer(self, run_id: RunId, text: str, how: SteerHow) -> str:
        run = self._live(run_id)
        how = SteerHow(how)
        if (run.current_tool == "computer_use" and how is not SteerHow.QUEUE
                and self._computer_steer is not None and self._deliver_to_computer(text)):
            # One steering path for every tool: on screen, the live session hears it now.
            steer_id = run.control.record_delivered(text, how)
        else:
            steer_id = run.control.steer(text, how)
        await self._audit_event("run.steer", {"run_id": run.id, "how": how.value,
                                              "text_sha256": _sha256(text)})
        return steer_id

    async def pin(self, run_id: RunId, text: str) -> PinnedRule:
        run = self._live(run_id)
        rule = run.control.pin(text)
        await self._audit_event("run.pin", {"run_id": run.id, "rule_id": rule.rule_id,
                                            "text_sha256": _sha256(text)})
        return rule

    async def unpin(self, run_id: RunId, rule_id: str) -> None:
        run = self._live(run_id)
        if run.control.unpin(rule_id):
            await self._audit_event("run.unpin", {"run_id": run.id, "rule_id": rule_id})

    async def rewind(self, run_id: RunId, checkpoint: str) -> RunSnapshot:
        return (await self.rewind_with_count(run_id, checkpoint))[0]

    async def rewind_with_count(self, run_id: RunId, checkpoint: str) -> tuple[RunSnapshot, int]:
        """Undo the files the run changed after ``checkpoint``, cut its conversation back to
        that point and let it go on from there (an ended run starts again)."""
        run = self._get(run_id)
        history_len = run.control.checkpoint_history_len(checkpoint)
        history = run.control.history
        ref = next((ref for ref in run.control.checkpoints if ref.checkpoint == checkpoint), None)
        if history_len is None or history is None or ref is None:
            raise UnknownCheckpointError(checkpoint)
        async with run.rewinding:  # the run's next model call waits for the undo
            ended = run.state.is_terminal
            run.control.request_rewind(
                checkpoint, resumed_history=list(history[:history_len]) if ended else None)
            if not ended:
                run.control.interrupt_step()
            tokens = undo_tokens_after(history, history_len)
            skipped = changes_not_undoable(history, history_len)
            undone, failed = 0, 0
            kept: list[PlanUndoResult] = []
            if self._undo_since is not None:
                prompt_ids = frozenset(run_prompt_id(run.id, n) for n in range(1, max(1, run.attempts) + 1))
                for result in await self._rewind_undo(
                        ref.created_ms, tokens, proposed_plans_after(history, history_len), prompt_ids):
                    if result.outcome == "undone":
                        undone += 1
                    else:
                        kept.append(result)
            else:
                for token in tokens:
                    if await self._undo(token):
                        undone += 1
                    else:
                        failed += 1
            await self._audit_event("run.rewind", {"run_id": run.id, "checkpoint": checkpoint,
                                                   "undone": undone, "kept": skipped + failed + len(kept)})
            problems = []
            if failed:
                problems.append(f"{failed} file change{'s' if failed > 1 else ''} couldn't "
                                "be undone (changed since)")
            problems.extend(_plan_problems(kept))
            if skipped:
                problems.append(f"{skipped} command{'s' if skipped > 1 else ''} can't be undone "
                                "by a rewind")
            if problems:
                self._emit(run, RunEventKind.ERROR, {"message": "; ".join(problems) + "."})
            label = next((ref.label for ref in run.control.checkpoints
                          if ref.checkpoint == checkpoint), checkpoint)
            self._emit(run, RunEventKind.STATUS, {"text": f"Rewound to {label}"})
            if ended:
                self._reopen(run)
            else:
                self._publish(run, force=True)
        return self._snapshot(run), undone

    async def _rewind_undo(self, since_ms: int, tokens: Sequence[str], plans: Sequence[str],
                           prompt_ids: frozenset[str]) -> Sequence[PlanUndoResult]:
        assert self._undo_since is not None
        try:
            return await self._undo_since(since_ms, list(tokens), list(plans), prompt_ids)
        except Exception as exc:  # never fail the rewind: what it touched is reported kept
            logger.warning("rewind: the undo failed (%s)", type(exc).__name__)
            return [PlanUndoResult("its changes", "failed", "io")]

    async def _undo(self, token: str) -> bool:
        if self._undo_file is None:
            return False
        try:
            return await self._undo_file(token)
        except Exception as exc:  # the engine refuses changed or expired items: reported, kept
            logger.info("rewind: an undo was refused (%s)", type(exc).__name__)
            return False

    async def resume(self, run_id: RunId) -> RunSnapshot:
        """A stopped or failed run goes on from where it ended, with all of its history
        (nothing is undone: Rewind is for going back)."""
        run = self._get(run_id)
        if run.state not in (RunState.STOPPED, RunState.FAILED):
            raise ValueError("Only a stopped or failed run can be resumed")
        async with run.rewinding:
            run.control.request_resume()
            await self._audit_event("run.resume", {"run_id": run.id})
            self._emit(run, RunEventKind.STATUS, {"text": "Resumed"})
            self._reopen(run, "Resumed")
        return self._snapshot(run)

    async def pause(self, run_id: RunId) -> RunSnapshot:
        """Pause after this step: the run finishes the step it is on, then waits at the next
        step boundary (`PAUSED`) until `continue_run` or a stop. Asking again changes nothing."""
        run = self._live(run_id)
        if not run.pause_requested and run.pause_release is None:
            run.pause_requested = True
            run.control.bump_intent()
            await self._audit_event("run.pause", {"run_id": run.id})
            self._emit(run, RunEventKind.STATUS, {"text": PAUSING_REASON})
            if run.state is RunState.WORKING:
                self._set_state(run, RunState.WORKING, PAUSING_REASON)
        return self._snapshot(run)

    async def continue_run(self, run_id: RunId) -> RunSnapshot:
        """A paused run goes on; one only asked to pause no longer will."""
        run = self._live(run_id)
        if run.pause_release is None and not run.pause_requested:
            raise ValueError("Only a paused run can continue")
        await self._audit_event("run.continue", {"run_id": run.id})
        self._emit(run, RunEventKind.STATUS, {"text": "Continued"})
        run.control.bump_intent()
        run.pause_requested = False
        if run.pause_release is not None:
            run.pause_release.set()
            self._resume_working(run)
        elif run.state is RunState.WORKING:
            self._set_state(run, RunState.WORKING, "")
        return self._snapshot(run)

    # -- Session 7: durable runs (additive) ------------------------------------------------

    def note_status(self, run_id: RunId, text: str) -> None:
        """A plain status line in the run's timeline (Session 7: "Stored 3 finished results
        …"). Never a steer, never the owner's words."""
        run = self._runs.get(run_id)
        if run is not None and not run.state.is_terminal:
            self._emit(run, RunEventKind.STATUS, {"text": text[:MAX_STEP_CHARS]})

    def current_prompt_id(self, run_id: RunId) -> str | None:
        """The request id of a working run's current prompt (Session 7: Compact Now is tied to
        that prompt, so a later resume never inherits it), else None."""
        run = self._runs.get(run_id)
        if run is None or run.state.is_terminal:
            return None
        return run_prompt_id(run.id, run.attempts)

    def set_durability(self, durable: Any | None) -> None:
        """``RunDurabilityPort``: every checkpoint and every run end is handed to it (it only
        enqueues; it persists off the loop)."""
        self._durable = durable

    def _durable_checkpoint(self, run: _Run) -> None:
        durable = self._durable
        if durable is None:
            return
        try:
            refs = run.control.checkpoints
            marks = tuple(CheckpointMark(ref.checkpoint, ref.step, ref.label, ref.created_ms,
                                         run.control.checkpoint_history_len(ref.checkpoint) or 0)
                          for ref in refs)
            durable.on_checkpoint(RunDurableState(
                run_id=run.id, spec_json=json.dumps(run.spec.to_wire(), sort_keys=True),
                model=run.spec.model or "", scope=scope_for_workspace(run.spec.workspace_id).wire,
                step=run.control.current_step, attempts=run.attempts,
                session_id=run.session_id, intent_revision=run.control.intent_revision,
                last_seq=run.seq, checkpoints=marks,
                # A copy of the list (it keeps growing). Its Content objects are shared: the
                # orchestrator never mutates one in place (notes replace the last turn).
                history=tuple(run.control.history or ()),
                background=run.background, lead_session=run.spec.lead_session or ""))
        except Exception:
            logger.warning("durable checkpoint skipped", exc_info=True)

    def restore(self, records: Sequence[Any], *,
                reason: str = RESTORED_REASON) -> Sequence[RunId]:
        """Runs that were working when the app closed come back STOPPED (never paused), with
        their exact conversation, checkpoints, prompt attempts and chat, so Resume and rewind
        work. Nothing about access comes back: approvals and grants are asked for again."""
        restored: list[RunId] = []
        for record in records:
            run_id = RunId(record.run_id)
            if run_id in self._runs or record.history is None:
                continue
            try:
                wire = json.loads(record.spec_json)
                # These fields are host-only. Reapply them only from the saved spec.
                if not isinstance(wire, dict):
                    raise ValueError("invalid saved run spec")
                held = wire.pop("held_edits", False)
                lead = wire.pop("lead_session", None) or record.lead_session or None
                spec = replace(RunSpec.from_wire(wire), lead_session=lead, held_edits=held)
            except (ValueError, TypeError):
                logger.warning("a saved run could not be read back")
                continue
            now = self._clock.wall_ms()
            run = _Run(run_id, spec, spec.budget, None, now)
            run.events = deque(maxlen=self._max_events)
            run.control = self._restored_control(run)
            run.control.restore(
                record.history,
                [(CheckpointRef(m.checkpoint, m.step, m.label or f"Step {m.step}",
                                m.created_ms), m.history_len) for m in record.checkpoints],
                intent_revision=record.intent_revision,
                resume_text=f"{RESUME_TEXT} {interruption_note(tuple(record.pending_calls))}")
            run.attempts, run.session_id = record.attempts, record.session_id
            run.background = bool(record.background)
            run.state, run.ended_ms, run.reason = RunState.STOPPED, now, reason
            run.step = "Stopped"
            self._runs[run_id] = run
            self._emit(run, RunEventKind.STATUS, {"text": reason})
            restored.append(run_id)
        return restored

    def _restored_control(self, run: _Run) -> RunControl:
        # A function of its own so each lambda closes over this run (not the loop variable).
        return RunControl(run.id, emit=lambda kind, payload: self._emit(run, kind, payload),
                          clock=self._clock, gate=lambda step: self._gate(run, step))

    def _reopen(self, run: _Run, reason: str = "Rewound") -> None:
        """An ended run goes on (a rewind or resume): back in the queue with the same id."""
        run.ended_ms, run.error, run.stop_reason, run.reason = None, None, "", ""
        run.pause_requested = False
        run.step, run.held, run.requeues = "Queued", False, 0
        self._set_state(run, RunState.QUEUED, reason)
        self._pump()

    async def set_budget(self, run_id: RunId, budget: RunBudget) -> RunSnapshot:
        run = self._live(run_id)
        run.budget = budget
        question = run.question
        if question is not None and not self._exceeded(run):
            self._resolve(run, QuestionChoice.CONTINUE.value)
        self._publish(run, force=True)
        return self._snapshot(run)

    async def set_background(self, run_id: RunId, on: bool = True) -> RunSnapshot:
        run = self._get(run_id)
        if run.background != bool(on):
            run.background = bool(on)
            self._publish(run, force=True)
        return self._snapshot(run)

    async def answer(self, run_id: RunId, question_id: str, choice: str) -> None:
        run = self._live(run_id)
        question = run.question
        if question is None or question.question_id != question_id or (
                choice not in question.choices):
            raise UnknownQuestionError(question_id)
        if choice == QuestionChoice.CONTINUE.value:
            if question.limit is not None:
                self._raise_reached_caps(run)
        else:
            run.stop_reason = ("Stopped at the budget" if question.limit is not None
                               else "Stopped at the daily limit")
        await self._audit_event("run.answer", {"run_id": run.id, "question_id": question_id,
                                               "choice": choice})
        self._resolve(run, choice)

    # -- composition-root hooks ------------------------------------------------------

    def interrupt_drivers(self) -> tuple[asyncio.Task[None], ...]:
        """Stop admitting work and cancel drivers, including those still preparing a session.

        The host drains these together with the prompt tasks they have already registered.
        """
        self._shutting_down = True
        drivers = tuple(run.driver for run in self._runs.values() if run.driver is not None)
        for driver in drivers:
            driver.cancel()
        return drivers

    def hooks_for(self, request_id: str) -> RunControl | None:
        """The orchestrator's lookup: a live run's steering hooks for its current prompt,
        else None (a chat)."""
        run_id = run_id_of(request_id)
        run = self._runs.get(run_id) if run_id is not None else None
        if (run is None or run.state.is_terminal
                or request_id != run_prompt_id(run.id, run.attempts)):
            return None
        return run.control

    async def client_disconnected(self, client: object) -> None:
        for run in list(self._runs.values()):
            if run.client is client and not run.background and not run.state.is_terminal:
                await self._stop(run, "The app disconnected")

    # -- internals: lifecycle --------------------------------------------------------

    def _get(self, run_id: RunId) -> _Run:
        run = self._runs.get(run_id)
        if run is None:
            raise RunNotFoundError(run_id)
        return run

    def _live(self, run_id: RunId) -> _Run:
        run = self._get(run_id)
        if run.state.is_terminal:
            raise RunEndedError(run_id)
        return run

    @property
    def governor(self) -> ConcurrencyGovernor:
        return self._governor

    def capacity_changed(self) -> None:
        """A slot outside the runs freed up (an owner chat finished): admit queued runs."""
        self._pump()

    def _pump(self) -> None:
        if self._shutting_down:
            return
        in_use = float(sum(run.occupies_slot for run in self._runs.values()))
        if self._external_load is not None:
            in_use += self._external_load()
        for run in list(self._runs.values()):
            if run.state is not RunState.QUEUED or run.driver is not None or run.held:
                continue
            if not self._governor.fits(in_use, 1.0):
                return
            run.driver = asyncio.get_running_loop().create_task(self._drive(run))
            in_use += 1

    async def _drive(self, run: _Run) -> None:
        if run.working_since is None:
            run.working_since = self._clock.monotonic_ms()
        run.step = "Starting"
        self._set_state(run, RunState.WORKING)
        handle = RunHandle(self, run)
        try:
            outcome = await self._executor.execute(handle)
        except asyncio.CancelledError:  # an owner's stop sets stop_reason, which _finish prefers
            outcome = RunOutcome(RunState.STOPPED, reason=RESTARTED_REASON)
        except Exception as exc:  # an executor bug must not take the manager down
            logger.warning("run %s: executor failed (%s)", run.id, type(exc).__name__)
            outcome = RunOutcome(RunState.FAILED, error=str(exc) or type(exc).__name__)
        finally:
            run.driver = None
        if outcome.requeue and not run.stop_reason:
            run.held, run.step = True, "Queued"
            self._set_state(run, RunState.QUEUED, "Waiting for a free slot")
            delay = min(MAX_REQUEUE_DELAY_S, self._requeue_delay_s * 2 ** run.requeues)
            run.requeues += 1
            asyncio.get_running_loop().call_later(delay, self._release, run.id)
        else:
            self._finish(run, outcome)
        self._pump()

    def _release(self, run_id: RunId) -> None:
        if (run := self._runs.get(run_id)) is not None:
            run.held = False
            self._pump()

    async def _stop(self, run: _Run, reason: str) -> None:
        if run.state.is_terminal:
            return
        run.stop_reason = run.stop_reason or reason
        if run.driver is None:  # queued (or held): it never started this time round
            self._finish(run, RunOutcome(RunState.STOPPED, reason=run.stop_reason))
            self._pump()
            return
        if run.question is not None:
            self._resolve(run, QuestionChoice.STOP.value)
        await self._executor.stop(RunHandle(self, run))

    def _finish(self, run: _Run, outcome: RunOutcome) -> None:
        if run.state.is_terminal:
            return
        state = RunState.STOPPED if run.stop_reason else outcome.state
        if not state.is_terminal:
            state = RunState.FAILED
        run.ended_ms = self._clock.wall_ms()
        run.reason = (run.stop_reason or outcome.reason)[:MAX_REASON_CHARS]
        run.error = (outcome.error or None) if state is RunState.FAILED else None
        if run.error is not None:
            run.error = run.error[:MAX_ERROR_CHARS]
        run.approvals_waiting = 0
        if run.question is not None:
            self._resolve(run, QuestionChoice.STOP.value)
        run.pause_requested = False
        if run.pause_release is not None:
            run.pause_release.set()
        run.control.drop_pending()
        run.step = {RunState.DONE: "Done", RunState.FAILED: "Failed"}.get(state, "Stopped")
        self._set_state(run, state, run.reason)
        finished: dict[str, Any] = {"outcome": state.value, "task_id": run.task_id}
        if outcome.sentence:
            finished["sentence"] = outcome.sentence
        if run.error:
            finished["error"] = run.error
        self._emit(run, RunEventKind.FINISHED, finished)
        run.finished_seq = run.seq
        if self._durable is not None:
            try:
                self._durable.on_finish(run.id)
            except Exception:
                logger.warning("durable run end not recorded", exc_info=True)
        self._evict()

    def _evict(self) -> None:
        ended = [run for run in self._runs.values() if run.state.is_terminal]
        for run in ended[:max(0, len(ended) - self._max_ended)]:
            del self._runs[run.id]
            for queue in run.subscribers:
                queue.put_nowait(None)

    # -- internals: budget -----------------------------------------------------------

    def _exceeded(self, run: _Run) -> BudgetLimit | None:
        return run.budget.exceeded(tokens=run.tokens, seconds=self._elapsed_s(run),
                                   cost_usd=run.cost_usd)

    def _elapsed_s(self, run: _Run) -> float:
        if run.working_since is None:
            return 0.0
        return max(0, self._clock.monotonic_ms() - run.working_since) / 1000

    def _used(self, run: _Run, limit: BudgetLimit) -> float:
        return {BudgetLimit.TOKENS: float(run.tokens), BudgetLimit.TIME: self._elapsed_s(run),
                BudgetLimit.COST: run.cost_usd}[limit]

    def _raise_reached_caps(self, run: _Run) -> None:
        """"Continue": every cap the run has reached grows by its original amount."""
        def grown(limit: BudgetLimit) -> float | None:
            cap = run.budget.cap(limit)
            step = run.spec.budget.cap(limit) or cap
            if cap is None or step is None:
                return cap
            while self._used(run, limit) >= cap:
                cap += step
            return cap

        tokens, seconds = grown(BudgetLimit.TOKENS), grown(BudgetLimit.TIME)
        run.budget = RunBudget(
            max_tokens=None if tokens is None else int(tokens),
            max_seconds=None if seconds is None else int(seconds),
            max_cost_usd=grown(BudgetLimit.COST))

    async def _gate(self, run: _Run, step: int) -> None:
        """Before every model call: fold in usage, wait on the owner if over budget, then
        park if the owner asked to pause after this step."""
        async with run.rewinding:  # a rewind in progress finishes its file undo first
            pass
        handle = RunHandle(self, run)
        if (usage := current_usage_snapshot()) is not None:
            handle.record_usage(usage)
        while (limit := self._exceeded(run)) is not None:
            cap = run.budget.cap(limit)
            assert cap is not None
            used = self._used(run, limit)
            question = _Question(f"q-{uuid.uuid4().hex[:12]}", limit,
                                 asyncio.get_running_loop().create_future())
            run.question = question
            self._set_state(run, RunState.NEEDS_YOU, BUDGET_REASON)
            self._emit(run, RunEventKind.BUDGET, {
                "limit": limit.value, "cap": cap,
                "used": int(used) if limit is not BudgetLimit.COST else round(used, 4)})
            self._emit(run, RunEventKind.QUESTION, {
                "question_id": question.question_id, "text": _budget_text(limit, used, cap),
                "choices": list(question.choices)})
            with exempt_from_prompt_timeout():
                choice = await question.future
            if run.question is question:
                run.question = None
            if choice == QuestionChoice.STOP.value or run.stop_reason:
                await self._stop(run, "Stopped at the budget")
                raise asyncio.CancelledError("Stopped at the budget")
            self._resume_working(run)
        while self._spend_gate is not None and not self._spend_allowed():
            question = _Question(f"q-{uuid.uuid4().hex[:12]}", None,
                                 asyncio.get_running_loop().create_future())
            run.question = question
            self._set_state(run, RunState.NEEDS_YOU, DAILY_LIMIT_REASON)
            self._emit(run, RunEventKind.QUESTION, {
                "question_id": question.question_id, "text": f"{DAILY_LIMIT_REASON}.",
                "choices": list(question.choices)})
            with exempt_from_prompt_timeout():
                choice = await question.future
            if run.question is question:
                run.question = None
            if choice == QuestionChoice.STOP.value or run.stop_reason:
                await self._stop(run, "Stopped at the daily limit")
                raise asyncio.CancelledError("Stopped at the daily limit")
            self._resume_working(run)
        if run.pause_requested and not run.stop_reason:
            await self._park(run, step)

    async def _park(self, run: _Run, step: int) -> None:
        run.pause_requested = False
        release = run.pause_release = asyncio.Event()
        paused_at = self._clock.monotonic_ms()
        reason = f"Paused after step {step - 1}" if step > 1 else "Paused before the first step"
        self._set_state(run, RunState.PAUSED, reason)
        self._emit(run, RunEventKind.STATUS, {"text": reason})
        try:
            with exempt_from_prompt_timeout():
                await release.wait()  # a stop cancels this wait like any step
        finally:
            run.pause_release = None
            if run.working_since is not None:  # time paused is not working time (max_seconds)
                run.working_since += max(0, self._clock.monotonic_ms() - paused_at)
        if run.stop_reason:
            raise asyncio.CancelledError(run.stop_reason)

    def _resume_working(self, run: _Run) -> None:
        self._set_state(run, RunState.NEEDS_YOU if run.approvals_waiting else RunState.WORKING,
                        APPROVAL_REASON if run.approvals_waiting else "")

    def _spend_allowed(self) -> bool:
        gate = self._spend_gate
        if gate is None:
            return True
        try:
            return bool(getattr(gate.check(), "allowed", True))
        except Exception as exc:  # a broken ledger must not stop every run
            logger.warning("spend gate check failed: %s", type(exc).__name__)
            return True

    def _deliver_to_computer(self, text: str) -> bool:
        try:
            return bool(self._computer_steer is not None and self._computer_steer(text))
        except Exception as exc:  # the session may have just ended: the note waits instead
            logger.debug("computer steer not delivered: %s", type(exc).__name__)
            return False

    def _resolve(self, run: _Run, choice: str) -> None:
        question, run.question = run.question, None
        if question is not None and not question.future.done():
            question.future.set_result(choice)

    # -- internals: events -----------------------------------------------------------

    def _emit(self, run: _Run, kind: RunEventKind, payload: dict[str, Any]) -> None:
        run.seq += 1
        event = RunEvent(run.id, run.seq, kind, payload, at_ms=self._clock.wall_ms())
        run.events.append(event)
        for queue in (*run.subscribers, *self._watchers):
            if queue.qsize() >= MAX_SUBSCRIBER_BACKLOG:  # a reader that stopped reading
                queue.put_nowait(None)
                run.subscribers.discard(queue)
                self._watchers.discard(queue)
                continue
            queue.put_nowait(event)
        if kind in (RunEventKind.PIN, RunEventKind.CHECKPOINT):
            self._publish(run, force=True)
        if kind is RunEventKind.CHECKPOINT and self._durable is not None:
            self._durable_checkpoint(run)

    def _set_state(self, run: _Run, state: RunState, reason: str = "") -> None:
        run.state, run.reason = state, reason[:MAX_REASON_CHARS]
        self._publish(run, force=True)

    def _publish(self, run: _Run, *, force: bool = False) -> None:
        """A ``state`` event (sent as ``run.state`` with the snapshot); usage and step
        changes at most every 500 ms, the rest at once."""
        now = self._clock.monotonic_ms()
        if not force and run.last_publish is not None and (
                now - run.last_publish < PUBLISH_INTERVAL_MS):
            if not run.publish_pending:
                run.publish_pending = True
                asyncio.get_running_loop().call_later(
                    PUBLISH_INTERVAL_MS / 1000, self._flush, run.id)
            return
        run.last_publish, run.publish_pending = now, False
        self._emit(run, RunEventKind.STATE, {"state": run.state.value, "reason": run.reason})

    def _flush(self, run_id: RunId) -> None:
        run = self._runs.get(run_id)
        if run is not None and run.publish_pending:
            self._publish(run, force=True)

    def _snapshot(self, run: _Run) -> RunSnapshot:
        return RunSnapshot(
            id=run.id, spec=replace(run.spec, budget=run.budget), state=run.state,
            step=run.step, started_ms=run.started_ms, tokens=run.tokens,
            cost_usd=run.cost_usd, files_touched=run.files_touched,
            approvals_waiting=run.approvals_waiting, step_index=run.control.current_step,
            ended_ms=run.ended_ms, last_seq=run.seq, reason=run.reason, error=run.error,
            background=run.background, task_id=run.task_id,
            pinned_rules=run.control.pinned_rules,
            checkpoints=run.control.checkpoints[-MAX_CHECKPOINTS_IN_SNAPSHOT:])

    async def _audit_event(self, name: str, data: dict[str, Any]) -> None:
        if self._audit is None:
            return
        try:
            await self._audit(name, data)
        except Exception as exc:  # the audit must not break steering
            logger.warning("run audit %s failed: %s", name, type(exc).__name__)
