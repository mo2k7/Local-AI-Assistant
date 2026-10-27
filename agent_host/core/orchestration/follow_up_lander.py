"""Today's best-of-N lander: the winner acts under the normal approval cards.

A winner waiting on the owner (its Plan-mode plan card, or a question) already holds the
next step: approving it applies the plan through ``files apply`` as usual. A winner that
finished gets a follow-up run in the owner's chosen mode that carries out its approach;
every change it makes still asks first.
"""

from __future__ import annotations

from typing import Final

from agent_host.contracts.ports.runs import RunManagerPort
from agent_host.contracts.types.mission import BestOfGroup, LandResult
from agent_host.contracts.types.runs import MAX_TASK_CHARS, RunSnapshot, RunSpec, RunState

FOLLOW_UP: Final = ("Carry out this task using the approach from variant {label}. Ask before "
                    "any change, as usual.\n\nTask:\n{task}\n\nChosen approach:\n{answer}")
NO_ANSWER: Final = "(The variant gave no written answer.)"


def follow_up_task(label: str, task: str, answer: str) -> str:
    frame = FOLLOW_UP.format(label=label, task=task, answer="")
    if len(frame) >= MAX_TASK_CHARS:
        task = task[:MAX_TASK_CHARS // 2]
        frame = FOLLOW_UP.format(label=label, task=task, answer="")
    body = answer.strip() or NO_ANSWER
    return frame + body[:MAX_TASK_CHARS - len(frame)]


class FollowUpLander:
    def __init__(self, runs: RunManagerPort) -> None:
        self._runs = runs

    async def land(self, group: BestOfGroup, original: RunSpec, winner: RunSnapshot,
                   answer: str, *, client: object | None = None) -> LandResult:
        if winner.state is RunState.NEEDS_YOU:
            return LandResult("awaiting_approval", winner.id)
        label = next((v.label for v in group.variants if v.run_id == winner.id), "")
        spec = RunSpec(task=follow_up_task(label.split(" ")[0], original.task, answer),
                       workspace_id=original.workspace_id, mode=group.mode,
                       skills=original.skills, budget=original.budget,
                       model=winner.spec.model, deep_think=original.deep_think)
        return LandResult("follow_up", await self._runs.start(spec, client=client))
