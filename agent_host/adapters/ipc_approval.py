"""Owner approvals over the existing ``tool_call`` (PENDING) / ``tool.confirm`` messages.

The app sees a PENDING tool card whose arguments carry ``approval_id`` and the request
fields, and answers with ``tool.confirm {request_id: approval_id, approved, decision,
owner_authenticated}``. Older apps that send only ``approved`` get ``"once"``/``"deny"``.
"""

from __future__ import annotations

import asyncio
import logging
import uuid
from collections.abc import Callable, Mapping
from typing import Any, cast

from agent_host.contracts.types.approval import (
    DECISIONS,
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


class IPCApprovalPort:
    def __init__(
        self,
        ipc_bridge: Any,
        pending_tool_confirmations: dict[str, tuple[str, asyncio.Future[bool]]],
        approval_responses: dict[str, tuple[str, bool]],
        *,
        timeout_s: float = 60.0,
    ) -> None:
        self._bridge = ipc_bridge
        self._pending = pending_tool_confirmations
        self._responses = approval_responses
        self._timeout_s = timeout_s

    def requester(self, *, client: Any, request_id: str) -> ApprovalRequester:
        async def ask(approval: ApprovalRequest) -> ApprovalDecision:
            return await self._ask(client, request_id, approval)

        return ask

    async def _ask(self, client: Any, request_id: str, approval: ApprovalRequest) -> ApprovalDecision:
        approval_id = f"approval-{uuid.uuid4()}"
        future: asyncio.Future[bool] = asyncio.get_running_loop().create_future()
        self._pending[approval_id] = (str(getattr(client, "address", "")), future)
        try:
            delivered = await self._bridge.send_request_message(
                client=client,
                request_id=request_id,
                payload=ToolCallNotification.approval_request(
                    request_id,
                    approval.tool,
                    {
                        "approval_id": approval_id,
                        "title": approval.title,
                        "detail": approval.detail,
                        "reasons": list(approval.reasons),
                        "risk": approval.risk,
                        "offers_always": approval.offers_always,
                        "requires_owner_auth": approval.requires_owner_auth,
                    },
                    result=approval.title,
                ).to_bytes(),
                require_in_flight=True,
            )
            if not delivered:
                return APPROVAL_UNDELIVERED
            approved = await asyncio.wait_for(future, timeout=self._timeout_s)
        except asyncio.TimeoutError:
            return APPROVAL_TIMEOUT
        except ConnectionError:
            return APPROVAL_UNDELIVERED
        finally:
            self._pending.pop(approval_id, None)
            answer = self._responses.pop(approval_id, None)
        return _decide(approval, approved, answer)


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
