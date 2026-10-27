"""Runs typed plans for the ``artifact`` tool (Session 7, spec §13–§16).

Stateless across turns: a plan with a semantic step returns ``needs_decision`` with the exact,
deduplicated values to judge; the model (the run's own, in its next turn) calls ``resume`` with
the same plan and its decisions. Known decisions under an exact, valid contract are reused when
the task family allows it (and never when the owner asked for an independent or fresh look);
every new decision is recorded with its contract so the next refresh only asks about what changed.
"""

from __future__ import annotations

from collections.abc import Callable, Mapping
from dataclasses import dataclass
from typing import Any

from agent_host.contracts.types.memory_arch import ModelConfig, canonical_digest
from agent_host.core.execution import table_ops as ops
from agent_host.core.execution.artifacts import ArtifactError, ArtifactStore, preview
from agent_host.core.execution.plan import Fence, Plan, PlanError, PlanRunner
from agent_host.core.execution.semantic_results import (
    SemanticResultService, label_payload, payload_label,
)
from agent_host.core.execution.table_ops import Table


@dataclass
class PlanService:
    store: ArtifactStore
    semantic: SemanticResultService | None
    model: Callable[[], ModelConfig]
    optimize: bool = True
    cache_size: int = 256

    def __post_init__(self) -> None:
        self._cache: dict[str, Any] = {}

    def run(self, plan_raw: Mapping[str, Any], decisions: Mapping[str, Any] | None, *,
            scope: str, fence: Fence, current_fence: Callable[[], Fence],
            independent: bool = False, family: str = "plans",
            effect: Callable[[Mapping[str, Any], Any], dict[str, Any]] | None = None
            ) -> dict[str, Any]:
        try:
            plan = Plan.parse(plan_raw)
        except PlanError as exc:
            return {"ok": False, "error": str(exc)}
        decided = _clean_decisions(decisions)
        model = self.model()
        steps = {s.id: s for s in plan.steps}

        sources: list[str] = []

        def load(params: Mapping[str, Any]) -> tuple[Table, str]:
            meta, table = self.store.load(str(params.get("artifact", "")), scope=scope)
            sources.extend(s for s in meta.sources if s not in sources)
            return table, meta.content_hash

        def known(step: Any, value: str) -> str | None:
            if self.semantic is None or independent:
                return None
            contract = self._contract(step.params, value, model, scope)
            payload, _ = self.semantic.lookup(contract, family=family, independent=independent)
            return payload_label(payload) if payload is not None else None

        if len(self._cache) > self.cache_size:
            self._cache.clear()
        runner = PlanRunner(load=load, effect=effect, cache=self._cache)
        try:
            result = runner.run(plan, fence=fence, current_fence=current_fence,
                                optimize_plan=self.optimize, decided=decided,
                                known_labels=known)
        except (PlanError, ArtifactError) as exc:
            return {"ok": False, "error": str(exc)}
        if self.semantic is not None:
            for step_id, answers in decided.items():
                step = steps.get(step_id)
                if step is None:
                    continue
                labels = set(str(x) for x in step.params.get("labels", []))
                for value, label in answers.items():
                    contract = self._contract(step.params, value, model, scope)
                    self.semantic.record(contract, label_payload(label), family=family,
                                         validated=not labels or label in labels)
        if result.decisions:
            return {"ok": True, "status": "needs_decision",
                    "decisions": [{"step": d.step_id, "instructions": d.instructions,
                                   "labels": list(d.labels), "column": d.column,
                                   "values": list(d.unique_values),
                                   "rows_per_value": dict(d.multiplicity),
                                   "already_known": len(d.reused)}
                                  for d in result.decisions],
                    "how": "Decide each value yourself, then call artifact resume with the same "
                           "plan and decisions as {step: {value: label}}."}
        outputs: dict[str, Any] = {}
        for step_id, out in result.outputs.items():
            if steps.get(step_id) is None and "~" in step_id:
                continue
            value = out.value
            if isinstance(value, Table):
                meta = self.store.save(value, scope=scope, title=f"plan step {step_id}",
                                       made_by=f"plan:{step_id}", sources=tuple(sources))
                outputs[step_id] = preview(meta, value, rows=10)
            elif isinstance(value, (str, dict)):
                outputs[step_id] = value
        return {"ok": True, "status": "done" if result.committed else "stale",
                "committed": result.committed, "note": result.stale_reason,
                "outputs": outputs, "optimizations": list(result.rewrites.applied),
                "steps_computed": result.computed, "steps_reused": result.reused,
                "effects": result.effects}

    @staticmethod
    def _contract(params: Mapping[str, Any], value: str, model: ModelConfig, scope: str) -> Any:
        context = canonical_digest([str(params.get("instructions", "")),
                                    sorted(str(x) for x in params.get("labels", []))])
        return SemanticResultService.contract(
            operation="plan_classify", operation_version="1", model=model, inputs=[value],
            context=context, scope=scope)


def _clean_decisions(raw: Any) -> dict[str, dict[str, str]]:
    if not isinstance(raw, Mapping):
        return {}
    out: dict[str, dict[str, str]] = {}
    for step, answers in raw.items():
        if isinstance(step, str) and isinstance(answers, Mapping):
            out[step] = {ops.cell(k): str(v) for k, v in answers.items()
                         if isinstance(v, (str, int))}
    return out
