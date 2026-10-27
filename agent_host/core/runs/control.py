"""Per-run steering: the owner's notes, pinned rules, checkpoints and the interrupt scope.

The orchestrator consults a run's ``RunStepHooks`` at step boundaries only: right before
each model call, and when the model gives its final answer. A note is never spliced into a
model call that is streaming (docs/runs-protocol.md §5). Event loop only.
"""

from __future__ import annotations

import asyncio
import uuid
from collections.abc import Awaitable, Callable
from dataclasses import dataclass
from types import TracebackType
from typing import Any, Final, Protocol

from agent_host.contracts.ports.clock import Clock
from agent_host.contracts.types.runs import (
    MAX_PINNED_RULES,
    MAX_STEER_CHARS,
    CheckpointRef,
    PinnedRule,
    RunEventKind,
    RunId,
    SteerHow,
    SteerStatus,
)

STEER_PREFIX: Final = "[Owner steering] "
PINNED_RULES_HEADER: Final = (
    "Standing rules from the owner (added during this task; follow them until the task ends):"
)
INTERRUPTED_TEXT: Final = "Interrupted by the owner before it finished."
RESUME_TEXT: Final = "Go on from where you stopped."
MAX_CHECKPOINTS: Final = 50

Emit = Callable[[RunEventKind, dict[str, Any]], None]


class StepInterrupted(Exception):
    """The owner interrupted the step that was running (⌘.)."""

    def __init__(self) -> None:
        super().__init__(INTERRUPTED_TEXT)


class RunStepHooks(Protocol):
    """What the orchestrator asks of a run. ``history`` is the orchestrator's own list of
    model-SDK turns: core only measures and cuts it, the orchestrator adds the notes."""

    async def before_model_call(self, *, step: int, history: list[Any]) -> list[str]: ...
    def pinned_block(self) -> str: ...
    def at_turn_end(self, *, step: int) -> list[str]: ...
    def step_scope(self) -> _StepScope: ...
    def attach_history(self, history: list[Any]) -> None: ...
    def initial_history(self) -> list[Any] | None: ...
    def label_step(self, step: int, label: str) -> None: ...


@dataclass
class _Steer:
    steer_id: str
    text: str
    how: SteerHow


class _StepScope:
    """Like ``asyncio.timeout``: an interrupt cancels the task, the exit turns it into
    ``StepInterrupted``. A cancel that isn't ours (the owner's Stop) always propagates."""

    def __init__(self, control: RunControl) -> None:
        self._control = control
        self._task: asyncio.Task[Any] | None = None
        self._entry_cancels = 0
        self._interrupted = False

    async def __aenter__(self) -> None:
        self._task = asyncio.current_task()
        self._entry_cancels = self._task.cancelling() if self._task is not None else 0
        self._control._scope = self

    async def __aexit__(self, exc_type: type[BaseException] | None, exc: BaseException | None,
                        tb: TracebackType | None) -> bool:
        if self._control._scope is self:
            self._control._scope = None
        if not self._interrupted or self._task is None:
            return False
        remaining = self._task.uncancel()
        if exc_type is not None and issubclass(exc_type, asyncio.CancelledError):
            if remaining <= self._entry_cancels:
                raise StepInterrupted() from exc
        return False

    def interrupt(self) -> bool:
        if self._interrupted or self._task is None or self._task.done():
            return False
        self._interrupted = True
        self._task.cancel(msg="run.interrupt")
        return True


