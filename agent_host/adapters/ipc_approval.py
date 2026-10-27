"""Owner approvals over the existing ``tool_call`` (PENDING) / ``tool.confirm`` messages.

The app sees a PENDING tool card whose arguments carry ``approval_id`` and the request
fields, and answers with ``tool.confirm {request_id: approval_id, approved, decision,
owner_authenticated}``. Older apps that send only ``approved`` get ``"once"``/``"deny"``.
"""

from __future__ import annotations

import asyncio
import contextlib
import math
import time
from contextlib import AbstractContextManager
from dataclasses import replace
from agent_host.contracts.ports.clock import Clock
from agent_host.contracts.ports.audit import AuditPort
import logging
import uuid
from collections.abc import Awaitable, Callable, Mapping
from typing import Any, cast

from agent_host.contracts.types.approval import (
    DECISIONS,
    APPROVAL_TIMEOUT_DEFAULT_S,
    ApprovalOutcome,
    ApprovalOutcomeSink,
    ApprovalResolution,
    ApprovalVia,
    ApprovalFuture,
    current_approval_wait_budget,
    ApprovalDecision,
    ApprovalRequest,
    ApprovalRequester,
    PermissionClass,
)
from agent_host.contracts.types.ipc_messages import ToolCallNotification

logger = logging.getLogger(__name__)

#: Ruling 82d: the card was shown but the owner didn't answer within the timeout. It is
#: distinct from "deny" (the owner said no): nothing runs either way, but the tool tells
#: the model so, audits it as a timeout, and never makes it sticky. Every caller that
#: accepts only "once"/"always" treats it as not approved.
APPROVAL_TIMEOUT: ApprovalDecision = cast(ApprovalDecision, "timeout")
#: Ruling 82d addendum: the card couldn't be shown (not delivered, or the connection failed).
#: Not the owner's "no" either: nothing runs, the tool says so, audits it as undelivered and
#: never makes it sticky. Callers that accept only "once"/"always" treat it as not approved.
APPROVAL_UNDELIVERED: ApprovalDecision = cast(ApprovalDecision, "undelivered")


class _Clock:
    def wall_ms(self) -> int:
        return time.time_ns() // 1_000_000

    def monotonic_ms(self) -> int:
        return time.monotonic_ns() // 1_000_000


