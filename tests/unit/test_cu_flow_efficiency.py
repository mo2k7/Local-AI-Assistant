"""Deterministic work counts, not claims about live provider latency."""

import asyncio
from copy import deepcopy

import pytest

from agent_host.computer_use.document_actions import DocumentRead
from agent_host.computer_use.ports import ActResult
from tests.unit.cu_live_fakes import Harness, act, done, notes
from tests.unit.test_cu_checkpoints import attach
from tests.unit.test_cu_long_task_features import routine


class CountingStore:
    def __init__(self):
        self.writes = []

    def save(self, key, data):
        self.writes.append(deepcopy(data))


def read_result():
    return ActResult(True, "", "ax", {}, None,
                     document=DocumentRead("Document", 0, 8, 8, "a" * 64, True))


@pytest.mark.asyncio
async def test_bounded_read_avoids_redundant_capture_and_checkpoint_writes():
    h = Harness([act("read_text", element_id=7), done("Document")],
                [notes("Document")], results=[read_result()])
    store = CountingStore()
    attach(h, store)
    assert (await h.run()).ok
    # Initial screen, fresh target precheck, fresh final verification.
    assert h.screen.count == 3
    assert len(store.writes) == 1
    assert store.writes[0]["in_flight"] is False
    metrics = h.audits[-1]
    assert metrics["perception_calls"] == 3
    assert metrics["reused_read_screens"] == 1
    assert metrics["checkpoint_writes"] == 1
    assert metrics["perception_seconds"] >= 0 and metrics["action_seconds"] >= 0


@pytest.mark.asyncio
async def test_owner_control_during_read_forces_new_observation():
    h = Harness([act("read_text", element_id=7), done("OWNER NOTE")],
                [notes("Document"), notes("Document"), notes("OWNER NOTE")],
                results=[read_result()])
    h.actuator.gate = asyncio.Event()
    run = asyncio.create_task(h.run())
    await h.actuator.started.wait()
    h.session.controls.pause()
    h.session.controls.resume()
    h.actuator.gate.set()
    assert (await run).ok
    assert h.reasoner.calls[1]["state"].elements[0].value == "OWNER NOTE"
    assert h.audits[-1]["reused_read_screens"] == 0


@pytest.mark.asyncio
async def test_mutations_still_checkpoint_before_dispatch_and_after_outcome():
    h = Harness([act("scroll", element_id=7, direction="down"), done("Document")],
                [notes("Document")])
    store = CountingStore()
    attach(h, store)
    assert (await h.run()).ok
    assert [w["in_flight"] for w in store.writes] == [False, True, False]
    assert h.screen.count == 4


@pytest.mark.asyncio
async def test_routine_does_not_claim_another_model_call_for_each_step():
    h = Harness([act("sequence", steps=routine()), done("Document")], [notes("Document")])
    assert (await h.run()).ok
    planning = [e for e in h.ui.of("step") if e.get("status") == "planning"]
    assert len(planning) == len(h.reasoner.calls) == 2
    assert len(h.actuator.payloads) == 2
