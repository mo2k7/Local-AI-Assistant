"""Ports for owner approvals and request_permission classification."""

from __future__ import annotations

from collections.abc import Mapping
from typing import Any, Protocol

from agent_host.contracts.types.approval import ApprovalRequester, PermissionClass


class ApprovalPort(Protocol):
    def requester(self, *, client: Any, request_id: str) -> ApprovalRequester:
        """An approval function bound to one prompt and the client that sent it."""
        ...


class PermissionClassifier(Protocol):
    def classify(self, tool: str, request: Mapping[str, Any]) -> PermissionClass:
        """Classify a ``request_permission`` call (``request`` is its arguments)."""
        ...
