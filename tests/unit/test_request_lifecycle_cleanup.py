"""Regressions for terminal outcomes reported before async task cleanup."""
from types import SimpleNamespace
import asyncio

import pytest

from agent_host.core.reliability import ActiveRequestStore, RequestLifecycleTracker, RequestState
from agent_host.core.services.runtime_services import RuntimeServices


@pytest.mark.asyncio
@pytest.mark.parametrize('cancel_after_error', [False, True])
async def test_cleanup_preserves_reported_error(tmp_path, caplog, cancel_after_error):
    store = ActiveRequestStore(tmp_path / 'active.json')
    lifecycle = RequestLifecycleTracker(store)
    runtime = RuntimeServices(
        ipc_bridge=None, memory_manager=None, db_timeout_seconds=1, device_registry={},
        active_prompt_tasks={}, cancelled_prompt_requests=set(),
        pending_tool_confirmations={}, pending_screen_captures={},
        client_prompt_index={}, lifecycle=lifecycle,
    )
    ready = asyncio.Event()

    async def prompt():
        await ready.wait()
        lifecycle.transition('request', RequestState.ERROR)
        if cancel_after_error:
            raise asyncio.CancelledError

    task = asyncio.create_task(prompt())
    runtime.track_prompt_task('request', SimpleNamespace(address='test'), task)
    await runtime.wait_prompt_registration("request")
    ready.set()
    await asyncio.gather(task, return_exceptions=True)
    await asyncio.sleep(0)
    await runtime.wait_lifecycle_cleanup()
    assert 'Failed to finish prompt request lifecycle' not in caplog.text
    assert lifecycle.state('request') is None
    assert store.list_active() == []


def runtime_without_lifecycle():
    return RuntimeServices(
        ipc_bridge=None, memory_manager=None, db_timeout_seconds=1, device_registry={},
        active_prompt_tasks={}, cancelled_prompt_requests=set(),
        pending_tool_confirmations={}, pending_screen_captures={}, client_prompt_index={},
    )


@pytest.mark.asyncio
async def test_cleanup_barrier_retires_done_tail_and_allows_heartbeat():
    runtime = runtime_without_lifecycle()
    async def finished():
        pass
    tail = asyncio.create_task(finished())
    await tail
    runtime._lifecycle_tails['request'] = tail
    heartbeat = asyncio.Event()
    asyncio.get_running_loop().call_soon(heartbeat.set)
    try:
        await asyncio.wait_for(runtime.wait_lifecycle_cleanup(), .05)
        await asyncio.wait_for(heartbeat.wait(), .05)
        assert not runtime._lifecycle_tails
    finally:
        runtime.close_workers()


@pytest.mark.asyncio
async def test_cleanup_barrier_preserves_replaced_tail_and_waits_for_it():
    runtime = runtime_without_lifecycle()
    release = asyncio.Event()
    async def finished():
        pass
    old = asyncio.create_task(finished())
    await old
    replacement = asyncio.create_task(release.wait())
    runtime._lifecycle_tails['request'] = old
    asyncio.get_running_loop().call_soon(runtime._lifecycle_tails.__setitem__,
                                        'request', replacement)
    barrier = asyncio.create_task(runtime.wait_lifecycle_cleanup())
    try:
        await asyncio.sleep(.01)
        assert runtime._lifecycle_tails['request'] is replacement
        assert not barrier.done()
        release.set()
        await asyncio.wait_for(barrier, .05)
        assert not runtime._lifecycle_tails
    finally:
        release.set()
        await asyncio.gather(barrier, replacement, return_exceptions=True)
        runtime.close_workers()


@pytest.mark.asyncio
async def test_cancelling_cleanup_waiter_does_not_cancel_owned_persistence():
    runtime = runtime_without_lifecycle()
    release = asyncio.Event()
    persistence = asyncio.create_task(release.wait())
    runtime._lifecycle_tails['request'] = persistence
    barrier = asyncio.create_task(runtime.wait_lifecycle_cleanup())
    try:
        await asyncio.sleep(0)
        barrier.cancel()
        with pytest.raises(asyncio.CancelledError):
            await barrier
        assert not persistence.cancelled()
        release.set()
        await asyncio.wait_for(runtime.wait_lifecycle_cleanup(), .05)
        assert not runtime._lifecycle_tails
    finally:
        release.set()
        await asyncio.gather(persistence, return_exceptions=True)
        runtime.close_workers()
