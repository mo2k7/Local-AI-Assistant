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
from typing import Any

from agent_host.contracts.types.approval import (
    DECISIONS,
    ApprovalDecision,
    ApprovalRequest,
    ApprovalRequester,
    PermissionClass,
)
from agent_host.contracts.types.ipc_messages import ToolCallNotification, ToolCallStatus

logger = logging.getLogger(__name__)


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
                payload=ToolCallNotification.create(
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
                    status=ToolCallStatus.PENDING,
                    result=approval.title,
                ).to_bytes(),
                require_in_flight=True,
            )
            if not delivered:
                return "deny"
            approved = await asyncio.wait_for(future, timeout=self._timeout_s)
        except (asyncio.TimeoutError, ConnectionError):
            return "deny"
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
