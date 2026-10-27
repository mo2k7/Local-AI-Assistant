"""Typed execution plans (Session 7, spec §13, §16).

A plan is a typed DAG of the spec's operation kinds. Deterministic nodes run in code over
artifacts (``table_ops``); semantic nodes are decision points answered by the run's own model in
its next turn (ADR-0009); ``EFFECT`` nodes go through the one tool executor.

Conservative optimizations, each applied only when its precondition is provable:
- filter pushdown below a join, only for columns that exist on exactly one side and only on the
  side the join preserves (inner: either; left: the left side);
- shared deterministic subexpressions (identical op, parameters and inputs) computed once;
- content-addressed reuse of deterministic node outputs (same op version, parameters and exact
  input hashes), invalidated transitively when an input changes;
- deduplication of identical semantic inputs, with multiplicity restored on the way back.
Every run carries an intent/source revision fence: a result computed under an older revision is
kept for accounting but never committed over newer state.
"""

from __future__ import annotations

import json
from collections.abc import Callable, Mapping, Sequence
from dataclasses import dataclass, field
from typing import Any, Final

from agent_host.contracts.types.memory_arch import SEMANTIC_OPS, PlanOp, canonical_digest
from agent_host.core.execution import table_ops as ops
from agent_host.core.execution.table_ops import Table, TableError

MAX_NODES: Final = 64
_DETERMINISTIC: Final = frozenset({PlanOp.SOURCE_READ, PlanOp.EXACT_FILTER, PlanOp.PROJECT,
                                   PlanOp.JOIN, PlanOp.AGGREGATE, PlanOp.RENDER,
                                   PlanOp.VALIDATE})
OP_VERSION: Final = "1"


class PlanError(ValueError):
    """The plan is malformed (cycle, unknown input, wrong types)."""


@dataclass(frozen=True)
class Step:
    id: str
    op: PlanOp
    inputs: tuple[str, ...] = ()
    params: Mapping[str, Any] = field(default_factory=dict)

    def key(self, input_hashes: Sequence[str]) -> str:
        return canonical_digest([self.op.value, OP_VERSION, _jsonable(self.params),
                                 list(input_hashes)])


@dataclass(frozen=True)
class Plan:
    steps: tuple[Step, ...]

    @classmethod
    def parse(cls, raw: Any) -> Plan:
        if not isinstance(raw, Mapping) or not isinstance(raw.get("steps"), list):
            raise PlanError("a plan is an object with a list of steps")
        if not 0 < len(raw["steps"]) <= MAX_NODES:
            raise PlanError(f"a plan has 1-{MAX_NODES} steps")
        steps = []
        for item in raw["steps"]:
            if not isinstance(item, Mapping):
                raise PlanError("every step is an object")
            step_id, op_name = item.get("id"), item.get("op")
            if not isinstance(step_id, str) or not step_id or len(step_id) > 40:
                raise PlanError("every step has an id (1-40 characters)")
            try:
                if not isinstance(op_name, str):
                    raise ValueError(op_name)
                op = PlanOp(op_name)
            except ValueError:
                raise PlanError(f"unknown operation {op_name!r}") from None
            inputs = item.get("inputs", [item["input"]] if "input" in item else [])
            if not isinstance(inputs, list) or not all(isinstance(i, str) for i in inputs):
                raise PlanError(f"step {step_id}: inputs must be step ids")
            params = {k: v for k, v in item.items() if k not in ("id", "op", "input", "inputs")}
            steps.append(Step(step_id, op, tuple(inputs), params))
        plan = cls(tuple(steps))
        plan.order()        # validates ids, inputs and acyclicity
        return plan

    def order(self) -> list[Step]:
        by_id: dict[str, Step] = {}
        for step in self.steps:
            if step.id in by_id:
                raise PlanError(f"duplicate step id {step.id!r}")
            by_id[step.id] = step
        for step in self.steps:
            for name in step.inputs:
                if name not in by_id:
                    raise PlanError(f"step {step.id}: unknown input {name!r}")
            expected = {PlanOp.JOIN: 2, PlanOp.SOURCE_READ: 0}.get(step.op)
            if expected is not None and len(step.inputs) != expected:
                raise PlanError(f"step {step.id}: {step.op.value} takes {expected} input(s)")
            if step.op not in (PlanOp.SOURCE_READ, PlanOp.JOIN) and len(step.inputs) != 1:
                raise PlanError(f"step {step.id}: {step.op.value} takes 1 input")
        done: list[Step] = []
        state: dict[str, int] = {}

        def visit(step: Step) -> None:
            if state.get(step.id) == 2:
                return
            if state.get(step.id) == 1:
                raise PlanError("the plan has a cycle")
            state[step.id] = 1
            for name in step.inputs:
                visit(by_id[name])
            state[step.id] = 2
            done.append(step)

        for step in self.steps:
            visit(step)
        return done


