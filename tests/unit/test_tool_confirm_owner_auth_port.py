"""The confirming connection and verifier, not raw params, authorize a T0 card."""

import asyncio
import json
from types import SimpleNamespace

import pytest

from agent_host.adapters.ipc_approval import _decide
from tests.unit.test_approval_contract import request as approval_card
from tests.unit.test_permission_grants import _Client, _infra


class Verifier:
    def __init__(self, *, verified=False, failure=None):
        self.verified = verified
        self.failure = failure
        self.calls = []

    def verify(self, method, params, claim):
        self.calls.append((method, params, claim))
        if self.failure:
            raise self.failure
        return SimpleNamespace(verified=self.verified)


def pending(verifier=None, **params):
    responses = {}
    infra = _infra(responses)
    if verifier is not None:
        infra._owner_auth = verifier
    future = asyncio.get_running_loop().create_future()
    infra._pending_tool_confirmations["approval-1"] = ("c", future)
    request = SimpleNamespace(id="confirm-1", params={
        "request_id": "approval-1", "approved": True, "decision": "once", **params,
    })
    return infra, request, future, responses


@pytest.mark.asyncio
@pytest.mark.parametrize("claimed,verified", [(True, False), (None, True)])
async def test_handler_uses_port_not_param(claimed, verified):
    verifier = Verifier(verified=verified)
    infra, request, future, responses = pending(verifier, owner_authenticated=claimed)
    await infra.handle_tool_confirm(request, _Client())
    assert future.result() is True
    assert responses == {"approval-1": ("once", verified)}
    call, = verifier.calls
    assert call[:2] == ("tool.confirm", request.params)
    assert call[2].connection_id == "c"
    assert call[2].asserted is claimed and call[2].envelope is None


@pytest.mark.asyncio
async def test_claim_carries_request_connection_id():
    verifier = Verifier(verified=True)
    infra, request, future, _ = pending(verifier, owner_auth={"v": 1})
    client = _Client()
    client.address = 12345
    infra._pending_tool_confirmations["approval-1"] = (client.address, future)
    await infra.handle_tool_confirm(request, client)
    assert verifier.calls[0][2].connection_id == "12345"
    assert verifier.calls[0][2].envelope == {"v": 1}


@pytest.mark.asyncio
async def test_verifier_exception_denies_without_logging_claim_content(caplog):
    verifier = Verifier(failure=RuntimeError("PRIVATE_SIGNATURE_AND_CLAIM"))
    infra, request, future, responses = pending(verifier, owner_authenticated=True)
    client = _Client()
    await infra.handle_tool_confirm(request, client)
    assert future.result() is True  # Preserve the owner's yes/no; the auth gate denies below.
    assert responses["approval-1"] == ("once", False)
    assert _decide(approval_card(requires_owner_auth=True), True, responses["approval-1"]) == "deny"
    assert "PRIVATE_SIGNATURE_AND_CLAIM" not in caplog.text
    assert "PRIVATE_SIGNATURE_AND_CLAIM" not in str(client.sent)
    assert len(verifier.calls) == 1


@pytest.mark.asyncio
@pytest.mark.parametrize("verified", [1, "true", [True]])
async def test_broken_verifier_truthy_result_does_not_authorize(verified):
    infra, request, future, responses = pending(Verifier(verified=verified), owner_authenticated=True)
    await infra.handle_tool_confirm(request, _Client())
    assert future.result() is True
    assert responses["approval-1"] == ("once", False)


@pytest.mark.asyncio
@pytest.mark.parametrize("claim,expected", [(True, True), ("true", False), (1, False), (None, False)])
async def test_uninitialised_handler_keeps_t0_semantics(claim, expected):
    infra, request, future, responses = pending(owner_authenticated=claim)
    await infra.handle_tool_confirm(request, _Client())
    assert future.result() is True
    assert responses["approval-1"] == ("once", expected)


@pytest.mark.asyncio
async def test_wrong_client_still_refused_before_auth_is_read():
    verifier = Verifier(verified=True)
    infra, request, future, responses = pending(verifier, owner_authenticated=True)
    client = _Client()
    client.address = "stranger"
    await infra.handle_tool_confirm(request, client)
    assert not future.done() and responses == {} and verifier.calls == []
    assert "same client" in json.loads(client.sent[0])["error"]["message"]


@pytest.mark.asyncio
@pytest.mark.parametrize("finished", [False, True])
async def test_stale_t0_card_reports_machine_readable_expired(finished):
    infra, request, future, responses = pending(Verifier(verified=True))
    if finished:
        future.set_result(False)
    else:
        infra._pending_tool_confirmations.clear()
    client = _Client()
    await infra.handle_tool_confirm(request, client)
    error = json.loads(client.sent[0])["error"]
    assert error["code"] == -32010
    assert error["data"]["reason"] == "expired"
    assert not responses

@pytest.mark.asyncio
@pytest.mark.parametrize('expire_during_auth', [False, True])
async def test_clock_expired_approval_never_reaches_answer_mutation(expire_during_auth):
    class ExpiringFuture(asyncio.Future):
        expired = not expire_during_auth
        @property
        def approval_expired(self):
            return self.expired
    future = ExpiringFuture()
    class ClockVerifier(Verifier):
        def verify(self, *args):
            future.expired = True
            return super().verify(*args)
    verifier = ClockVerifier(verified=True)
    infra, request, _, responses = pending(verifier)
    infra._pending_tool_confirmations['approval-1'] = ('c', future)
    client = _Client()
    await infra.handle_tool_confirm(request, client)
    assert not future.done()
    assert responses == {}
    error = json.loads(client.sent[0])['error']
    assert error['code'] == -32010 and error['data']['reason'] == 'expired'
    assert len(verifier.calls) == (1 if expire_during_auth else 0)
