# agent_host/computer_use/controls.py
"""Owner controls for a live computer-use session: pause, stop, take over, step mode,
steering and undo.

``SessionControls`` is the one object the IPC handlers (``computer.control`` and
``computer.steer``) poke. Every method is synchronous and safe to call from any coroutine
on the session's event loop; the session observes the effects at well-defined points:

* ``cancel_scope()`` wraps the slow, side-effect-free waits (the model call, the guard
  card, an ``ask_user`` question). An interrupting control cancels exactly those, within
  one event-loop turn, and the waiter gets ``Interrupted`` instead of a result.
* Nothing here ever cancels an ``act`` in flight: a stop or take-over lets the act return,
  and the session halts or waits before the next one.
* ``generation`` increases with every interrupting control, so the session can tell that
  a plan made before the owner spoke (or paused, or asked for undo) is out of date.

Ring rule: standard library only.
"""

import asyncio
from collections.abc import Awaitable, Callable, Iterator
from contextlib import contextmanager
from dataclasses import dataclass
from typing import Any, Literal, TypeVar

T = TypeVar("T")

Mode = Literal["auto", "step"]
StepDecision = Literal["go", "skip", "interrupted"]

MODES = ("auto", "step")
STEER_KINDS = ("say", "type", "point")

#: Controls that interrupt the model call (and invalidate a plan not yet acted on).
INTERRUPTING = frozenset({"pause", "stop", "take_over", "steer", "undo", "feedback"})
#: Controls that interrupt an owner-facing wait (guard card, ask_user question).
WAIT_INTERRUPTING = frozenset({"pause", "stop", "take_over", "undo"})
#: Only a stop interrupts reading the screen.
STOP_ONLY = frozenset({"stop"})
#: Ruling 110: a stop or an owner hold (pause, take-over) interrupts reading the screen;
#: a hold is an interruption (wait, then look again), never a perception failure.
PERCEIVE_INTERRUPTING = frozenset({"stop", "pause", "take_over", "feedback"})


class Interrupted(Exception):
    """A wait inside a ``cancel_scope`` was cancelled by an owner control (``kind``)."""

    def __init__(self, kind: str) -> None:
        super().__init__(kind)
        self.kind = kind


@dataclass(frozen=True)
class SteerEvent:
    """One ``computer.steer`` message from the owner."""

    kind: str
    text: str | None = None
    point: tuple[float, float] | None = None
    element_id: int | None = None
    ask_id: str | None = None


class CancelScope:
    """Runs awaitables that an owner control may cancel (see ``SessionControls``)."""

    def __init__(self, on: frozenset[str]) -> None:
        self.on = on
        self.interrupted_by: str | None = None
        self._tasks: set[asyncio.Future[Any]] = set()

    async def run(self, awaitable: Awaitable[T]) -> T:
        """Await ``awaitable``; raise ``Interrupted`` if a control cancelled it."""
        if self.interrupted_by is not None:
            if asyncio.iscoroutine(awaitable):
                awaitable.close()
            raise Interrupted(self.interrupted_by)
        task = asyncio.ensure_future(awaitable)
        self._tasks.add(task)
        try:
            return await task
        except asyncio.CancelledError:
            current = asyncio.current_task()
            outside = current is not None and current.cancelling() > 0
            if self.interrupted_by is not None and task.cancelled() and not outside:
                raise Interrupted(self.interrupted_by) from None
            raise
        finally:
            self._tasks.discard(task)

    def interrupt(self, kind: str) -> None:
        if kind not in self.on:
            return
        self.interrupted_by = kind
        for task in list(self._tasks):
            task.cancel()


