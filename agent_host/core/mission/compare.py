"""Two runs side by side: a line diff of their answers, their files and their numbers.

Each answer is cut to ``MAX_LINES`` lines and the diff to ``MAX_DIFF_LINES`` lines
(``answer_diff_truncated``). Changed files are compared only when both runs' paths are
known (from their task journal); otherwise ``files_known`` is False.
"""

from __future__ import annotations

from difflib import SequenceMatcher
from typing import Final

from agent_host.contracts.types.mission import ComparedRun, DiffLine, RunComparison
from agent_host.contracts.types.runs import RunSnapshot
from agent_host.core.mission.facts import RunFacts

MAX_LINES: Final = 2_000
MAX_DIFF_LINES: Final = 600
Side = tuple[RunSnapshot, RunFacts | None, tuple[str, ...] | None]


def compared(snap: RunSnapshot, facts: RunFacts | None) -> ComparedRun:
    return ComparedRun(
        run_id=snap.id, task=snap.spec.task, state=snap.state, model=snap.spec.model,
        tokens=snap.tokens, cost_usd=snap.cost_usd,
        duration_ms=None if snap.ended_ms is None else max(0, snap.ended_ms - snap.started_ms),
        files_touched=snap.files_touched, approvals=0 if facts is None else facts.approvals,
        steps=0 if facts is None else len(facts.steps),
        answer="" if facts is None else facts.answer)


def diff_lines(a: str, b: str) -> tuple[tuple[DiffLine, ...], bool]:
    left, right = a.splitlines()[:MAX_LINES], b.splitlines()[:MAX_LINES]
    out: list[DiffLine] = []
    for op, i1, i2, j1, j2 in SequenceMatcher(None, left, right, autojunk=False).get_opcodes():
        if op == "equal":
            out += [DiffLine("same", line) for line in left[i1:i2]]
            continue
        out += [DiffLine("removed", line) for line in left[i1:i2]]
        out += [DiffLine("added", line) for line in right[j1:j2]]
    return tuple(out[:MAX_DIFF_LINES]), len(out) > MAX_DIFF_LINES


def compare_runs(a: Side, b: Side) -> RunComparison:
    left, right = compared(a[0], a[1]), compared(b[0], b[1])
    diff, truncated = diff_lines(left.answer, right.answer)
    paths_a, paths_b = a[2], b[2]
    known = paths_a is not None and paths_b is not None
    set_a, set_b = set(paths_a or ()), set(paths_b or ())
    return RunComparison(
        a=left, b=right, answer_diff=diff, answer_diff_truncated=truncated,
        files_only_a=tuple(sorted(set_a - set_b)) if known else (),
        files_only_b=tuple(sorted(set_b - set_a)) if known else (),
        files_both=tuple(sorted(set_a & set_b)) if known else (), files_known=known)