# -- rewrites ------------------------------------------------------------------------------


@dataclass(frozen=True)
class RewriteLog:
    applied: tuple[str, ...]
    skipped: tuple[str, ...]


def optimize(plan: Plan, columns_of: Callable[[str], tuple[str, ...] | None]
             ) -> tuple[Plan, RewriteLog]:
    """Conservative rewrites. ``columns_of(step_id)`` gives a SOURCE_READ's columns (None when
    unknown, which disables any rewrite that needs them)."""
    applied: list[str] = []
    skipped: list[str] = []
    steps = {s.id: s for s in plan.steps}
    consumers: dict[str, list[str]] = {}
    for s in plan.steps:
        for name in s.inputs:
            consumers.setdefault(name, []).append(s.id)

    for s in list(plan.steps):
        if s.op != PlanOp.EXACT_FILTER or len(s.inputs) != 1:
            continue
        join_step = steps.get(s.inputs[0])
        if join_step is None or join_step.op != PlanOp.JOIN:
            continue
        if consumers.get(join_step.id, []) != [s.id]:
            skipped.append(f"{s.id}: the join's output is used elsewhere")
            continue
        how = join_step.params.get("how", "inner")
        left_cols = _source_columns(join_step.inputs[0], steps, columns_of)
        right_cols = _source_columns(join_step.inputs[1], steps, columns_of)
        if left_cols is None or right_cols is None:
            skipped.append(f"{s.id}: column origins unknown")
            continue
        wanted = {str(c.get("column", "")) for c in s.params.get("where", [])}
        on = set(join_step.params.get("on", []))
        target = None
        if wanted and wanted <= set(left_cols) and not (wanted & (set(right_cols) - on)):
            target = 0
        elif how == "inner" and wanted and wanted <= set(right_cols) and \
                not (wanted & (set(left_cols) - on)):
            target = 1
        if target is None:
            skipped.append(f"{s.id}: filter can't move below {how} join safely")
            continue
        side = join_step.inputs[target]
        pushed = Step(f"{s.id}~pushed", PlanOp.EXACT_FILTER, (side,), s.params)
        new_inputs = list(join_step.inputs)
        new_inputs[target] = pushed.id
        new_join = Step(s.id, PlanOp.JOIN, tuple(new_inputs), join_step.params)
        steps.pop(join_step.id)
        steps[pushed.id] = pushed
        steps[s.id] = new_join
        applied.append(f"{s.id}: filter moved below the join ({'left' if target == 0 else 'right'}"
                       " side)")
    ordered = [steps[k] for k in _stable_order(plan, steps)]
    return Plan(tuple(ordered)), RewriteLog(tuple(applied), tuple(skipped))


def _stable_order(plan: Plan, steps: Mapping[str, Step]) -> list[str]:
    # Topological order over the rewritten graph; ties keep the original order.
    seen: set[str] = set()
    out: list[str] = []

    def visit(name: str) -> None:
        if name in seen:
            return
        seen.add(name)
        for dep in steps[name].inputs:
            visit(dep)
        out.append(name)

    for name in [s.id for s in plan.steps if s.id in steps] + sorted(set(steps) - {
            s.id for s in plan.steps}):
        visit(name)
    return out


def _source_columns(step_id: str, steps: Mapping[str, Step],
                    columns_of: Callable[[str], tuple[str, ...] | None]
                    ) -> tuple[str, ...] | None:
    step = steps[step_id]
    if step.op == PlanOp.SOURCE_READ:
        return columns_of(step_id)
    if step.op == PlanOp.EXACT_FILTER and step.inputs:
        return _source_columns(step.inputs[0], steps, columns_of)
    return None          # projections/joins/aggregates change columns: stay conservative


# -- execution -------------------------------------------------------------------------------


