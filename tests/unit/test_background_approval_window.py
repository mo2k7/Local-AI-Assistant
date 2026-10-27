"""A background run's approval cards wait 24 hours (owner decision); others keep the default."""

from __future__ import annotations

import asyncio
import time

import pytest

from agent_host.adapters.ipc_approval import IPCApprovalPort
from agent_host.contracts.types.inbox import BACKGROUND_APPROVAL_WINDOW_MS
from agent_host.ipc.protocol import IncomingRequest
from tests.unit.test_approval_contract import Client, answer, request
from tests.unit.test_desktop_approval_deadlines import Bridge
from tests.unit.test_request_permission import (  # shared harness
    _confirm,
    _pending_card,
    _permission_responses,
    _prompt,
    _start,
    _status_complete,
    _stop,
    _wait_until,
    _stub_plan_mode_nlp_classifier,  # noqa: F401
    anyio_backend,  # noqa: F401
    harness,  # noqa: F401
    server_harness,  # noqa: F401
)

RUN = "run-" + "a" * 32


def _policy(request_id: str) -> int | None:
    return BACKGROUND_APPROVAL_WINDOW_MS if request_id == RUN else None


def _port() -> tuple[IPCApprovalPort, Bridge, dict, dict]:
    bridge, pending, responses = Bridge(), {}, {}
    port = IPCApprovalPort(bridge, pending, responses, timeout_s=0.05)
    port.set_window_policy(_policy)
    return port, bridge, pending, responses


@pytest.mark.asyncio
async def test_background_run_card_waits_24h() -> None:
    port, bridge, pending, responses = _port()
    before = int(time.time() * 1000)
    ask = asyncio.create_task(port.requester(client=Client(), request_id=RUN)(request()))
    await asyncio.sleep(0.3)  # far past the 50 ms default
    assert not ask.done()
    fields = bridge.cards[0]["tool"]["arguments"]
    assert fields["timeout_ms"] == BACKGROUND_APPROVAL_WINDOW_MS
    assert fields["expires_at_ms"] - before >= BACKGROUND_APPROVAL_WINDOW_MS - 1000
    await answer(pending, responses, "once")
    assert await ask == "once"


@pytest.mark.asyncio
async def test_foreground_card_keeps_its_default_window() -> None:
    port, bridge, _, _ = _port()
    decision = await port.requester(client=Client(), request_id="req-1")(request())
    assert decision == "timeout"
    assert bridge.cards[0]["tool"]["arguments"]["timeout_ms"] == 50


@pytest.mark.asyncio
async def test_background_window_is_not_charged_to_the_prompt_budget() -> None:
    port, bridge, pending, responses = _port()
    ask = port.requester(client=Client(), request_id=RUN)
    for _ in range(2):  # the 15-minute per-prompt budget would cap a second 24 h card
        decision, _ = await asyncio.gather(ask(request()), answer(pending, responses, "once"))
        assert decision == "once"
    assert [c["tool"]["arguments"]["timeout_ms"] for c in bridge.cards] == \
        [BACKGROUND_APPROVAL_WINDOW_MS] * 2


@pytest.mark.asyncio
async def test_a_failing_policy_falls_back_to_the_default() -> None:
    port, bridge, _, _ = _port()

    def broken(_request_id: str) -> int | None:
        raise RuntimeError("run manager gone")

    port.set_window_policy(broken)
    assert await port.requester(client=Client(), request_id=RUN)(request()) == "timeout"
    assert bridge.cards[0]["tool"]["arguments"]["timeout_ms"] == 50


@pytest.mark.anyio
async def test_request_permission_wait_uses_background_window(harness) -> None:  # noqa: F811
    run_task, server, client, session_id = await _start(harness)
    try:
        orchestrator = server.handlers["prompt"].__self__._orchestrator
        orchestrator._confirmation_timeout_seconds = 0.2  # the floor is 30 s in production
        orchestrator.set_approval_window(_policy)
        await _prompt(server, client, session_id, "req-fg")
        await _wait_until(lambda: _status_complete(client, "req-fg"), what="foreground")
        assert _permission_responses()[-1]["granted"] is False  # timed out at 0.2 s
        await _prompt(server, client, session_id, RUN)
        await _wait_until(lambda: _pending_card(client, RUN), what="background card")
        await asyncio.sleep(0.6)
        assert not _status_complete(client, RUN)  # still waiting for the owner
        await _confirm(server, client, RUN, True)
        await _wait_until(lambda: _status_complete(client, RUN), what="background done")
        assert _permission_responses()[-1]["granted"] is True
    finally:
        await _stop(run_task)


def test_incoming_request_is_reexported() -> None:
    assert IncomingRequest  # the harness helpers build IncomingRequest params
