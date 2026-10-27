"""Parallel chats and runs stream at once: the model lane follows the concurrency governor."""
import asyncio
import threading

import pytest

from agent_host.core.services.runtime_services import MODEL_LANE_CAPACITY, RuntimeServices
from agent_host.core.tool_scheduler import GovernorConfig


def _runtime() -> RuntimeServices:
    return RuntimeServices(ipc_bridge=None, memory_manager=None, db_timeout_seconds=1,
                           active_prompt_tasks={}, cancelled_prompt_requests=set(),
                           client_prompt_index={}, device_registry={},
                           pending_tool_confirmations={}, pending_screen_captures={})


def test_model_lane_holds_everything_the_governor_can_admit():
    config = GovernorConfig()
    assert MODEL_LANE_CAPACITY >= config.ceiling + config.owner_reserve


@pytest.mark.asyncio
async def test_eight_streaming_generations_run_at_the_same_time():
    """Eight chats/runs streaming: every generation is in flight at once, none queued
    behind two others (a queued call would burn its own model timeout while it waits)."""
    runtime = _runtime()
    streams = 8
    barrier = threading.Barrier(streams, timeout=2)

    def stream() -> str:
        barrier.wait()  # raises BrokenBarrierError unless all 8 run concurrently
        return "done"

    async def run() -> str:
        return await runtime.run_blocking_with_timeout(
            label="model.generate_content", timeout_seconds=5, func=stream,
            request_id="r", method="prompt")

    try:
        results = await asyncio.wait_for(asyncio.gather(*(run() for _ in range(streams))), 5)
        assert results == ["done"] * streams
    finally:
        barrier.abort()
        runtime.close_workers()
