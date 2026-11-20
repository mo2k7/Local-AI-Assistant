"""The shared real-server harness: ready only after startup by default, mid-startup on request,
and timeouts that name what was pending."""

from __future__ import annotations

import asyncio

import pytest

from tests.unit._harness_diagnostics import explain, replies_for, stuck_tasks
from tests.unit.test_computer_use_task_approval import (  # shared harness
    _FakeServer,
    _start,
    _stop,
    _wait_until,
    server_harness,  # noqa: F401  (fixture re-export)
)


@pytest.fixture
def anyio_backend() -> str:
    return "asyncio"


@pytest.mark.anyio
async def test_the_harness_hands_over_a_started_backend_by_default(
        server_harness, monkeypatch) -> None:  # noqa: F811
    from agent_host.core.background.service import BackgroundService

    start = BackgroundService.start
    release = asyncio.Event()

    async def held_start(self):  # type: ignore[no-untyped-def]
        await release.wait()
        await start(self)

    monkeypatch.setattr(BackgroundService, "start", held_start)
    starting = asyncio.create_task(_start(server_harness))
    await _wait_until(lambda: _FakeServer.latest is not None and bool(_FakeServer.latest.handlers),
                      timeout=30, what="handlers")
    await asyncio.wait({starting}, timeout=0.5)
    assert not starting.done()  # handlers exist, but the Inbox (and so the socket) hasn't started
    release.set()
    run_task, server, _client, _ = await starting
    try:
        assert server is _FakeServer.latest and server.started  # after the Inbox, mission, usage
    finally:
        await _stop(run_task)


@pytest.mark.anyio
async def test_mid_startup_really_goes_in_before_the_services_started(
        server_harness, monkeypatch) -> None:  # noqa: F811
    from agent_host.core.background.service import BackgroundService

    start = BackgroundService.start
    release = asyncio.Event()

    async def held_start(self):  # type: ignore[no-untyped-def]
        await release.wait()  # the Inbox (and so the socket) can't start until released
        await start(self)

    monkeypatch.setattr(BackgroundService, "start", held_start)
    run_task, server, _client, _ = await _start(server_harness, mid_startup=True)
    try:
        assert not server.started  # handlers exist, the backend is still starting
    finally:
        release.set()
        await _wait_until(lambda: server.started, timeout=30, what="the held start")
        await _stop(run_task)


@pytest.mark.anyio
async def test_a_timeout_names_the_pending_tasks_and_the_replies() -> None:
    gate = asyncio.Event()

    async def wedged_lookup() -> None:
        await gate.wait()

    task = asyncio.create_task(wedged_lookup(), name="wedged")
    await asyncio.sleep(0)
    try:
        with pytest.raises(TimeoutError) as raised:
            await _wait_until(lambda: False, timeout=0.05, what="the reply")
        message = str(raised.value)
        assert message.startswith("timed out waiting for the reply; pending: ")
        assert "wedged_lookup @ test_harness_startup.py:" in message
        assert "_wait_until" not in message  # the waiter itself is not "pending"
    finally:
        gate.set()
        await task


@pytest.mark.anyio
async def test_replies_name_the_errors_and_statuses_of_that_request_only() -> None:
    sent = [{"id": "r1", "type": "error",
             "error": {"message": "Plan mode is unavailable because NLP classifier startup failed"}},
            {"id": "r1", "type": "status", "status": "complete"},
            {"id": "other", "type": "error", "error": {"message": "not this one"}}]
    assert replies_for(sent, "r1") == ("error 'Plan mode is unavailable because NLP classifier "
                                       "startup failed', status complete")
    assert replies_for(sent, "r2") == "nothing"
    assert explain("x", sent=sent, request_id="r2").startswith(
        "timed out waiting for x; replies: nothing; pending: ")


@pytest.mark.anyio
async def test_the_pending_list_is_capped_and_says_how_many_more() -> None:
    gate = asyncio.Event()

    async def idle() -> None:
        await gate.wait()

    tasks = [asyncio.create_task(idle()) for _ in range(15)]
    await asyncio.sleep(0)
    try:
        everything = stuck_tasks(limit=1000)  # ours plus the test runner's own tasks
        total = everything.count(" @ ")
        assert everything.count("idle @ ") == 15 and total >= 15
        shown, _, more = stuck_tasks(limit=12).partition("; +")
        assert len(shown.split("; ")) == 12 and more == f"{total - 12} more"
    finally:
        gate.set()
        await asyncio.gather(*tasks)


def test_outside_a_loop_it_says_so() -> None:
    assert stuck_tasks() == "no event loop"
