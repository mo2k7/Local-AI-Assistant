"""Teacher note persistence must leave the async request loop responsive."""

import asyncio
import threading
from types import SimpleNamespace

import pytest

from agent_host.adapters.modes.teacher.handler import TeacherModeHandler


def teacher(create, status=None):
    messages = []

    async def send(message):
        messages.append(message)

    return TeacherModeHandler(
        memory_manager=SimpleNamespace(create_note=create),
        send_status=status or send,
        session_id="fixture-session",
    ), messages


@pytest.mark.asyncio
async def test_persistence_runs_off_loop_and_keeps_the_request_responsive():
    loop = asyncio.get_running_loop()
    main_thread = threading.get_ident()
    entered, release = asyncio.Event(), threading.Event()
    writers = []

    def create(**_):
        writers.append(threading.get_ident())
        loop.call_soon_threadsafe(entered.set)
        # Avoid wedging the RED run; the thread assertion still fails on-loop.
        if threading.get_ident() != main_thread:
            assert release.wait(3)
        return {"note_id": "fixture-note"}

    handler, messages = teacher(create)
    task = asyncio.create_task(handler.post_generation_hook("Fixture lesson"))
    try:
        await asyncio.wait_for(entered.wait(), 1)
        assert writers == [writers[0]] and writers[0] != main_thread
        assert not task.done()
        # This yield must remain possible while storage is deliberately blocked.
        await asyncio.sleep(0)
    finally:
        release.set()
        await task
    assert handler._note_captured is True
    assert any("saved" in message for message in messages)


@pytest.mark.asyncio
async def test_falsey_persistence_result_does_not_claim_capture():
    results = iter([None, {"note_id": "fixture-note"}])
    handler, messages = teacher(lambda **_: next(results))
    await handler.post_generation_hook("Fixture lesson")
    assert handler._note_captured is False
    assert any("failed" in message for message in messages)
    await handler.post_generation_hook("Fixture lesson")
    assert handler._note_captured is True


@pytest.mark.asyncio
async def test_status_delivery_failure_after_save_does_not_duplicate_note():
    writes = []

    def create(**kwargs):
        writes.append(kwargs)
        return {"note_id": "fixture-note"}

    async def status(message):
        if "saved" in message:
            raise ConnectionError("fixture status disconnect")

    handler, _ = teacher(create, status)
    with pytest.raises(ConnectionError, match="fixture status disconnect"):
        await handler.post_generation_hook("Fixture lesson")
    await handler.post_generation_hook("Fixture lesson")
    assert len(writes) == 1
    assert handler._note_captured is True


@pytest.mark.asyncio
async def test_storage_failure_remains_visible_and_retryable():
    writes = []

    def create(**_):
        writes.append(1)
        if len(writes) == 1:
            raise RuntimeError("fixture storage failure")
        return {"note_id": "fixture-note"}

    handler, messages = teacher(create)
    await handler.post_generation_hook("Fixture lesson")
    assert not handler._note_captured
    assert any("failed" in message for message in messages)
    await handler.post_generation_hook("Fixture lesson")
    assert handler._note_captured and len(writes) == 2


@pytest.mark.asyncio
async def test_cancellation_propagates_while_storage_is_running():
    loop = asyncio.get_running_loop()
    main_thread = threading.get_ident()
    entered, finished = asyncio.Event(), asyncio.Event()
    release = threading.Event()
    writes = []

    def create(**_):
        loop.call_soon_threadsafe(entered.set)
        if threading.get_ident() != main_thread:
            assert release.wait(3)
        writes.append("persisted")
        loop.call_soon_threadsafe(finished.set)
        return {"note_id": "fixture-note"}

    handler, messages = teacher(create)
    task = asyncio.create_task(handler.post_generation_hook("Fixture lesson"))
    try:
        await asyncio.wait_for(entered.wait(), 1)
        task.cancel()
        with pytest.raises(asyncio.CancelledError):
            await task
        assert not any("saved" in message for message in messages)
    finally:
        release.set()
        await asyncio.wait_for(finished.wait(), 1)
    # Cancellation does not pretend to undo synchronous work already started.
    assert writes == ["persisted"]
