"""Reusable procedures on new inputs (Session 7, spec §15, §19; ADR-0009).

A procedure is a versioned typed plan (``plan.Plan``) for a bounded task family, with typed
inputs, declared effects, explicit semantic decision points (answered freshly by the run's own
model every time), a validation step and a fallback (plain model work). It can only contain the
plan's typed operations, so no script or hidden network/host effect can ride inside it; its only
effects are declared ``EFFECT`` steps, run through the one tool executor with current
authorization at the time they run. No approval is ever stored with a procedure.

Lifecycle: CANDIDATE → VALIDATING → ACTIVE → INVALIDATED → REPAIRING or RETIRED. Promotion to
ACTIVE needs validated runs on distinct inputs and a positive amortization (spec §19.3):
    average cost = (compilation + repair) / useful executions + execution + validation + fallback
Publishing one as a skill produces a draft for Session 2's import preview; nothing is approved
here.
"""

from __future__ import annotations

import json
import secrets
import time
from collections.abc import Callable, Mapping, Sequence
from dataclasses import dataclass, replace
from decimal import Decimal
from typing import Any, Final

from agent_host.contracts.ports.memory_arch import ProcedureStorePort
from agent_host.contracts.types.memory_arch import (
    PROCEDURE_TRANSITIONS, SEMANTIC_OPS, Dependency, DependencyKind, DependencyManifest,
    EffectClass, PlanOp, Procedure, ProcedureState, readable_scopes,
)
from agent_host.core.execution.plan import Plan, PlanError

MIN_VALIDATED_RUNS: Final = 3
MIN_DISTINCT_INPUTS: Final = 3
ALLOWED_EFFECTS: Final = frozenset({"note"})            # procedure effects run via the executor
_INPUT_PREFIX: Final = "$input."


class ProcedureError(ValueError):
    """The procedure can't be admitted, bound or run as asked."""


@dataclass(frozen=True)
class Economics:
    average_cost_usd: Decimal
    model_only_cost_usd: Decimal
    beneficial: bool
    useful_executions: int
    explanation: str


@dataclass(frozen=True)
class Binding:
    plan: Plan
    procedure: Procedure
    missing: tuple[str, ...] = ()
    raw: Mapping[str, Any] | None = None     # the bound plan as the plan service takes it


def _inputs_of(plan_raw: Mapping[str, Any]) -> list[str]:
    names = []
    for step in plan_raw.get("steps", []):
        artifact = step.get("artifact") if isinstance(step, Mapping) else None
        if isinstance(artifact, str) and artifact.startswith(_INPUT_PREFIX):
            names.append(artifact[len(_INPUT_PREFIX):])
    return names


@dataclass(frozen=True)
class _Admission:
    effects: tuple[EffectClass, ...]
    decision_points: tuple[str, ...]
    postconditions: tuple[str, ...]
    output_schema: str
    preconditions: tuple[str, ...]


def _admit(plan_raw: Mapping[str, Any], input_schema: Mapping[str, Any], *,
           what: str) -> _Admission:
    """The one admission check for a proposal and a repair: a valid typed plan, every input
    typed, only mediated effects, and a VALIDATE step (its postcondition)."""
    try:
        plan = Plan.parse(plan_raw)
    except PlanError as exc:
        raise ProcedureError(f"{what} isn't valid: {exc}") from None
    inputs = _inputs_of(plan_raw)
    declared = input_schema.get("inputs")
    if not isinstance(declared, Mapping) or set(declared) != set(inputs) or not inputs:
        raise ProcedureError("every input is typed: input_schema.inputs must name exactly "
                             "the plan's $input.* sources")
    for name, spec in declared.items():
        if not isinstance(spec, Mapping) or not isinstance(spec.get("columns"), list):
            raise ProcedureError(f"input {name!r} must list the columns it requires")
    effects: list[EffectClass] = []
    for step in plan.steps:
        if step.op == PlanOp.EFFECT:
            if step.params.get("effect") not in ALLOWED_EFFECTS:
                raise ProcedureError(f"step {step.id}: only these effects can be mediated: "
                                     f"{sorted(ALLOWED_EFFECTS)}")
            effects.append(EffectClass.LOCAL_ARTIFACT)
    if not any(step.op == PlanOp.VALIDATE for step in plan.steps):
        raise ProcedureError("a procedure needs a VALIDATE step (its postcondition)")
    return _Admission(
        effects=tuple(effects),
        decision_points=tuple(s.id for s in plan.steps if s.op in SEMANTIC_OPS),
        postconditions=tuple(s.id for s in plan.steps if s.op == PlanOp.VALIDATE),
        output_schema=json.dumps({"render": [s.id for s in plan.steps if s.op == PlanOp.RENDER]}),
        preconditions=tuple(f"{name}: columns {declared[name]['columns']}"
                            for name in sorted(declared)))


