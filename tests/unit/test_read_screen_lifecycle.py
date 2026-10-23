"""Read-screen RPC lifecycle tests use fixture replies, never a live screen."""

import asyncio
from types import SimpleNamespace

import pytest

from agent_host.adapters.tools.read_screen import handler


def context(stage, behavior):
    pending, observed = {}, []
    entered = asyncio.Event()

    async def at(name):
        observed.append(name)
        future = pending["fixture"][1]
        if name == stage:
            entered.set()
            if behavior == "error":
                raise ConnectionError("fixture disconnect")
            await asyncio.Event().wait()
        if name == "capture" and stage == "reply":
            entered.set()
        elif name == "capture":
            future.set_result({"ocr_text": "Fixture text", "width": 10, "height": 10})

    ctx = SimpleNamespace(
        client_address="fixture-client",
        request_id="fixture",
        pending_screen_captures=pending,
        client_capabilities=lambda _: {"screen_capture"},
        send_status=lambda _: at("status"),
        send_capture_request=lambda _: at("capture"),
        resolved_user_prompt="fixture",
        read_screen_ocr_max_chars=1000,
        read_screen_ocr_max_lines=50,
    )
    return ctx, entered, observed


@pytest.mark.asyncio
@pytest.mark.parametrize("stage", ["status", "capture", "reply"])
async def test_cancellation_cleans_registration_and_future_at_every_await(stage):
    ctx, entered, _ = context(stage, "block")
    task = asyncio.create_task(handler.handle(ctx, {}))
    await asyncio.wait_for(entered.wait(), 1)
    future = ctx.pending_screen_captures["fixture"][1]
    task.cancel()
    with pytest.raises(asyncio.CancelledError):
        await task
    assert ctx.pending_screen_captures == {}
    assert future.cancelled()


@pytest.mark.asyncio
@pytest.mark.parametrize("stage", ["status", "capture"])
async def test_send_failure_cleans_registration(stage):
    ctx, _, _ = context(stage, "error")
    with pytest.raises(ConnectionError, match="fixture disconnect"):
        await handler.handle(ctx, {})
    assert ctx.pending_screen_captures == {}


@pytest.mark.asyncio
@pytest.mark.parametrize("stage", ["status", "capture", "reply"])
async def test_deadline_includes_sending_and_waiting(stage, monkeypatch):
    monkeypatch.setattr(handler, "_SCREEN_CAPTURE_TIMEOUT_SECONDS", 0.02, raising=False)
    ctx, _, _ = context(stage, "block")
    result, image = await asyncio.wait_for(handler.handle(ctx, {}), 0.3)
    assert result["ok"] is False and "timed out" in result["output"].lower()
    assert image is None
    assert ctx.pending_screen_captures == {}


@pytest.mark.asyncio
async def test_success_preserves_reply_and_cleans_registration():
    ctx, _, observed = context("none", "none")
    result, image = await handler.handle(ctx, {})
    assert result["ok"] is True and "Fixture text" in result["output"]
    assert image is None and observed == ["status", "capture"]
    assert ctx.pending_screen_captures == {}


@pytest.mark.asyncio
async def test_cleanup_does_not_remove_a_replacement_registration():
    ctx, _, _ = context("none", "none")
    replacement = ("other-client", asyncio.get_running_loop().create_future())
    original = None

    async def replace(_):
        nonlocal original
        original = ctx.pending_screen_captures["fixture"][1]
        ctx.pending_screen_captures["fixture"] = replacement
        raise ConnectionError("fixture replacement")

    ctx.send_status = replace
    try:
        with pytest.raises(ConnectionError):
            await handler.handle(ctx, {})
        assert ctx.pending_screen_captures["fixture"] is replacement
        assert original.cancelled()
    finally:
        replacement[1].cancel()
