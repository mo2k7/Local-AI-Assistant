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
