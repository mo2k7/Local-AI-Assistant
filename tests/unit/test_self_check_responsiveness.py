"""Periodic consistency checks may contend with a durable write off the loop."""

import asyncio
import threading
from types import SimpleNamespace

import pytest

from agent_host.core.reliability import RuntimeSelfCheck


@pytest.mark.asyncio
async def test_self_check_keeps_loop_available_while_outbox_waits():
    entered, release = threading.Event(), threading.Event()
    loop_thread = threading.get_ident()

    def pending(**_):
        assert threading.get_ident() != loop_thread
        entered.set()
        release.wait(2)
        return []

    check = RuntimeSelfCheck(
        lifecycle=None,
        outbox=SimpleNamespace(pending_critical=pending),
        active_store=SimpleNamespace(list_active=lambda: []),
        circuit_breaker=SimpleNamespace(snapshot=lambda: {}),
    )
    task = asyncio.create_task(check.run_once_async())
    try:
        async with asyncio.timeout(0.5):
            while not entered.is_set():
                await asyncio.sleep(0.001)
        assert not task.done()
        # A control/heartbeat coroutine can run while the same journal lock
        # acquisition remains blocked in the check's synchronous dependency.
        assert await asyncio.wait_for(asyncio.sleep(0, result="responsive"), 0.1) == "responsive"
        release.set()
        assert (await task)["ok"]
    finally:
        release.set()
        await asyncio.gather(task, return_exceptions=True)
