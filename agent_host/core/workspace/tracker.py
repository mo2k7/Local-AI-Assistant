"""One run's layout over time.

A new intent takes over only after two consecutive tool signals agree on it (silence keeps
the streak; any other intent restarts it), so one stray call never flips the panels. A
pinned layout never moves. Undo walks back one change at a time and pins the result, so the
engine doesn't immediately undo the owner's undo.
"""

from __future__ import annotations

from typing import Final

from agent_host.contracts.types.runs import RunId
from agent_host.contracts.types.workspace_layout import (
    LayoutIntent, LayoutReason, RunLayout, layout_for,
)

SWITCH_AFTER: Final = 2
MAX_HISTORY: Final = 20


class LayoutTracker:
    def __init__(self, run_id: RunId | str, initial: RunLayout) -> None:
        self._run_id = str(run_id)
        self._current = initial
        self._history: list[LayoutIntent] = []
        self._pending: LayoutIntent | None = None
        self._streak = 0
        self._reason_before_pin = initial.reason

    @property
    def current(self) -> RunLayout:
        return self._current

    def _change(self, intent: LayoutIntent, reason: LayoutReason, *, pinned: bool,
                remember_previous: bool) -> RunLayout:
        if remember_previous and intent is not self._current.intent:
            self._history = [*self._history, self._current.intent][-MAX_HISTORY:]
        self._pending, self._streak = None, 0
        self._current = layout_for(self._run_id, intent, reason=reason, pinned=pinned,
                                   layout_seq=self._current.layout_seq + 1,
                                   can_undo=bool(self._history))
        return self._current

    def observe(self, intent: LayoutIntent | None) -> RunLayout | None:
        """Feed one tool signal. Returns the new layout when it switches, else None."""
        if intent is None or self._current.pinned:
            return None
        if intent is self._current.intent:
            self._pending, self._streak = None, 0
            return None
        if intent is self._pending:
            self._streak += 1
        else:
            self._pending, self._streak = intent, 1
        if self._streak < SWITCH_AFTER:
            return None
        return self._change(intent, LayoutReason.CLASSIFIED, pinned=False,
                            remember_previous=True)

    def pin(self) -> RunLayout:
        if self._current.pinned:
            return self._current
        self._reason_before_pin = self._current.reason
        return self._change(self._current.intent, LayoutReason.PINNED, pinned=True,
                            remember_previous=False)

    def unpin(self) -> RunLayout:
        if not self._current.pinned:
            return self._current
        reason = (self._reason_before_pin if self._current.reason is LayoutReason.PINNED
                  else self._current.reason)
        return self._change(self._current.intent, reason, pinned=False,
                            remember_previous=False)

    def undo(self) -> RunLayout | None:
        if not self._history:
            return None
        *rest, previous = self._history
        self._history = rest
        return self._change(previous, LayoutReason.UNDONE, pinned=True, remember_previous=False)

    def refine_initial(self, intent: LayoutIntent, reason: LayoutReason) -> RunLayout | None:
        """Replace the first layout (a late hint). None once anything changed it."""
        if self._current.layout_seq != 1 or self._current.pinned \
                or intent is self._current.intent:
            return None
        return self._change(intent, reason, pinned=False, remember_previous=False)

    def choose(self, intent: LayoutIntent) -> RunLayout:
        """The owner picked this layout: show it and keep it."""
        return self._change(intent, LayoutReason.OWNER, pinned=True, remember_previous=True)