class ProcedureRegistry:
    def __init__(self, store: ProcedureStorePort, *,
                 clock_ms: Callable[[], int] = lambda: time.time_ns() // 1_000_000) -> None:
        self._store, self._clock = store, clock_ms

    # -- admission (spec §15 criteria) ---------------------------------------------------

    def propose(self, *, family: str, title: str, plan_raw: Mapping[str, Any],
                input_schema: Mapping[str, Any], scope: str,
                compile_cost_usd: str = "0") -> Procedure:
        if not family or len(family) > 60:
            raise ProcedureError("a procedure serves one named, bounded task family")
        admitted = _admit(plan_raw, input_schema, what="the plan")
        now = self._clock()
        procedure = Procedure(
            procedure_id=f"proc-{secrets.token_hex(8)}", version=1, family=family,
            title=title.strip()[:120] or family,
            input_schema=json.dumps(input_schema, sort_keys=True),
            output_schema=admitted.output_schema,
            graph_json=json.dumps(plan_raw, sort_keys=True), scope=scope,
            state=ProcedureState.CANDIDATE, created_ms=now,
            preconditions=admitted.preconditions,
            decision_points=admitted.decision_points,
            postconditions=admitted.postconditions,
            effects=admitted.effects,
            tool_versions={"plan_ops": "1", "artifact": "1"},
            dependencies=DependencyManifest((Dependency(DependencyKind.TOOL, "tool:artifact",
                                                        "1"),), complete=True),
            compile_cost_usd=compile_cost_usd, fallback="model")
        self._store.put_procedure(procedure)
        return procedure

    # -- binding and preconditions -----------------------------------------------------------

    def bind(self, procedure_id: str, inputs: Mapping[str, str], *,
             columns_of: Callable[[str], Sequence[str] | None], scope: str) -> Binding:
        procedure = self._scoped(procedure_id, scope)
        # A candidate earns its validated runs by running (its VALIDATE step checks each one);
        # an invalidated, repairing or retired procedure never runs.
        if procedure.state not in (ProcedureState.CANDIDATE, ProcedureState.VALIDATING,
                                   ProcedureState.ACTIVE):
            raise ProcedureError(f"this procedure is {procedure.state.value.lower()}; do the "
                                 "task directly instead")
        schema = json.loads(procedure.input_schema)["inputs"]
        missing: list[str] = []
        for name, spec in schema.items():
            artifact = inputs.get(name)
            if not artifact:
                missing.append(f"input {name!r} not given")
                continue
            columns = columns_of(artifact)
            if columns is None:
                missing.append(f"input {name!r}: artifact not found")
                continue
            absent = [c for c in spec["columns"] if c not in columns]
            if absent:
                missing.append(f"input {name!r} lacks column(s) {absent}: the data changed "
                               "shape, so do this one directly")
        raw = json.loads(procedure.graph_json)
        for step in raw["steps"]:
            artifact = step.get("artifact")
            if isinstance(artifact, str) and artifact.startswith(_INPUT_PREFIX):
                step["artifact"] = inputs.get(artifact[len(_INPUT_PREFIX):], "")
        if missing:
            return Binding(Plan(()), procedure, tuple(missing))
        return Binding(Plan.parse(raw), procedure, raw=raw)

    # -- lifecycle ----------------------------------------------------------------------------

    def record_run(self, procedure_id: str, *, inputs_digest: str, validated: bool,
                   scope: str, fell_back: bool = False) -> Procedure:
        procedure = self._scoped(procedure_id, scope)
        seen = list(procedure.input_digests)
        if validated and inputs_digest not in seen:
            seen.append(inputs_digest)
        updated = replace(
            procedure,
            validated_runs=procedure.validated_runs + int(validated),
            failed_runs=procedure.failed_runs + int(not validated and not fell_back),
            fallback_runs=procedure.fallback_runs + int(fell_back),
            useful_executions=procedure.useful_executions + int(validated),
            distinct_inputs=procedure.distinct_inputs + int(validated and
                                                            inputs_digest not in
                                                            procedure.input_digests),
            input_digests=tuple(seen[-50:]))
        if updated.state == ProcedureState.CANDIDATE and validated:
            updated = self._transition(updated, ProcedureState.VALIDATING)
        if updated.state == ProcedureState.ACTIVE and not validated and not fell_back:
            updated = self._transition(updated, ProcedureState.INVALIDATED)
        self._store.put_procedure(updated)
        return updated

    def promote(self, procedure_id: str, *, model_only_cost_usd: Decimal,
                execution_cost_usd: Decimal, scope: str,
                validation_cost_usd: Decimal = Decimal(0),
                fallback_cost_usd: Decimal = Decimal(0)) -> tuple[Procedure, Economics]:
        procedure = self._scoped(procedure_id, scope)
        econ = economics(procedure, model_only_cost_usd=model_only_cost_usd,
                         execution_cost_usd=execution_cost_usd,
                         validation_cost_usd=validation_cost_usd,
                         fallback_cost_usd=fallback_cost_usd)
        if procedure.state != ProcedureState.VALIDATING:
            raise ProcedureError("only a procedure being validated can be promoted")
        if procedure.validated_runs < MIN_VALIDATED_RUNS or \
                procedure.distinct_inputs < MIN_DISTINCT_INPUTS:
            raise ProcedureError(f"needs {MIN_VALIDATED_RUNS} validated runs on "
                                 f"{MIN_DISTINCT_INPUTS} different inputs first (has "
                                 f"{procedure.validated_runs} on {procedure.distinct_inputs})")
        if not econ.beneficial:
            raise ProcedureError(f"it doesn't pay for itself yet: {econ.explanation}")
        active = self._transition(procedure, ProcedureState.ACTIVE)
        self._store.put_procedure(active)
        return active, econ

    def invalidate(self, procedure_id: str, reason: str, *, scope: str) -> Procedure:
        procedure = self._transition(self._scoped(procedure_id, scope),
                                     ProcedureState.INVALIDATED)
        procedure = replace(procedure, retired_reason=reason[:200])
        self._store.put_procedure(procedure)
        return procedure

    def repair(self, procedure_id: str, *, plan_raw: Mapping[str, Any],
               repair_cost_usd: str, scope: str) -> Procedure:
        """A new version of the graph, admitted exactly as a proposal is (allowed effects, a
        VALIDATE step, the same typed inputs); its effects, decision points, postconditions
        and output are recomputed from it. Only the procedure's own scope may rewrite it."""
        old = self._scoped(procedure_id, scope)
        if old.scope != scope:
            raise ProcedureError("a procedure can be repaired only from where it was made")
        repairing = self._transition(old, ProcedureState.REPAIRING)
        schema = json.loads(old.input_schema)
        if set(_inputs_of(plan_raw)) != set(schema["inputs"]):
            raise ProcedureError("a repair keeps the same typed inputs")
        admitted = _admit(plan_raw, schema, what="the repaired plan")
        new = replace(repairing, version=old.version + 1, graph_json=json.dumps(
            plan_raw, sort_keys=True), state=ProcedureState.VALIDATING, validated_runs=0,
            effects=admitted.effects, decision_points=admitted.decision_points,
            postconditions=admitted.postconditions, output_schema=admitted.output_schema,
            preconditions=admitted.preconditions,
            distinct_inputs=0, retired_reason="", input_digests=(),
            repair_cost_usd=str(Decimal(old.repair_cost_usd) + Decimal(repair_cost_usd)),
            created_ms=self._clock())
        self._store.put_procedure(new)
        return new

    def retire(self, procedure_id: str, reason: str, *, scope: str) -> Procedure:
        procedure = replace(self._transition(self._scoped(procedure_id, scope),
                                             ProcedureState.RETIRED),
                            retired_reason=reason[:200])
        self._store.put_procedure(procedure)
        return procedure

    def get(self, procedure_id: str, *, scope: str) -> Procedure:
        return self._scoped(procedure_id, scope)

    def _scoped(self, procedure_id: str, scope: str) -> Procedure:
        """Every lifecycle call names its caller's scope: another project's procedure is never
        run, counted, promoted or changed from here."""
        procedure = self._get(procedure_id)
        if procedure.scope not in readable_scopes(scope):
            raise ProcedureError("this procedure belongs to another project")
        return procedure

    def usable(self, *, scope: str, family: str | None = None) -> list[Procedure]:
        return self._store.procedures(scopes=readable_scopes(scope), family=family,
                                      states=(ProcedureState.ACTIVE.value,))

    def _get(self, procedure_id: str) -> Procedure:
        procedure = self._store.procedure(procedure_id)
        if procedure is None:
            raise ProcedureError("no such procedure")
        return procedure

    @staticmethod
    def _transition(procedure: Procedure, to: ProcedureState) -> Procedure:
        if to not in PROCEDURE_TRANSITIONS[procedure.state]:
            raise ProcedureError(f"can't go from {procedure.state.value} to {to.value}")
        return replace(procedure, state=to)


def economics(procedure: Procedure, *, model_only_cost_usd: Decimal,
              execution_cost_usd: Decimal, validation_cost_usd: Decimal = Decimal(0),
              fallback_cost_usd: Decimal = Decimal(0)) -> Economics:
    """Spec §19.3, with fallback runs priced at their real share."""
    useful = max(1, procedure.useful_executions)
    fixed = Decimal(procedure.compile_cost_usd) + Decimal(procedure.repair_cost_usd)
    total_runs = max(1, procedure.validated_runs + procedure.fallback_runs
                     + procedure.failed_runs)
    fallback_share = Decimal(procedure.fallback_runs + procedure.failed_runs) / total_runs
    average = (fixed / useful + execution_cost_usd + validation_cost_usd
               + fallback_share * fallback_cost_usd)
    beneficial = average < model_only_cost_usd
    return Economics(
        average_cost_usd=average, model_only_cost_usd=model_only_cost_usd,
        beneficial=beneficial, useful_executions=procedure.useful_executions,
        explanation=(f"about ${average:.4f} per run against ${model_only_cost_usd:.4f} doing it "
                     f"directly, over {procedure.useful_executions} useful run(s)"))


def skill_draft(procedure: Procedure) -> dict[str, str]:
    """A SKILL.md draft for Session 2's import preview (owner review, content-hash approval).
    It describes the steps in words; it carries no approval and no permission."""
    raw = json.loads(procedure.graph_json)
    lines = [f"# {procedure.title}", "",
             f"A saved procedure for: {procedure.family}. Run it with the `artifact` tool "
             f"(action run_procedure, id {procedure.procedure_id}); if its inputs don't match, "
             "do the task directly.", "", "## Steps"]
    for step in raw.get("steps", []):
        lines.append(f"- {step.get('id')}: {str(step.get('op', '')).lower().replace('_', ' ')}")
    if procedure.decision_points:
        lines += ["", "## Decisions you make fresh every time",
                  *[f"- {point}" for point in procedure.decision_points]]
    return {"name": f"procedure-{procedure.procedure_id[5:13]}",
            "description": procedure.title[:200], "body": "\n".join(lines) + "\n"}
