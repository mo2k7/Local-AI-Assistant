"""Preparation persistence failures settle the native turn and permit retry."""
import asyncio
from types import SimpleNamespace

import pytest

from agent_host.contracts.types.domain import MemoryMode
from agent_host.core.reliability import RequestLifecycleTracker
from agent_host.core.services.blocking_workers import WorkerCapacityError
from agent_host.core.services.ipc_bridge import IPCBridge
from agent_host.core.services.runtime_services import RuntimeServices
from tests.unit.test_cu_live_ipc import Model, make


@pytest.mark.asyncio
@pytest.mark.parametrize('failure', [WorkerCapacityError('capacity'), OSError('PRIVATE_STORE_PATH')])
async def test_registration_failure_emits_terminal_frames_and_retry_recovers(failure):
    infra, _, _, client = make(Model([]))
    processed = []
    class Lifecycle(RequestLifecycleTracker):
        def start(self, request_id, **kwargs):
            if request_id == 'bad':
                raise failure
            super().start(request_id, **kwargs)
    memory = SimpleNamespace(get_session=lambda _: SimpleNamespace(memory_mode=MemoryMode.ON))
    runtime = RuntimeServices(ipc_bridge=None, memory_manager=memory, db_timeout_seconds=1,
        active_prompt_tasks=infra._active_prompt_tasks,
        cancelled_prompt_requests=infra._cancelled_prompt_requests,
        client_prompt_index=infra._client_prompt_index, device_registry={},
        pending_tool_confirmations=infra._pending_tool_confirmations,
        pending_screen_captures=infra._pending_screen_captures, lifecycle=Lifecycle())
    infra._runtime = runtime
    infra._memory_manager = memory
    infra._ipc_bridge = IPCBridge(server=None, active_tasks=infra._active_prompt_tasks,
                                  cancelled_requests=infra._cancelled_prompt_requests)
    async def process(request, *args):
        processed.append(request.id)
    infra._orchestrator = SimpleNamespace(process_prompt=process)
    def request(ident):
        return SimpleNamespace(id=ident, method='prompt', params={
            'prompt': 'hello', 'session_id': 'session-control-test'})
    try:
        await infra.handle_prompt(request('bad'), client)
        await asyncio.gather(*tuple(infra._active_prompt_tasks.values()), return_exceptions=True)
        await asyncio.sleep(0)
        await runtime.wait_lifecycle_cleanup()
        messages = client.sent
        assert [m['type'] for m in messages] == ['error', 'status', 'status']
        assert messages[-1]['status'] == 'complete'
        assert 'PRIVATE_STORE_PATH' not in str(messages)
        assert not processed and not infra._active_prompt_tasks
        assert not infra._prompt_admissions
        await infra.handle_prompt(request('recovery'), client)
        await asyncio.gather(*tuple(infra._active_prompt_tasks.values()), return_exceptions=True)
        await asyncio.sleep(0)
        await runtime.wait_lifecycle_cleanup()
        assert processed == ['recovery']
        assert not infra._prompt_admissions
    finally:
        runtime.close_workers()
