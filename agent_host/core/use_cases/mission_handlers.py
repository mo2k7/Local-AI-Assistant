"""UI-only IPC for mission control, the daily spend cap, layouts, run reports, run
comparison and best-of-N (power features Session 3). Wire: ``docs/mission-protocol.md``.

Every reply is ``{"content": <JSON string>}``. Errors carry ``data.reason``. Raising or
clearing the daily limit needs owner authentication; lowering it never does. Audit records
hold ids, enums, numbers and digests only, never task or answer text.
"""

from __future__ import annotations

import hashlib
import json
import logging
from collections.abc import Awaitable, Callable, Mapping
from typing import Any, Final

from agent_host.contracts.ports.clock import Clock
from agent_host.contracts.ports.owner_auth import (
    OwnerAuthClaim, OwnerAuthVerifier, owner_auth_error_reason, verify_asserted_claim,
)
from agent_host.contracts.ports.runs import RunManagerPort, RunNotFoundError, TooManyRunsError
from agent_host.contracts.types.domain import ExecutionMode
from agent_host.contracts.types.errors import AdapterError, SpendLimitReachedError
from agent_host.contracts.types.ipc_errors import (
    ErrorReason, RequestRefused, reason_error, refusal_error,
)
from agent_host.contracts.types.ipc_messages import ResultMessage, SystemMessage
from agent_host.contracts.types.mission import Approach, HelperCaps
from agent_host.contracts.types.runs import (
    DEFAULT_WORKSPACE_ID, RunBudget, RunId, RunSpec, is_run_id,
)
from agent_host.contracts.types.workspace_layout import LayoutIntent
from agent_host.core.mission.compare import compare_runs
from agent_host.core.mission.estimate import estimate_variants
from agent_host.core.mission.facts import RunFactsBook
from agent_host.core.mission.helper_caps import HelperCapsSettings
from agent_host.core.mission.history import RunHistory
from agent_host.core.mission.report import HelperResult, render_group_report, render_report
from agent_host.core.mission.service import MissionControl
from agent_host.core.mission.spend import SpendLedger, spend_limit_error_data
from agent_host.core.orchestration.best_of_n import BestOfN, GroupNotFoundError, is_group_id
from agent_host.core.orchestration.agent_mail import AgentMail
from agent_host.core.orchestration.delegation import MAX_TOTAL_CHILDREN, DelegationService
from agent_host.core.workspace.service import LayoutService

Handler = Callable[[Any, Any], Awaitable[None]]
ReceiptPaths = Callable[[str], Awaitable[tuple[str, ...] | None]]
_BEST_OF_REFUSALS: Final = {"variant_not_ready": "busy", "variant_failed": "superseded",
                            "already_chosen": "superseded", "cancelled": "superseded",
                            "not_in_group": "not_found", "read_only": "read_only",
                            "edits_unavailable": "capability_missing",
                            "review_first": "invalid_params", "not_edits": "invalid_params"}
_log = logging.getLogger(__name__)


def digest(text: str) -> str:
    return "sha256:" + hashlib.sha256(text.encode("utf-8")).hexdigest()[:32]


def _invalid(message: str) -> RequestRefused:
    return RequestRefused("invalid_params", message)


def _run_id(params: Mapping[str, Any], key: str = "run_id") -> RunId:
    value = params.get(key)
    if not is_run_id(value):
        raise _invalid(f"{key} must be a run id")
    return RunId(str(value))


def _helper_ids(params: Mapping[str, Any]) -> list[str]:
    ids = params.get("ids")
    if not isinstance(ids, list) or not 0 < len(ids) <= MAX_TOTAL_CHILDREN \
            or not all(is_run_id(i) for i in ids):
        raise _invalid(f"ids must list 1 to {MAX_TOTAL_CHILDREN} agent run ids")
    return [str(i) for i in ids]


def _group_id(params: Mapping[str, Any]) -> str:
    value = params.get("group_id")
    if not is_group_id(value):
        raise _invalid("group_id must be a best-of-N group id")
    return str(value)


