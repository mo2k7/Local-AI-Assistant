"""`artifact`: exact table work without sending the data through the model (Session 7, ADR-0008).

Tables live encrypted in the caller's scope (a chat in General reads General; a project's
chats and agents read their project). Every action is exact code: no model call happens here.
Semantic steps of a plan come back as decisions for the calling model; effects come back as
the exact `manage_notes` call to make (with `from_artifact`), so the notes tool's own rules
apply. Nothing here writes files, runs commands or uses the network.
"""

from __future__ import annotations

import hashlib
import json
import logging
from collections.abc import Callable, Mapping
from decimal import Decimal
from typing import Any

from agent_host.contracts.types.errors import AgentError, ErrorCode
from agent_host.contracts.types.result import Failure, Result, Success
from agent_host.core.execution.artifacts import ActionContext, ArtifactError, ArtifactStore, \
    run_action
from agent_host.core.execution.plan import Fence
from agent_host.core.execution.plan_service import PlanService
from agent_host.core.execution.procedures import ProcedureError, ProcedureRegistry
from agent_host.core.execution.table_ops import Table
from agent_host.observability import get_request_context

logger = logging.getLogger(__name__)

ScopeFor = Callable[[str], str]
FenceFor = Callable[[str], Fence]


class ArtifactPlugin:
    name = "artifact"
    description = "Exact work on tables kept by the app: read, filter, join, total, render."
    input_schema: dict[str, Any] = {}

    def __init__(self, *, store: ArtifactStore, plans: PlanService, scope_for: ScopeFor,
                 fence_for: FenceFor = lambda _rid: Fence(0, 0),
                 procedures: ProcedureRegistry | None = None,
                 estimate_usd: Callable[[int, int], Decimal] = lambda _i, _o: Decimal(0)
                 ) -> None:
        self._store, self._plans = store, plans
        self._scope_for, self._fence_for = scope_for, fence_for
        self._procedures, self._estimate = procedures, estimate_usd

    def health_check(self) -> Result:
        return Success({"ok": True})

    def execute(self, arguments: Mapping[str, Any]) -> Result:
        request_id = str(get_request_context().get("request_id") or "")
        scope = self._scope_for(request_id)
        action = str(arguments.get("action", ""))
        try:
            if action in ("procedures", "save_procedure", "run_procedure"):
                result = self._procedure_action(action, arguments, scope, request_id)
            else:
                result = run_action(self._store, action, arguments, ActionContext(
                    scope=scope, run_plan=lambda plan, decisions, independent: self._plans.run(
                        plan, decisions, scope=scope, fence=self._fence_for(request_id),
                        current_fence=lambda: self._fence_for(request_id),
                        independent=independent, family=str(plan.get("family", "plans")),
                        effect=self._effect(scope)),
                    extras={"read_archived": lambda evidence_id: self._read_archived(
                        evidence_id, scope)}))
        except (ArtifactError, ProcedureError, ValueError) as exc:
            return Failure(AgentError(code=ErrorCode.VALIDATION, source="artifact",
                                      message=str(exc)[:500]))
        if not result.get("ok", False):
            return Failure(AgentError(code=ErrorCode.VALIDATION, source="artifact",
                                      message=str(result.get("error", "failed"))[:500]))
        return Success(result)

    def _read_archived(self, evidence_id: str, scope: str) -> bytes | None:
        """An exact tool result archived by compaction, in this scope only."""
        return self._store.read_compacted(evidence_id, scope=scope)

    def _effect(self, scope: str) -> Callable[[Mapping[str, Any], Any], dict[str, Any]]:
        def effect(params: Mapping[str, Any], value: Any) -> dict[str, Any]:
            if params.get("effect") != "note" or not isinstance(value, Table):
                raise ArtifactError("a plan's effect step saves a table to Notes")
            meta = self._store.save(value, scope=scope, title=str(params.get("title", "Table")),
                                    made_by="plan:effect")
            return {"ok": True, "status": "ready",
                    "next": {"tool": "manage_notes", "arguments": {
                        "action": "create", "target": "new_tab",
                        "title": str(params.get("title", meta.title))[:200],
                        "from_artifact": {"id": meta.artifact_id,
                                          "format": str(params.get("format", "markdown"))}}},
                    "note": "Make this manage_notes call to save it (it follows the notes "
                            "tool's own rules)."}
        return effect

    def _procedure_action(self, action: str, args: Mapping[str, Any], scope: str,
                          request_id: str) -> dict[str, Any]:
        registry = self._procedures
        if registry is None:
            raise ArtifactError("saved procedures aren't available here")
        if action == "procedures":
            return {"ok": True, "procedures": [
                {"id": p.procedure_id, "title": p.title, "family": p.family,
                 "state": p.state.value.lower(), "version": p.version,
                 "inputs": json.loads(p.input_schema)["inputs"],
                 "decisions": list(p.decision_points)}
                for p in registry.usable(scope=scope)]}
        if action == "save_procedure":
            plan = args.get("plan")
            if not isinstance(plan, Mapping):
                raise ArtifactError("plan is required")
            written = len(json.dumps(plan))
            procedure = registry.propose(
                family=str(args.get("family", "")), title=str(args.get("title", "")),
                plan_raw=plan, input_schema={"inputs": args.get("inputs", {})}, scope=scope,
                compile_cost_usd=str(self._estimate(0, written // 4)))
            return {"ok": True, "procedure": {"id": procedure.procedure_id,
                                              "state": procedure.state.value.lower()},
                    "note": "Saved as a candidate. It becomes a regular procedure only after it "
                            "has worked on several different inputs."}
        procedure_id = str(args.get("procedure_id", ""))
        raw_inputs = args.get("inputs")
        inputs: Mapping[Any, Any] = raw_inputs if isinstance(raw_inputs, Mapping) else {}
        binding = registry.bind(procedure_id, {str(k): str(v) for k, v in inputs.items()},
                                columns_of=lambda aid: self._store.columns_of(aid, scope=scope),
                                scope=scope)
        digest = hashlib.sha256(json.dumps(sorted(
            (k, self._store.load(v, scope=scope)[0].content_hash) for k, v in inputs.items()
            if self._store.columns_of(str(v), scope=scope) is not None)).encode()).hexdigest()
        if binding.missing:
            registry.record_run(procedure_id, inputs_digest=digest, scope=scope, validated=False,
                                fell_back=True)
            return {"ok": True, "status": "fallback", "why": list(binding.missing),
                    "note": "This procedure doesn't fit these inputs. Do the task directly."}
        assert binding.raw is not None
        result = self._plans.run(binding.raw, args.get("decisions"), scope=scope,
                                 fence=self._fence_for(request_id),
                                 current_fence=lambda: self._fence_for(request_id),
                                 independent=bool(args.get("independent", False)),
                                 family=binding.procedure.family, effect=self._effect(scope))
        if result.get("status") == "done":
            checks = [v for k, v in result.get("outputs", {}).items()
                      if k in binding.procedure.postconditions and isinstance(v, dict)]
            validated = bool(checks) and all(c.get("ok") for c in checks)
            updated = registry.record_run(procedure_id, inputs_digest=digest, scope=scope,
                                          validated=validated)
            result["procedure"] = {"id": procedure_id, "state": updated.state.value.lower(),
                                   "validated": validated}
        return result
