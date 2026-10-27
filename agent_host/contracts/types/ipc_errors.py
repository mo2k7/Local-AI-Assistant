"""Stable redesign error reasons (D-24). The UI branches on data.reason only."""

from __future__ import annotations

from collections.abc import Mapping
from types import MappingProxyType
from typing import Any, Final, Literal, get_args

from agent_host.contracts.types.ipc_messages import ErrorMessage
from agent_host.contracts.types.json_values import copy_json_object

ErrorReason = Literal[
    "invalid_params", "not_found", "owner_auth_required", "owner_auth_invalid",
    "above_floor", "locked", "version_conflict", "store_unavailable",
    "not_owner", "not_in_flight", "busy", "expired", "superseded", "capability_missing",
    "blocked_path", "outside_ceiling", "cap", "spend_limit_reached", "chat_busy",
    "read_only",
]
ERROR_REASONS: Final[frozenset[str]] = frozenset(get_args(ErrorReason))
CODE_MALFORMED: Final = -32602
CODE_REFUSED: Final = -32600
CODE_INTERNAL: Final = -32603
REASON_CODES: Final[Mapping[str, int]] = MappingProxyType({
    reason: (CODE_MALFORMED if reason == "invalid_params"
             else CODE_INTERNAL if reason == "store_unavailable" else CODE_REFUSED)
    for reason in get_args(ErrorReason)
})


def _extra_data(reason: ErrorReason, extra: Mapping[str, Any] | None) -> dict[str, Any]:
    if not isinstance(reason, str) or reason not in ERROR_REASONS:
        raise ValueError("Unknown IPC error reason")
    body = copy_json_object(extra) if extra is not None else {}
    if "reason" in body:
        raise ValueError("extra must not set 'reason'")
    return body


class RequestRefused(Exception):
    """Use-case refusal, translated by the IPC handler; never logged with content.

    The message is owner-facing text without typed, command or note content.
    """

    def __init__(self, reason: ErrorReason, message: str, *,
                 extra: Mapping[str, Any] | None = None) -> None:
        body = _extra_data(reason, extra)
        super().__init__(message)
        self.reason: ErrorReason = reason
        self.message = message
        self.extra: Mapping[str, Any] = MappingProxyType(body)


def reason_error(request_id: str, reason: ErrorReason, message: str, *,
                 extra: Mapping[str, Any] | None = None) -> ErrorMessage:
    """Build a reason-bearing error; invalid reasons/extras raise ValueError."""
    data = {"reason": reason, **_extra_data(reason, extra)}
    return ErrorMessage.create(request_id, REASON_CODES[reason], message, data=data)


def refusal_error(request_id: str, refusal: RequestRefused) -> ErrorMessage:
    return reason_error(request_id, refusal.reason, refusal.message, extra=refusal.extra)