class IPCApprovalPort:
    def __init__(self, ipc_bridge: Any,
                 pending_tool_confirmations: dict[str, tuple[str, asyncio.Future[bool]]],
                 approval_responses: dict[str, tuple[str, bool]], *,
                 timeout_s: float = APPROVAL_TIMEOUT_DEFAULT_S, clock: Clock | None = None,
                 timeout_exempt: Callable[[], AbstractContextManager] = contextlib.nullcontext,
                 audit: AuditPort | None = None,
                 audit_record: Callable[[str, dict[str, Any]], Awaitable[None]] | None = None,
                 outcome_sink: ApprovalOutcomeSink | None = None) -> None:
        if not math.isfinite(timeout_s) or timeout_s <= 0:
            raise ValueError("approval timeout must be finite and positive")
        self._bridge, self._pending, self._responses = (ipc_bridge, pending_tool_confirmations,
                                                        approval_responses)
        self._timeout_s = timeout_s
        self._clock = clock if clock is not None else _Clock()
        self._timeout_exempt, self._audit, self._outcome_sink = timeout_exempt, audit, outcome_sink
        self._audit_record = audit_record
        self._deliveries: set[asyncio.Task[Any]] = set()

    # Session 2: a per-request card window (ms) that replaces the default, e.g. 24 h for a
    # background run's cards (owner decision). None leaves every card on the default.
    _window_policy: Callable[[str], int | None] | None = None

    def set_window_policy(self, policy: Callable[[str], int | None] | None) -> None:
        self._window_policy = policy

    def _policy_window_ms(self, request_id: str) -> int | None:
        if self._window_policy is None:
            return None
        try:
            window = self._window_policy(request_id)
        except Exception as exc:  # fail to the default window, never to "no deadline"
            logger.warning("approval window policy failed: %s", type(exc).__name__)
            return None
        if isinstance(window, bool) or not isinstance(window, int) or window <= 0:
            return None
        return window

    def requester(self, *, client: Any, request_id: str) -> ApprovalRequester:
        # Owned by this prompt's requester, not a process-global request-id registry.
        # Reserve before awaiting so concurrent cards also respect M5's total cap.
        current_budget = current_approval_wait_budget()
        remaining_ms = current_budget if current_budget is not None else [900_000]

        async def ask(approval: ApprovalRequest) -> ApprovalDecision:
            return await self._ask(client, request_id, approval, remaining_ms)
        return ask

    async def _ask(self, client: Any, request_id: str, approval: ApprovalRequest,
                   budget: list[int]) -> ApprovalDecision:
        approval_id = f"approval-{uuid.uuid4()}"
        policy_window = self._policy_window_ms(request_id)
        if policy_window is not None:
            # Not charged to the prompt's total approval budget: the owner chose this window.
            timeout_ms, charged_ms = policy_window, 0
        else:
            timeout_ms = min(max(1, round(self._timeout_s * 1000)), budget[0])
            charged_ms = timeout_ms
        budget[0] -= charged_ms
        started_ms = self._clock.monotonic_ms()
        expires_at_ms = self._clock.wall_ms() + timeout_ms
        future = ApprovalFuture(clock=self._clock, deadline_ms=started_ms + timeout_ms)
        self._pending[approval_id] = (str(getattr(client, "address", "")), future)
        resolution: tuple[ApprovalResolution, ApprovalVia] | None = None
        cancelled: asyncio.CancelledError | None = None
        approved = False
        delivery: asyncio.Task[bool] | None = None
        delivery_live = True

        def delivery_valid() -> bool:
            return delivery_live and not future.approval_expired and approval_id in self._pending

        def delivery_finished(task: asyncio.Task[Any]) -> None:
            self._deliveries.discard(task)
            if not task.cancelled():
                task.exception()

        try:
            with self._timeout_exempt():
                if timeout_ms <= 0:
                    resolution = ("timedOut", "host")
                else:
                    if len(self._deliveries) >= 128:
                        raise ConnectionError("approval delivery capacity exhausted")
                    send = self._bridge.bind_request_sender(
                        client=client, request_id=request_id, require_in_flight=True,
                        delivery_valid=delivery_valid,
                    )
                    payload=ToolCallNotification.approval_request(request_id, approval.tool, {
                            "approval_id": approval_id, "title": approval.title,
                            "detail": approval.detail, "reasons": list(approval.reasons),
                            "risk": approval.risk, "offers_always": approval.offers_always,
                            "requires_owner_auth": approval.requires_owner_auth,
                            "expires_at_ms": expires_at_ms, "timeout_ms": timeout_ms,
                        }, result=approval.title).to_bytes()
                    delivery = asyncio.create_task(send(payload))
                    self._deliveries.add(delivery)
                    delivery.add_done_callback(delivery_finished)
                    remaining = max(0, started_ms + timeout_ms - self._clock.monotonic_ms()) / 1000
                    done, _ = await asyncio.wait({delivery}, timeout=remaining)
                    if not done or future.approval_expired:
                        raise TimeoutError
                    delivered = delivery.result()
                    if not delivered:
                        resolution = ("undelivered", "host")
                    else:
                        remaining = max(0, started_ms + timeout_ms - self._clock.monotonic_ms()) / 1000
                        if future.approval_expired:
                            raise TimeoutError
                        approved = await asyncio.wait_for(future, timeout=remaining)
                        if future.approval_expired:
                            raise TimeoutError
        except TimeoutError:
            resolution = ("timedOut", "host")
        except ConnectionError:
            resolution = ("disconnected", "host")
        except asyncio.CancelledError as exc:
            cancelled = exc
            if not self._bridge.client_is_connected(client):
                resolution = ("disconnected", "host")
            elif self._bridge.is_request_cancelled(request_id):
                resolution = ("deny", "stop")
            else:
                resolution = ("deny", "host")
        except Exception as exc:
            # Includes outbox/persistence errors: never leave an actionable card pending.
            logger.warning("approval delivery failed: %s", type(exc).__name__)
            resolution = ("undelivered", "host")
        finally:
            delivery_live = False
            if delivery is not None and not delivery.done():
                delivery.cancel()
            if not future.done():
                future.cancel()
            self._pending.pop(approval_id, None)
            answer = self._responses.pop(approval_id, None)
            waited = max(0, self._clock.monotonic_ms() - started_ms)
            budget[0] += max(0, charged_ms - waited) if charged_ms else 0
        decision, via = resolution or (_decide(approval, approved, answer), "card")
        outcome = ApprovalOutcome(approval_id, request_id, approval.tool, decision, via,
                                  bool(answer and answer[1] and decision in ("once", "always")),
                                  self._clock.wall_ms(), waited, timeout_ms)
        if self._audit is not None or self._audit_record is not None:
            try:
                if self._audit_record is not None:
                    await self._audit_record("approval_resolved", outcome.to_audit(risk=approval.risk))
                elif self._audit is not None:
                    self._audit.log_event("approval_resolved", outcome.to_audit(risk=approval.risk))
            except asyncio.CancelledError as exc:
                cancelled = exc
                outcome = replace(outcome, decision="deny", via="host", owner_authenticated=False)
            except Exception as exc:
                logger.warning("approval audit failed: %s", type(exc).__name__)
                if outcome.decision in ("once", "always"):
                    outcome = replace(outcome, decision="deny", via="host", owner_authenticated=False)
        if self._outcome_sink is not None:
            try:
                self._outcome_sink(outcome, approval)
            except Exception as exc:
                logger.warning("approval outcome sink failed: %s", type(exc).__name__)

        async def emit() -> None:
            try:
                await self._bridge.send_task_event(client=client, request_id=request_id,
                    domain="approval", action="resolved", payload=outcome.to_wire(),
                    require_in_flight=False)
            except Exception as exc:
                logger.warning("approval resolution send failed: %s", type(exc).__name__)
        # A cancelled card delivery may still own durable storage and the per-request
        # lock. Resolution attempts cannot turn that storage lifetime into owner wait.
        # Both operations stay in one bounded registry until they actually settle.
        async def attempt_resolution() -> None:
            if len(self._deliveries) >= 256:
                logger.warning("approval resolution delivery capacity exhausted")
                return
            emission = asyncio.create_task(emit())
            self._deliveries.add(emission)
            emission.add_done_callback(delivery_finished)
            try:
                await asyncio.wait({emission}, timeout=min(1.0, self._timeout_s))
            finally:
                if not emission.done():
                    emission.cancel()

        if cancelled is not None:
            try:
                await asyncio.shield(asyncio.create_task(attempt_resolution()))
            except asyncio.CancelledError:
                pass
            raise cancelled
        await attempt_resolution()
        # Preserve Ruling 82d's caller distinctions (timeouts are never sticky denials).
        if outcome.decision == "timedOut":
            return APPROVAL_TIMEOUT
        if outcome.decision in ("disconnected", "undelivered"):
            return APPROVAL_UNDELIVERED
        return outcome.effective