@dataclass(frozen=True)
class Fence:
    intent_revision: int
    source_revision: int


@dataclass
class NodeOutput:
    value: Any                     # Table | str (rendered) | dict (validation / effect result)
    key: str                       # content address of (op, params, inputs)
    reused: bool = False


@dataclass
class Decision:
    """A semantic decision point waiting for the model: the unique inputs to judge."""
    step_id: str
    op: PlanOp
    instructions: str
    labels: tuple[str, ...]
    column: str
    unique_values: tuple[str, ...]
    multiplicity: Mapping[str, int]
    reused: Mapping[str, str] = field(default_factory=dict)   # value -> label already known


@dataclass
class RunResult:
    outputs: dict[str, NodeOutput]
    decisions: list[Decision]
    effects: list[dict[str, Any]]
    fence: Fence
    rewrites: RewriteLog
    computed: int = 0
    reused: int = 0
    committed: bool = True
    stale_reason: str = ""


SourceLoader = Callable[[Mapping[str, Any]], "tuple[Table, str]"]   # params -> (table, hash)
EffectRunner = Callable[[Mapping[str, Any], Any], dict[str, Any]]
LabelLookup = Callable[[Step, str], "str | None"]   # (semantic step, value) -> known label


class PlanRunner:
    def __init__(self, *, load: SourceLoader, effect: EffectRunner | None = None,
                 cache: dict[str, Any] | None = None) -> None:
        self._load, self._effect = load, effect
        self._cache: dict[str, Any] = cache if cache is not None else {}

    def run(self, plan: Plan, *, fence: Fence, current_fence: Callable[[], Fence],
            optimize_plan: bool = True, decided: Mapping[str, Mapping[str, str]] | None = None,
            known_labels: LabelLookup | None = None) -> RunResult:
        sources: dict[str, Table] = {}
        hashes: dict[str, str] = {}
        for step in plan.steps:
            if step.op == PlanOp.SOURCE_READ:
                table, digest = self._load(step.params)
                sources[step.id], hashes[step.id] = table, digest
        if optimize_plan:
            plan, log = optimize(plan, lambda sid: sources[sid].columns if sid in sources
                                 else None)
        else:
            log = RewriteLog((), ("optimizations off",))
        outputs: dict[str, NodeOutput] = {}
        decisions: list[Decision] = []
        effects: list[dict[str, Any]] = []
        computed = reused = 0
        decided = decided or {}
        for step in plan.order():
            inputs = [outputs[name] for name in step.inputs]
            if any(isinstance(i.value, _Pending) for i in inputs):
                outputs[step.id] = NodeOutput(_Pending(), "pending")
                continue
            if step.op == PlanOp.SOURCE_READ:
                outputs[step.id] = NodeOutput(sources[step.id], hashes[step.id])
                continue
            key = step.key([i.key for i in inputs])
            if step.op in SEMANTIC_OPS:
                result = self._semantic(step, key, inputs[0].value, decided.get(step.id),
                                        known_labels)
                if isinstance(result, Decision):
                    decisions.append(result)
                    outputs[step.id] = NodeOutput(_Pending(), key)
                else:
                    outputs[step.id] = NodeOutput(result, canonical_digest([key, "labels",
                                                                          sorted(decided.get(
                                                                              step.id, {}).items())]))
                continue
            if step.op == PlanOp.EFFECT:
                if self._effect is None:
                    raise PlanError("this plan has an effect step but no effect runner")
                if current_fence() != fence:      # recheck right before any effect
                    return RunResult(outputs, decisions, effects, fence, log, computed, reused,
                                     committed=False,
                                     stale_reason="the task changed before the effect ran")
                effect_result = self._effect(step.params, inputs[0].value)
                effects.append(effect_result)
                outputs[step.id] = NodeOutput(effect_result, key)
                continue
            if key in self._cache:
                outputs[step.id] = NodeOutput(self._cache[key], key, reused=True)
                reused += 1
                continue
            value = evaluate(step, [i.value for i in inputs])
            self._cache[key] = value
            outputs[step.id] = NodeOutput(value, key)
            computed += 1
        committed = current_fence() == fence
        return RunResult(outputs, decisions, effects, fence, log, computed, reused,
                         committed=committed,
                         stale_reason="" if committed else
                         "the task changed while this ran; kept for the record, not applied")

    def _semantic(self, step: Step, key: str, value: Any, decided: Mapping[str, str] | None,
                  known: LabelLookup | None) -> Decision | Table:
        if not isinstance(value, Table):
            raise PlanError(f"step {step.id}: semantic steps read a table")
        column = str(step.params.get("column", ""))
        value.require(column)
        labels = tuple(str(x) for x in step.params.get("labels", []))
        counts: dict[str, int] = {}
        for row in value.rows:
            text = ops.cell(row.get(column))
            counts[text] = counts.get(text, 0) + 1
        answers = dict(decided or {})
        reused: dict[str, str] = {}
        if known is not None:
            for text in counts:
                if text not in answers:
                    label = known(step, text)
                    if label is not None:
                        answers[text] = label
                        reused[text] = label
        missing = tuple(t for t in counts if t not in answers)
        if missing:
            return Decision(step.id, step.op, str(step.params.get("instructions", "")), labels,
                            column, missing, {t: counts[t] for t in missing}, reused)
        bad = sorted({a for a in answers.values() if labels and a not in labels})
        if bad:
            raise PlanError(f"step {step.id}: labels {bad} are not in the allowed list")
        out_column = str(step.params.get("as", f"{column}_label"))
        rows = tuple({**row, out_column: answers[ops.cell(row.get(column))]}
                     for row in value.rows)       # multiplicity restored row by row
        return Table((*value.columns, out_column), rows, value.complete, value.notes)


