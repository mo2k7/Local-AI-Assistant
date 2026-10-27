"""D-24: stable reasons, strict JSON extras and immutable refusal snapshots."""

import json
from typing import get_args

import pytest

from agent_host.contracts.types.ipc_errors import (
    CODE_INTERNAL,
    CODE_MALFORMED,
    CODE_REFUSED,
    ERROR_REASONS,
    REASON_CODES,
    ErrorReason,
    RequestRefused,
    reason_error,
    refusal_error,
)
from agent_host.contracts.types.ipc_messages import ErrorMessage

EXPECTED = {
    "invalid_params", "not_found", "owner_auth_required", "owner_auth_invalid", "above_floor",
    "locked", "version_conflict", "store_unavailable", "not_owner", "not_in_flight", "busy",
    "expired", "superseded", "capability_missing", "blocked_path", "outside_ceiling", "cap",
    "spend_limit_reached",  # Session 3: the daily spend cap
    "chat_busy",  # Session 6: one prompt per chat at a time
    "read_only",  # Session 3: best-of-N versions can't change a Read Only workspace
}


def test_reason_set_is_exactly_d24():
    assert ERROR_REASONS == EXPECTED == set(get_args(ErrorReason))
    assert set(REASON_CODES) == EXPECTED
    with pytest.raises(TypeError):
        REASON_CODES["busy"] = -1


def test_codes():
    assert CODE_MALFORMED == ErrorMessage.INVALID_PARAMS == -32602
    assert CODE_REFUSED == ErrorMessage.INVALID_REQUEST == -32600
    assert CODE_INTERNAL == ErrorMessage.INTERNAL_ERROR == -32603
    assert REASON_CODES == {reason: -32602 if reason == "invalid_params" else
                           -32603 if reason == "store_unavailable" else -32600 for reason in EXPECTED}


def test_reason_error_envelope():
    result = reason_error("request-1", "blocked_path", "Blocked location.",
                          extra={"index": 0, "blocked": "~/.ssh"})
    assert json.loads(result.to_json()) == {
        "jsonrpc": "2.0", "id": "request-1", "type": "error",
        "error": {"code": -32600, "message": "Blocked location.",
                  "data": {"reason": "blocked_path", "index": 0, "blocked": "~/.ssh"}},
    }


@pytest.mark.parametrize("reason", ["unknown", "", 1, False, None, []])
def test_reason_error_rejects_unknown_reason(reason):
    with pytest.raises(ValueError):
        reason_error("request", reason, "Refused.")
    with pytest.raises(ValueError):
        RequestRefused(reason, "Refused.")


@pytest.mark.parametrize("extra", [
    {"reason": "busy"}, {"value": float("nan")}, {"value": float("inf")},
    {"value": object()}, {1: "value"}, {"nested": [{False: 1}]},
    {"nested": {"value": float("-inf")}}, True, ["not a mapping"],
])
def test_reason_error_rejects_reserved_and_non_json_extra(extra):
    with pytest.raises(ValueError):
        reason_error("request", "busy", "Refused.", extra=extra)


def test_reason_error_rejects_cycles():
    data = {}
    data["nested"] = data
    with pytest.raises(ValueError):
        reason_error("request", "busy", "Refused.", extra=data)


def test_request_refused_round_trip():
    extra = {"version": 4, "nested": {"values": [True, None, 1.25, "safe"]}}
    refusal = RequestRefused("version_conflict", "Reload state.", extra=extra)
    expected = reason_error("request", "version_conflict", "Reload state.", extra=extra)
    extra["nested"]["values"].append("changed after construction")
    assert refusal_error("request", refusal).to_json() == expected.to_json()
    assert str(refusal) == "Reload state."
    with pytest.raises(TypeError):
        refusal.extra["version"] = 5


def test_reason_error_snapshots_nested_extras():
    extra = {"items": [{"count": 2}]}
    message = reason_error("request", "cap", "Count reached.", extra=extra)
    extra["items"][0]["count"] = 3
    assert json.loads(message.to_json())["error"]["data"]["items"] == [{"count": 2}]