class RunControl:
    """The steering state of one run (implements ``RunStepHooks``)."""

    def __init__(self, run_id: RunId, *, emit: Emit, clock: Clock,
                 gate: Callable[[int], Awaitable[None]] | None = None) -> None:
        self.run_id = run_id
        self._emit, self._clock, self._gate = emit, clock, gate
        self._pending: list[_Steer] = []
        self._rules: list[PinnedRule] = []
        self._checkpoints: list[tuple[CheckpointRef, int]] = []
        self._checkpoint_counter = 0
        self._labels: dict[int, str] = {}
        self._history: list[Any] | None = None
        self._initial: list[Any] | None = None
        self._rewind_len: int | None = None
        self._resuming = False
        self._scope: _StepScope | None = None
        self._step = 0
        # Session 7: the intent revision every dispatch is fenced by (steer, pin, unpin,
        # rewind, resume, pause, continue each move it), and the resume note's text.
        self._intent_revision = 0
        self._resume_text = RESUME_TEXT

    # -- owner actions ---------------------------------------------------------------

    def steer(self, text: str, how: SteerHow) -> str:
        if not isinstance(text, str) or not text.strip() or len(text) > MAX_STEER_CHARS:
            raise ValueError(f"A note must be 1-{MAX_STEER_CHARS} characters")
        steer = _Steer(f"steer-{uuid.uuid4().hex[:12]}", text, SteerHow(how))
        self._pending.append(steer)
        self._intent_revision += 1
        self._emit(RunEventKind.STEER, {"steer_id": steer.steer_id, "text": text,
                                        "how": steer.how.value})
        self._status(steer, SteerStatus.SENT)
        if steer.how is SteerHow.QUEUE:
            self._status(steer, SteerStatus.QUEUED)
        elif steer.how is SteerHow.INTERRUPT and self._scope is not None:
            if self._scope.interrupt():
                self._status(steer, SteerStatus.INTERRUPTED)
        return steer.steer_id

    def record_delivered(self, text: str, how: SteerHow) -> str:
        """A note another engine took at once (the live computer-use session)."""
        if not isinstance(text, str) or not text.strip() or len(text) > MAX_STEER_CHARS:
            raise ValueError(f"A note must be 1-{MAX_STEER_CHARS} characters")
        steer = _Steer(f"steer-{uuid.uuid4().hex[:12]}", text, SteerHow(how))
        self._intent_revision += 1
        self._emit(RunEventKind.STEER, {"steer_id": steer.steer_id, "text": text,
                                        "how": steer.how.value})
        self._status(steer, SteerStatus.SENT)
        self._status(steer, SteerStatus.APPLIED, self._step)
        return steer.steer_id

    def pin(self, text: str) -> PinnedRule:
        if len(self._rules) >= MAX_PINNED_RULES:
            raise ValueError(f"A run can have at most {MAX_PINNED_RULES} pinned rules")
        rule = PinnedRule(f"rule-{uuid.uuid4().hex[:8]}", text)
        self._rules.append(rule)
        self._intent_revision += 1
        self._emit(RunEventKind.PIN, {"rule_id": rule.rule_id, "text": rule.text, "pinned": True})
        return rule

    def unpin(self, rule_id: str) -> bool:
        for index, rule in enumerate(self._rules):
            if rule.rule_id == rule_id:
                del self._rules[index]
                self._intent_revision += 1
                self._emit(RunEventKind.PIN, {"rule_id": rule.rule_id, "text": rule.text,
                                              "pinned": False})
                return True
        return False

    def request_rewind(self, checkpoint: str, *,
                       resumed_history: list[Any] | None) -> None:
        """Cut the conversation back to ``checkpoint`` at the next boundary.

        ``resumed_history`` (an ended run being resumed) is handed to the orchestrator as
        its starting conversation instead. Raises ``KeyError`` for an unknown checkpoint.
        """
        index = next((i for i, (ref, _) in enumerate(self._checkpoints)
                      if ref.checkpoint == checkpoint), None)
        if index is None:
            raise KeyError(checkpoint)
        history_len = self._checkpoints[index][1]
        del self._checkpoints[index + 1:]
        self._intent_revision += 1
        if resumed_history is not None:
            self._initial = resumed_history
            self._rewind_len = None
        else:
            self._rewind_len = history_len

    def request_resume(self) -> None:
        """An ended run goes on with its whole conversation (nothing undone): its next
        prompt starts from it and is told to go on."""
        if self._history is not None:
            self._initial = list(self._history)
        self._resuming = True
        self._intent_revision += 1

    # -- Session 7: durable runs (additive) -----------------------------------------------

    @property
    def intent_revision(self) -> int:
        return self._intent_revision

    def bump_intent(self) -> None:
        """The task's direction changed (pause / continue)."""
        self._intent_revision += 1

    def restore(self, history: list[Any], checkpoints: list[tuple[CheckpointRef, int]], *,
                intent_revision: int = 0, resume_text: str | None = None) -> None:
        """A run brought back after the app closed: its exact conversation and checkpoints,
        so both Resume and rewind-to-checkpoint work. ``resume_text`` replaces the resume
        note once (it says what may have happened while the app was closed)."""
        self._history = list(history)
        self._checkpoints = list(checkpoints)[-MAX_CHECKPOINTS:]
        numbers = [int(ref.checkpoint.rsplit("-", 1)[-1]) for ref, _ in self._checkpoints
                   if ref.checkpoint.rsplit("-", 1)[-1].isdigit()]
        self._checkpoint_counter = max(numbers, default=0)
        self._intent_revision = max(self._intent_revision, intent_revision)
        if resume_text:
            self._resume_text = resume_text

    def interrupt_step(self) -> bool:
        """Cancel the step that is running (a rewind replaces it)."""
        return self._scope.interrupt() if self._scope is not None else False

    def drop_pending(self) -> int:
        """The run ended: every note that hasn't landed is dropped."""
        dropped, self._pending = self._pending, []
        for steer in dropped:
            self._status(steer, SteerStatus.DROPPED)
        return len(dropped)

    # -- read side -------------------------------------------------------------------

    @property
    def pinned_rules(self) -> tuple[PinnedRule, ...]:
        return tuple(self._rules)

    @property
    def checkpoints(self) -> tuple[CheckpointRef, ...]:
        return tuple(ref for ref, _ in self._checkpoints)

    def checkpoint_history_len(self, checkpoint: str) -> int | None:
        return next((n for ref, n in self._checkpoints if ref.checkpoint == checkpoint), None)

    @property
    def history(self) -> list[Any] | None:
        return self._history

    @property
    def current_step(self) -> int:
        return self._step

    # -- RunStepHooks ----------------------------------------------------------------

    async def before_model_call(self, *, step: int, history: list[Any]) -> list[str]:
        """Run the gate, apply a pending rewind, take a checkpoint; return the notes to add."""
        if self._gate is not None:
            await self._gate(step)
        if self._rewind_len is not None:
            del history[self._rewind_len:]
            self._rewind_len = None
        elif step > 1:
            self._take_checkpoint(step - 1, len(history))
        self._step = step
        ready = [s for s in self._pending if s.how is not SteerHow.QUEUE]
        self._pending = [s for s in self._pending if s.how is SteerHow.QUEUE]
        for steer in ready:
            self._status(steer, SteerStatus.APPLIED, step)
        notes = [STEER_PREFIX + steer.text for steer in ready]
        if self._resuming:  # the owner pressed Resume: the model is told, once
            self._resuming = False
            notes.insert(0, STEER_PREFIX + self._resume_text)
            self._resume_text = RESUME_TEXT
        return notes

    def pinned_block(self) -> str:
        if not self._rules:
            return ""
        return "\n".join([PINNED_RULES_HEADER, *(f"- {rule.text}" for rule in self._rules)])

    def at_turn_end(self, *, step: int) -> list[str]:
        """Notes still waiting when the model answers: the run continues with them."""
        ready, self._pending = self._pending, []
        for steer in ready:
            self._status(steer, SteerStatus.APPLIED, step + 1)
        return [STEER_PREFIX + steer.text for steer in ready]

    def step_scope(self) -> _StepScope:
        return _StepScope(self)

    def attach_history(self, history: list[Any]) -> None:
        self._history = history

    def initial_history(self) -> list[Any] | None:
        initial, self._initial = self._initial, None
        return initial

    def label_step(self, step: int, label: str) -> None:
        self._labels[step] = label[:80]

    # -- internals -------------------------------------------------------------------

    def _take_checkpoint(self, step: int, history_len: int) -> None:
        if self._checkpoints and self._checkpoints[-1][1] == history_len:
            return
        self._checkpoint_counter += 1
        ref = CheckpointRef(f"ckpt-{self._checkpoint_counter:04d}", step,
                            self._labels.get(step, f"After step {step}"),
                            self._clock.wall_ms())
        self._checkpoints.append((ref, history_len))
        del self._checkpoints[:-MAX_CHECKPOINTS]
        self._emit(RunEventKind.CHECKPOINT, {"checkpoint": ref.checkpoint, "step": ref.step,
                                             "label": ref.label})

    def _status(self, steer: _Steer, status: SteerStatus, step: int | None = None) -> None:
        self._emit(RunEventKind.STEER_STATUS, {"steer_id": steer.steer_id,
                                               "status": status.value, "step": step})