class _Pending:
    """A value waiting on a semantic decision."""


def evaluate(step: Step, values: Sequence[Any]) -> Any:
    p = step.params
    try:
        if step.op == PlanOp.EXACT_FILTER:
            return ops.exact_filter(_table(values[0]), p.get("where", []),
                                    mode=str(p.get("mode", "all")))
        if step.op == PlanOp.PROJECT:
            table = _table(values[0])
            if p.get("columns"):
                table = ops.project(table, list(p["columns"]))
            if p.get("sort"):
                table = ops.sort(table, by=list(p["sort"]))
            if p.get("distinct"):
                table = ops.distinct(table, columns=list(p.get("distinct_on", [])))
            if p.get("limit") is not None:
                table = ops.read_range(table, start=int(p.get("offset", 0)),
                                       count=int(p["limit"]))
            return table
        if step.op == PlanOp.JOIN:
            return ops.join(_table(values[0]), _table(values[1]), on=list(p.get("on", [])),
                            how=str(p.get("how", "inner")))
        if step.op == PlanOp.AGGREGATE:
            return ops.aggregate(_table(values[0]), metrics=list(p.get("metrics", [])),
                                 group_by=list(p.get("group_by", [])))
        if step.op == PlanOp.RENDER:
            return ops.render(_table(values[0]), fmt=str(p.get("format", "markdown")),
                              max_rows=int(p.get("max_rows", ops.MAX_RENDER_ROWS)))
        if step.op == PlanOp.VALIDATE:
            return validate_table(_table(values[0]), p)
    except TableError as exc:
        raise PlanError(f"step {step.id}: {exc}") from None
    raise PlanError(f"step {step.id}: {step.op.value} is not a deterministic operation")


def validate_table(table: Table, expect: Mapping[str, Any]) -> dict[str, Any]:
    """VALIDATE: the artifact checked against the data and the request (spec §12)."""
    failures = []
    if "row_count" in expect and table.row_count != int(expect["row_count"]):
        failures.append(f"expected {expect['row_count']} rows, found {table.row_count}")
    if "min_rows" in expect and table.row_count < int(expect["min_rows"]):
        failures.append(f"expected at least {expect['min_rows']} rows")
    for column in expect.get("columns", []):
        if column not in table.columns:
            failures.append(f"missing column {column!r}")
    for column in expect.get("not_null", []):
        empty = sum(1 for r in table.rows if ops.is_null(r.get(column)))
        if empty:
            failures.append(f"{empty} empty value(s) in {column!r}")
    if expect.get("complete") and not table.complete:
        failures.append("the source was incomplete")
    return {"ok": not failures, "failures": failures, "rows": table.row_count}


def _table(value: Any) -> Table:
    if not isinstance(value, Table):
        raise PlanError("this step needs a table input")
    return value


def _jsonable(value: Any) -> Any:
    return json.loads(json.dumps(value, sort_keys=True, default=str))
