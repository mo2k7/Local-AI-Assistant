"""Per-run facts for reports and comparison, gathered from the run manager's events.

The final answer is the answer text after the run's last tool call: text the model wrote
before a tool call was working commentary. Each tool call counts once (on ``executing``).
Live runs are always kept; ended runs are kept up to ``max_ended``, oldest dropped first.
Facts hold owner-visible text, so they travel only in RPC results, never in events.
"""

from __future__ import annotations

from collections import OrderedDict
from collections.abc import Mapping
from dataclasses import dataclass, field
from types import MappingProxyType
from typing import Final

from agent_host.contracts.types.runs import RunEvent, RunEventKind, RunState

MAX_STEP_CHARS: Final = 200
# A little more than the run manager keeps (50): facts of runs it evicted can't be reported.
MAX_ENDED_RUNS: Final = 64


@dataclass(frozen=True)
class RunFacts:
    run_id: str
    answer: str
    answer_truncated: bool
    steps: tuple[str, ...]
    tools: Mapping[str, int]
    approvals: int
    approvals_denied: int
    finished_outcome: str | None


@dataclass
class _Live:
    segment: list[str] = field(default_factory=list)
    segment_chars: int = 0
    truncated: bool = False
    new_segment: bool = False
    steps: list[str] = field(default_factory=list)
    tools: dict[str, int] = field(default_factory=dict)
    approvals: int = 0
    denied: int = 0
    outcome: str | None = None


class RunFactsBook:
    def __init__(self, *, max_ended: int = MAX_ENDED_RUNS, max_answer_chars: int = 64_000,
                 max_steps: int = 200) -> None:
        self._max_ended, self._max_chars, self._max_steps = max_ended, max_answer_chars, max_steps
        self._live: dict[str, _Live] = {}
        self._ended: OrderedDict[str, _Live] = OrderedDict()

    @property
    def max_ended(self) -> int:
        return self._max_ended

    def on_event(self, event: RunEvent) -> None:
        if event.id in self._ended:
            return
        facts = self._live.setdefault(event.id, _Live())
        payload, kind = event.payload, event.kind
        if kind is RunEventKind.TEXT:
            self._append(facts, str(payload.get("delta", "")))
        elif kind is RunEventKind.TOOL and payload.get("status") == "executing":
            facts.new_segment = True
            name = str(payload.get("name", ""))
            facts.tools[name] = facts.tools.get(name, 0) + 1
            if len(facts.steps) < self._max_steps:
                facts.steps.append(str(payload.get("summary", ""))[:MAX_STEP_CHARS])
        elif kind is RunEventKind.APPROVAL:
            facts.approvals += 1
        elif kind is RunEventKind.APPROVAL_RESOLVED and payload.get("decision") != "approved":
            facts.denied += 1
        elif kind is RunEventKind.FINISHED:
            facts.outcome = str(payload.get("outcome", "")) or None
            self._end(event.id)
        elif kind is RunEventKind.STATE and _terminal(payload.get("state")):
            facts.outcome = facts.outcome or str(payload.get("state"))
            self._end(event.id)

    def _append(self, facts: _Live, delta: str) -> None:
        if facts.new_segment:
            facts.segment, facts.segment_chars, facts.truncated = [], 0, False
            facts.new_segment = False
        room = self._max_chars - facts.segment_chars
        if len(delta) > room:
            delta, facts.truncated = delta[:max(room, 0)], True
        if delta:
            facts.segment.append(delta)
            facts.segment_chars += len(delta)

    def _end(self, run_id: str) -> None:
        facts = self._live.pop(run_id, None)
        if facts is None:
            return
        self._ended[run_id] = facts
        while len(self._ended) > self._max_ended:
            self._ended.popitem(last=False)

    def get(self, run_id: str) -> RunFacts | None:
        facts = self._live.get(run_id) or self._ended.get(run_id)
        if facts is None:
            return None
        return RunFacts(run_id=run_id, answer="".join(facts.segment),
                        answer_truncated=facts.truncated, steps=tuple(facts.steps),
                        tools=MappingProxyType(dict(facts.tools)), approvals=facts.approvals,
                        approvals_denied=facts.denied, finished_outcome=facts.outcome)


def _terminal(state: object) -> bool:
    try:
        return RunState(str(state)).is_terminal
    except ValueError:
        return False