class MissionUseCases:
    def __init__(self, *, spend: SpendLedger, owner_auth: OwnerAuthVerifier | None, audit: Any,
                 clock: Clock, runs: RunManagerPort | None = None,
                 layouts: LayoutService | None = None, mission: MissionControl | None = None,
                 facts: RunFactsBook | None = None, best_of: BestOfN | None = None,
                 receipt_paths: ReceiptPaths | None = None,
                 helper_caps: HelperCapsSettings | None = None,
                 history: RunHistory | None = None,
                 delegation: DelegationService | None = None,
                 agent_mail: AgentMail | None = None) -> None:
        self._spend, self._owner_auth, self._audit, self._clock = spend, owner_auth, audit, clock
        self._helper_caps, self._history, self._delegation = helper_caps, history, delegation
        self._agent_mail = agent_mail
        self._runs, self._layouts, self._mission = runs, layouts, mission
        self._facts, self._best_of, self._receipt_paths = facts, best_of, receipt_paths

    def handlers(self) -> dict[str, Handler]:
        table: dict[str, Callable[[Mapping[str, Any], Any], Awaitable[Any]]] = {
            "spend.status": self._spend_status, "spend.set_limit": self._spend_set_limit}
        if self._helper_caps is not None:
            table.update({"spend.helper_caps": self._helper_caps_get,
                          "spend.set_helper_caps": self._helper_caps_set})
        if self._runs is not None and self._mission is not None:
            table["mission.snapshot"] = self._mission_snapshot
        if self._delegation is not None:
            table.update({"mission.helpers_continue": self._helpers_continue,
                          "mission.helpers_stop": self._helpers_stop})
        if self._agent_mail is not None:
            table["mission.agent_messages"] = self._agent_messages
        if self._layouts is not None:
            table.update({"layout.get": self._layout_get, "layout.pin": self._layout_pin,
                          "layout.unpin": self._layout_unpin, "layout.undo": self._layout_undo,
                          "layout.set": self._layout_set})
        if self._runs is not None and self._facts is not None:
            table.update({"run.compare": self._run_compare, "run.report": self._run_report})
        if self._best_of is not None:
            table.update({"bestof.start": self._bestof_start, "bestof.get": self._bestof_get,
                          "bestof.list": self._bestof_list, "bestof.choose": self._bestof_choose,
                          "bestof.cancel": self._bestof_cancel,
                          "bestof.compare": self._bestof_compare,
                          "bestof.diff": self._bestof_diff,
                          "bestof.estimate": self._bestof_estimate})
            if self._runs is not None and self._facts is not None:
                table["bestof.report"] = self._bestof_report
        return {name: self._wrap(method) for name, method in table.items()}

    # -- plumbing ---------------------------------------------------------------------------

    def _wrap(self, method: Callable[[Mapping[str, Any], Any], Awaitable[Any]]) -> Handler:
        async def handle(request: Any, client: Any) -> None:
            params: Mapping[str, Any] = request.params if isinstance(request.params, Mapping) \
                else {}
            try:
                body = await method(params, client)
            except RequestRefused as refused:
                await client.send(refusal_error(request.id, refused).to_bytes())
                return
            except SpendLimitReachedError as exc:
                data = spend_limit_error_data(exc)
                extra = {key: value for key, value in data.items() if key != "reason"}
                await client.send(reason_error(request.id, "spend_limit_reached", str(exc),
                                               extra=extra).to_bytes())
                return
            except TooManyRunsError as exc:
                await client.send(reason_error(request.id, "cap", str(exc)[:200]).to_bytes())
                return
            except (RunNotFoundError, GroupNotFoundError):
                await client.send(reason_error(request.id, "not_found",
                                               "That run or group no longer exists.").to_bytes())
                return
            except ValueError as exc:
                await client.send(reason_error(request.id, "invalid_params",
                                               str(exc)[:200]).to_bytes())
                return
            await client.send(ResultMessage.create(request.id, json.dumps(body)).to_bytes())
        return handle

    def _audit_event(self, event: str, data: Mapping[str, Any]) -> bool:
        try:
            self._audit.log_event(event, dict(data))
            return True
        except Exception:
            _log.warning("audit write failed for %s", event)
            return False

    def _verify(self, method: str, params: Mapping[str, Any], client: Any) -> Any:
        claim = OwnerAuthClaim.from_params(str(getattr(client, "address", "")), params)
        if self._owner_auth is None:
            return verify_asserted_claim(claim.asserted)
        try:
            return self._owner_auth.verify(method, params, claim)
        except Exception:
            _log.warning("owner auth verifier failed for %s", method)
            return verify_asserted_claim(None)

    # -- spend --------------------------------------------------------------------------------

    async def _spend_status(self, params: Mapping[str, Any], client: Any) -> Any:
        return self._spend.status().to_wire()

    async def _spend_set_limit(self, params: Mapping[str, Any], client: Any) -> Any:
        if "limit_usd" not in params:
            raise _invalid("limit_usd is required (a number, or null for no limit)")
        new = params["limit_usd"]
        loosening = self._spend.is_loosening(new)   # validates; ValueError → invalid_params
        auth_fields: dict[str, Any] = {"owner_authenticated": False}
        if loosening:
            result = self._verify("spend.set_limit", params, client)
            reason = owner_auth_error_reason(result)
            if reason is not None:
                raise RequestRefused(reason, "Raising the daily limit needs Touch ID.")
            auth_fields = result.audit_fields()
        current = self._spend.status().limit_usd
        audited = self._audit_event("mission.spend_limit", {
            "from": current, "to": new, "loosening": loosening, **auth_fields})
        if loosening and not audited:
            raise RequestRefused("store_unavailable", "The audit log couldn't record this.")
        try:
            status = self._spend.set_limit(new)
        except AdapterError:
            raise RequestRefused("store_unavailable", "The limit couldn't be saved.") from None
        body = status.to_wire()
        if not audited:
            body["audit"] = "store_unavailable"
        return body

    async def _helper_caps_get(self, params: Mapping[str, Any], client: Any) -> Any:
        assert self._helper_caps is not None
        return self._helper_caps.get().to_wire()

    async def _helper_caps_set(self, params: Mapping[str, Any], client: Any) -> Any:
        assert self._helper_caps is not None
        if "per_helper_usd" not in params or "per_request_usd" not in params:
            raise _invalid("per_helper_usd and per_request_usd are required (a number, or null "
                           "for no cap)")
        wanted = HelperCaps(params["per_helper_usd"], params["per_request_usd"])
        loosening = self._helper_caps.is_loosening(wanted)  # validates → invalid_params
        auth_fields: dict[str, Any] = {"owner_authenticated": False}
        if loosening:
            result = self._verify("spend.set_helper_caps", params, client)
            reason = owner_auth_error_reason(result)
            if reason is not None:
                raise RequestRefused(reason, "Raising an agent budget needs Touch ID.")
            auth_fields = result.audit_fields()
        new = self._helper_caps.validate(wanted)
        audited = self._audit_event("mission.helper_caps", {
            "from": self._helper_caps.get().to_wire(), "to": new.to_wire(),
            "loosening": loosening, **auth_fields})
        if loosening and not audited:
            raise RequestRefused("store_unavailable", "The audit log couldn't record this.")
        try:
            body = self._helper_caps.set(new).to_wire()
        except AdapterError:
            raise RequestRefused("store_unavailable", "The caps couldn't be saved.") from None
        if not audited:
            body["audit"] = "store_unavailable"
        return body

    # -- mission ------------------------------------------------------------------------------

    async def _mission_snapshot(self, params: Mapping[str, Any], client: Any) -> Any:
        assert self._mission is not None
        limit = params.get("ended_limit", 50)
        cursor = params.get("ended_cursor")
        return self._mission.snapshot(ended_limit=limit, ended_cursor=cursor).to_wire()

    # -- layouts ------------------------------------------------------------------------------

    async def _layout_get(self, params: Mapping[str, Any], client: Any) -> Any:
        assert self._layouts is not None
        return (await self._layouts.layout(_run_id(params))).to_wire()

    async def _layout_pin(self, params: Mapping[str, Any], client: Any) -> Any:
        assert self._layouts is not None
        return (await self._layouts.pin(_run_id(params))).to_wire()

    async def _layout_unpin(self, params: Mapping[str, Any], client: Any) -> Any:
        assert self._layouts is not None
        return (await self._layouts.unpin(_run_id(params))).to_wire()

    async def _layout_undo(self, params: Mapping[str, Any], client: Any) -> Any:
        assert self._layouts is not None
        layout = await self._layouts.undo(_run_id(params))
        if layout is None:
            raise RequestRefused("not_found", "There is no layout change to undo.")
        return layout.to_wire()

    async def _layout_set(self, params: Mapping[str, Any], client: Any) -> Any:
        assert self._layouts is not None
        run_id = _run_id(params)
        try:
            intent = LayoutIntent(str(params.get("intent")))
        except ValueError:
            raise _invalid("intent must be a layout intent") from None
        return (await self._layouts.choose(run_id, intent)).to_wire()

    # -- reports and comparison ----------------------------------------------------------------

    async def _paths(self, task_id: str | None) -> tuple[str, ...] | None:
        if self._receipt_paths is None or task_id is None:
            return None
        try:
            return await self._receipt_paths(task_id)
        except Exception:
            return None

    async def _side(self, run_id: RunId) -> Any:
        assert self._runs is not None and self._facts is not None
        if self._history is not None:            # also after a restart (the run index)
            snap, facts = await self._history.side(run_id)
        else:
            snap, facts = self._runs.get(run_id), self._facts.get(run_id)
        return snap, facts, await self._paths(snap.task_id)

    async def _run_compare(self, params: Mapping[str, Any], client: Any) -> Any:
        a, b = await self._side(_run_id(params, "a")), await self._side(_run_id(params, "b"))
        return compare_runs(a, b).to_wire()

    async def _run_report(self, params: Mapping[str, Any], client: Any) -> Any:
        if params.get("format", "markdown") != "markdown":
            raise _invalid("format must be markdown")
        snap, facts, paths = await self._side(_run_id(params))
        return render_report(snap, facts, paths=paths, now_ms=self._clock.wall_ms(),
                             helpers=await self._helpers_of(snap.id)).to_wire()

    async def _helpers_of(self, lead: RunId) -> tuple[HelperResult, ...]:
        """The agents this run started (lead + workers), oldest first."""
        assert self._runs is not None and self._facts is not None
        if self._history is not None:
            return await self._history.helpers_of(lead)
        children = sorted((s for s in self._runs.list() if s.spec.parent == lead),
                          key=lambda s: (s.started_ms, s.id))
        return tuple(HelperResult.of(s, self._facts.get(s.id)) for s in children)

    # -- best-of-N ------------------------------------------------------------------------------

    def _best(self) -> BestOfN:
        assert self._best_of is not None
        return self._best_of

    async def _bestof_start(self, params: Mapping[str, Any], client: Any) -> Any:
        try:
            mode = ExecutionMode(params.get("mode", "direct"))
        except ValueError:
            raise _invalid("mode must be direct or teacher") from None
        if mode is ExecutionMode.PLAN:
            raise _invalid("variants already plan; pick direct or teacher for the winner")
        spec = RunSpec(task=params.get("task"),  # type: ignore[arg-type]
                       workspace_id=params.get("workspace_id", DEFAULT_WORKSPACE_ID), mode=mode,
                       model=params.get("model"), deep_think=params.get("deep_think", False),
                       budget=RunBudget.from_wire(params.get("budget")))
        edits = params.get("edits", False)
        if not isinstance(edits, bool):
            raise _invalid("edits must be true or false")
        approaches = params.get("approaches")
        models = params.get("models")
        if approaches is not None and not isinstance(approaches, list):
            raise _invalid("approaches must be a list")
        if models is not None and (not isinstance(models, list) or not all(
                m is None or isinstance(m, str) for m in models)):
            raise _invalid("models must be a list of model ids or nulls")
        try:
            group = await self._best().start(
                spec, params.get("n"),  # type: ignore[arg-type]
                approaches=None if approaches is None else [Approach(a) for a in approaches],
                models=models, client=client, edits=edits)
        except ValueError as exc:
            reason = _BEST_OF_REFUSALS.get(str(exc))
            if reason is None:
                raise
            raise RequestRefused(reason, _choose_message(str(exc))) from None  # type: ignore[arg-type]
        self._audit_event("mission.bestof_start", {"group_id": group.group_id,
                                                   "n": len(group.variants),
                                                   "task_digest": digest(spec.task)})
        return group.to_wire()

    async def _bestof_get(self, params: Mapping[str, Any], client: Any) -> Any:
        return self._best().get(_group_id(params)).to_wire()

    async def _bestof_list(self, params: Mapping[str, Any], client: Any) -> Any:
        return {"groups": [group.to_wire() for group in self._best().list()]}

    async def _bestof_choose(self, params: Mapping[str, Any], client: Any) -> Any:
        group_id, run_id = _group_id(params), _run_id(params)
        edits = self._best().get(group_id).edits
        auth_fields: dict[str, Any] = {}
        if edits:
            # Landing a version's changes writes the real folder: the owner's Touch ID first,
            # on the exact diff they reviewed (its digest).
            result = self._verify("bestof.choose", params, client)
            reason = owner_auth_error_reason(result)
            if reason is not None:
                raise RequestRefused(reason, "Landing a version's changes needs Touch ID.")
            auth_fields = result.audit_fields()
            digest_param = params.get("digest")
            if digest_param is not None and not isinstance(digest_param, str):
                raise _invalid("digest must be the reviewed diff's digest")
            if not digest_param:   # refused before it is audited as a choice
                raise RequestRefused("invalid_params", _choose_message("review_first"))
            # Audit before act: the owner's choice and the exact diff reviewed (its digest).
            if not self._audit_event("mission.bestof_choose",
                                     {"group_id": group_id, "run_id": run_id,
                                      "digest": digest_param, **auth_fields}):
                raise RequestRefused("store_unavailable", "The audit log couldn't record this.")

        async def send_shell(action: str, payload: Mapping[str, Any]) -> bool:
            # The owner's landed-changes controls (undo, conflicts), as a run's own would be.
            message = SystemMessage.lifecycle_event(run_id, domain="shell", action=action,
                                                    payload=dict(payload))
            await client.send(message.to_bytes())
            return True

        try:
            group = await self._best().choose(
                group_id, run_id, client=client,
                expected_digest=params.get("digest") if edits else None,
                send=send_shell if edits else None)
        except ValueError as exc:
            code = _BEST_OF_REFUSALS.get(str(exc))
            if code is None:
                raise
            raise RequestRefused(code, _choose_message(str(exc))) from None  # type: ignore[arg-type]
        except AdapterError as exc:
            message = str(exc.args[0]) if exc.args else "The chosen version couldn't land."
            refusal: ErrorReason = "version_conflict" \
                if "you reviewed" in message else "store_unavailable"
            raise RequestRefused(refusal, message[:1].upper() + message[1:] + ".") from None
        if edits and group.landing is not None:
            self._audit_event("mission.bestof_land", {
                "group_id": group_id, "run_id": run_id, "landed": group.landing.landed,
                "refused": group.landing.refused, "conflicts": group.landing.conflicts,
                "clones_left": group.clones_left})
        else:
            self._audit_event("mission.bestof_choose", {"group_id": group_id, "run_id": run_id})
        return group.to_wire()

    async def _bestof_diff(self, params: Mapping[str, Any], client: Any) -> Any:
        try:
            return self._best().diff(_group_id(params), _run_id(params)).to_wire()
        except ValueError as exc:
            reason = _BEST_OF_REFUSALS.get(str(exc))
            if reason is None:
                raise
            raise RequestRefused(reason, _choose_message(str(exc))) from None  # type: ignore[arg-type]
        except AdapterError:
            raise RequestRefused("store_unavailable",
                                 "That version's copy can't be read.") from None

    async def _bestof_estimate(self, params: Mapping[str, Any], client: Any) -> Any:
        n, model = params.get("n"), params.get("model")
        if isinstance(n, bool) or not isinstance(n, int) or not 2 <= n <= 4:
            raise _invalid("n must be 2 to 4")
        if model is not None and (not isinstance(model, str) or not model.strip()):
            raise _invalid("model must be a model id or null")
        costs = self._history.recent_costs(model) if self._history is not None else []
        return estimate_variants(n, model, costs).to_wire()

    async def _helpers_continue(self, params: Mapping[str, Any], client: Any) -> Any:
        """The owner's "Continue without the rest" on a lead's waiting collect (§10)."""
        ids = _helper_ids(params)
        assert self._delegation is not None
        stopped = await self._delegation.continue_without(ids)
        if stopped is None:
            raise RequestRefused("not_found", "No answer is being waited for from these agents.")
        return {"stopped": stopped}

    async def _agent_messages(self, params: Mapping[str, Any], client: Any) -> Any:
        """Every message of the team these agents belong to: the owner sees them all (§10)."""
        ids = _helper_ids(params)
        assert self._agent_mail is not None
        messages = self._agent_mail.for_owner(ids)
        if messages is None:
            raise RequestRefused("not_found", "These aren't one lead's agents.")
        return {"messages": messages}

    async def _helpers_stop(self, params: Mapping[str, Any], client: Any) -> Any:
        """The owner stops helpers: one card's Stop, collect's Stop All, or the lead chat's
        Stop with its helpers (``with_chat``). Only agents a lead started; each is audited."""
        ids = _helper_ids(params)
        with_chat = params.get("with_chat", False)
        if not isinstance(with_chat, bool):
            raise _invalid("with_chat must be true or false")
        assert self._delegation is not None
        if not any(self._delegation.lead_of(run_id) for run_id in ids):
            raise RequestRefused("not_found", "None of these is an agent started by a lead.")
        return {"stopped": await self._delegation.stop_helpers(ids, with_chat=with_chat)}

    async def _bestof_cancel(self, params: Mapping[str, Any], client: Any) -> Any:
        return (await self._best().cancel(_group_id(params))).to_wire()

    async def _bestof_compare(self, params: Mapping[str, Any], client: Any) -> Any:
        group_id = _group_id(params)
        return {"group_id": group_id,
                "comparisons": [c.to_wire() for c in self._best().compare(group_id)]}

    async def _bestof_report(self, params: Mapping[str, Any], client: Any) -> Any:
        assert self._runs is not None and self._facts is not None
        group = self._best().get(_group_id(params))
        sides = []
        for variant in group.variants:
            try:
                snap = self._runs.get(variant.run_id)
            except RunNotFoundError:
                snap = None
            sides.append((variant, snap, self._facts.get(variant.run_id)))
        return render_group_report(group, tuple(sides), now_ms=self._clock.wall_ms()).to_wire()


def _choose_message(code: str) -> str:
    return {
        "variant_not_ready": "That variant is still working. Pick it when it finishes.",
        "variant_failed": "That variant failed or was stopped, so it can't be picked.",
        "already_chosen": "Another variant was already picked.",
        "cancelled": "This comparison was cancelled.",
        "not_in_group": "That run isn't one of this comparison's variants.",
        "read_only": ("This workspace is Read Only, so versions can't change its files. Start "
                      "them as proposals instead."),
        "edits_unavailable": ("Versions that change files need the agent's environment, "
                              "which isn't available."),
        "review_first": "Review this version's changes before landing them.",
        "not_edits": "These versions only proposed changes; there is nothing to review.",
    }[code]