def _decide(
    approval: ApprovalRequest, approved: bool, answer: tuple[str, bool] | None
) -> ApprovalDecision:
    if approved is not True:
        return "deny"
    decision, owner_authenticated = answer or ("once", False)
    if decision not in DECISIONS or decision == "deny":
        return "deny"
    if decision == "always" and not approval.offers_always:
        return "deny"
    if approval.requires_owner_auth and not owner_authenticated:
        return "deny"
    return decision  # type: ignore[return-value]


class PluginPermissionClassifier:
    """Per-tool classifiers registered at the composition root; fails closed."""

    def __init__(self) -> None:
        self._rules: dict[str, Callable[[Mapping[str, Any]], PermissionClass]] = {}

    def register(self, tool: str, rule: Callable[[Mapping[str, Any]], PermissionClass]) -> None:
        self._rules[tool] = rule

    def classify(self, tool: str, request: Mapping[str, Any]) -> PermissionClass:
        rule = self._rules.get(tool)
        if rule is None:
            return PermissionClass()
        try:
            result = rule(request)
        except Exception as exc:  # a broken rule must never skip a prompt
            logger.warning("permission classifier for %s failed: %s", tool, exc)
            return PermissionClass()
        return result if isinstance(result, PermissionClass) else PermissionClass()
