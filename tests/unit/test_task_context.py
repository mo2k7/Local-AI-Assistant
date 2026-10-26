import asyncio

import pytest

from agent_host.contracts.types.task_context import (
    TaskContext, bind_task, current_task, is_task_id, new_task_id, reset_task,
)


def test_new_task_id_shape():
    first = new_task_id()
    assert is_task_id(first) and first != new_task_id()
    assert not is_task_id('../task-abc')


@pytest.mark.asyncio
async def test_context_propagates_to_to_thread():
    context = TaskContext(new_task_id(), 'request', 'session', 'prompt', 0)
    token = bind_task(context)
    try:
        assert await asyncio.to_thread(current_task) is context
    finally:
        reset_task(token)
    assert current_task() is None