class SessionControls:
    """The owner's levers on one session. All methods are synchronous and async-safe."""

    def __init__(
        self,
        *,
        on_change: Callable[[], None] | None = None,
        on_steer: Callable[[SteerEvent], None] | None = None,
    ) -> None:
        self._on_change = on_change
        self._on_steer = on_steer
        self.mode: Mode = "auto"
        self.feedback_id: str | None = None
        self.paused = False
        self.user_driving = False
        self.stopped = False
        self.awaiting_step = False
        self.generation = 0
        #: Bumped by every switch into step mode (see ``set_mode``).
        self.mode_generation = 0
        self._runnable = asyncio.Event()
        self._runnable.set()
        self._step_event = asyncio.Event()
        self._step_decision: StepDecision | None = None
        self._scopes: set[CancelScope] = set()
        self._undo_requests = 0
        self._handed_back = False

    # -- queries -----------------------------------------------------------------------

    @property
    def runnable(self) -> bool:
        """Whether the agent may act now (a stop also unblocks every wait)."""
        return self.stopped or not (self.paused or self.user_driving or self.feedback_id)

    async def wait_runnable(self) -> None:
        """Wait until neither paused nor driven by the owner (returns at once if stopped)."""
        await self._runnable.wait()

    def take_undo_request(self) -> bool:
        """Consume one pending undo request."""
        if self._undo_requests <= 0:
            return False
        self._undo_requests -= 1
        return True

    def take_handed_back(self) -> bool:
        """Whether the owner handed control back since the last call (consumed)."""
        handed_back, self._handed_back = self._handed_back, False
        return handed_back

    @contextmanager
    def cancel_scope(self, on: frozenset[str] = INTERRUPTING) -> Iterator[CancelScope]:
        """Waits run through the yielded scope are cancelled by the controls in ``on``."""
        scope = CancelScope(on)
        if self.stopped and "stop" in on:
            scope.interrupted_by = "stop"  # after a stop, nothing new may start waiting
        self._scopes.add(scope)
        try:
            yield scope
        finally:
            self._scopes.discard(scope)

    async def wait_step(self) -> StepDecision:
        """Step mode: wait for Go or Skip on the proposed step.

        Returns ``"interrupted"`` when a pause, stop, take-over, steer or undo (or a switch
        back to auto mode, which counts as Go) ended the wait first.
        """
        self._step_decision = None
        self._step_event.clear()
        self.awaiting_step = True
        self._changed()
        try:
            await self._step_event.wait()
        finally:
            self.awaiting_step = False
        decision: StepDecision = (
            self._step_decision if self._step_decision is not None else "interrupted"
        )
        self._changed()
        return decision

    # -- controls ----------------------------------------------------------------------

    def begin_feedback(self, feedback_id: str) -> None:
        if self.stopped:
            raise ValueError("The session has stopped")
        if self.feedback_id == feedback_id:
            return
        if self.feedback_id is not None:
            raise ValueError("Another correction is still being edited")
        self.feedback_id = feedback_id
        self._update_runnable()
        self._interrupt("feedback")

    def end_feedback(self, feedback_id: str) -> None:
        if self.feedback_id != feedback_id:
            raise ValueError("This correction is no longer active")
        self.feedback_id = None
        self._update_runnable()
        self._changed()

    def pause(self) -> None:
        if self.stopped:
            return
        self.paused = True
        self._update_runnable()
        self._interrupt("pause")

    def resume(self) -> None:
        if self.stopped:
            return
        self.paused = False
        self._update_runnable()
        self._changed()

    def stop(self) -> None:
        if self.stopped:
            return
        self.stopped = True
        self._update_runnable()
        self._interrupt("stop")

    def take_over(self) -> None:
        if self.stopped:
            return
        self.user_driving = True
        self._update_runnable()
        self._interrupt("take_over")

    def hand_back(self) -> None:
        if self.stopped or not self.user_driving:
            return
        self.user_driving = False
        # A pause may predate the take-over. The owner's explicit hand-back
        # releases both holds, matching the app's single ownerHolds gate.
        self.paused = False
        self._handed_back = True
        self._update_runnable()
        self._changed()

    def set_mode(self, mode: str) -> None:
        if mode not in MODES:
            raise ValueError(f"unknown mode {mode!r}; use one of {', '.join(MODES)}")
        previous = self.mode
        self.mode = mode  # type: ignore[assignment]
        if mode == "step" and previous != "step":
            # A plan made in auto mode needs a proposal and a Go before it may act. This
            # is its own counter: a Go settles the flip, never another control.
            self.mode_generation += 1
        if mode == "auto" and self.awaiting_step:
            self._decide_step("go")  # leaving step mode approves the proposed step
        self._changed()

    def step_go(self) -> None:
        self._decide_step("go")

    def step_skip(self) -> None:
        self._decide_step("skip")

    def steer(
        self,
        kind: str,
        text: str | None = None,
        point: Any = None,
        element_id: int | None = None,
        ask_id: str | None = None,
    ) -> None:
        """An owner message. ``point`` is ``{"x", "y"}`` or ``(x, y)`` in screen points."""
        if kind not in STEER_KINDS:
            raise ValueError(f"unknown steer kind {kind!r}")
        event = SteerEvent(
            kind=kind,
            text=None if text is None else str(text),
            point=_point(point),
            element_id=element_id if isinstance(element_id, int) else None,
            ask_id=ask_id if isinstance(ask_id, str) and ask_id else None,
        )
        if self._on_steer is not None:
            # The session queues the text, then interrupts, then shows "heard".
            self._on_steer(event)
        else:
            self._interrupt("steer")

    def undo(self) -> None:
        if self.stopped:
            return
        self._undo_requests += 1
        self._interrupt("undo")

    # -- internals ---------------------------------------------------------------------

    def _decide_step(self, decision: StepDecision) -> None:
        if not self.awaiting_step or self._step_decision is not None:
            return
        self._step_decision = decision
        self._step_event.set()

    def _update_runnable(self) -> None:
        if self.runnable:
            self._runnable.set()
        else:
            self._runnable.clear()

    def _interrupt(self, kind: str) -> None:
        if kind in INTERRUPTING:
            self.generation += 1
        for scope in list(self._scopes):
            scope.interrupt(kind)
        if self.awaiting_step:
            self._decide_step("interrupted")
        self._changed()

    def _changed(self) -> None:
        if self._on_change is not None:
            self._on_change()


def _point(value: Any) -> tuple[float, float] | None:
    if isinstance(value, dict):
        x, y = value.get("x"), value.get("y")
    elif isinstance(value, list | tuple) and len(value) == 2:
        x, y = value
    else:
        return None
    if isinstance(x, bool) or isinstance(y, bool):
        return None
    if not isinstance(x, int | float) or not isinstance(y, int | float):
        return None
    return (float(x), float(y))
