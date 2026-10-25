"""Device proxy tests use local coroutine fixtures, with no device connection."""

import asyncio
from types import SimpleNamespace

import pytest

from agent_host.ipc.device_tool_router import DeviceToolRouter


def proxy(stage, *, timeout=1):
    pending, observed = {}, []
    entered = asyncio.Event()

    async def send(_client, _request, _domain, _action, payload):
        key = payload["proxy_key"]
        observed.append((key, pending[key][1]))
        entered.set()
        if stage == "send":
            await asyncio.Event().wait()
        elif stage == "failure":
            raise ConnectionError("fixture send failure")
        elif stage == "future-error":
            pending[key][1].set_exception(RuntimeError("fixture reply failure"))
        elif stage == "success":
            router.resolve_proxy(key, {"ok": True, "output": "fixture result"})

    router = DeviceToolRouter(
        device_registry={},
        pending_proxies=pending,
        local_executor=None,
        send_lifecycle_event=send,
        proxy_timeout_seconds=timeout,
    )
    return router, entered, observed


def call(router):
    return router._proxy_to_device(SimpleNamespace(address="fixture"), "request", "files", {})


@pytest.mark.asyncio
@pytest.mark.parametrize("stage", ["send", "reply"])
async def test_cancellation_propagates_and_releases_proxy_at_every_await(stage):
    router, entered, observed = proxy(stage)
    task = asyncio.create_task(call(router))
    await asyncio.wait_for(entered.wait(), 1)
    task.cancel()
    with pytest.raises(asyncio.CancelledError):
        await task
    assert router.pending_proxies == {}
    assert observed[0][1].cancelled()


@pytest.mark.asyncio
@pytest.mark.parametrize("stage", ["send", "reply"])
async def test_one_deadline_covers_sending_and_waiting(stage):
    router, _, observed = proxy(stage, timeout=0.02)
    result = await asyncio.wait_for(call(router), 0.3)
    assert result["ok"] is False
    assert "timed out" in result["output"]["error"].lower()
    assert router.pending_proxies == {}
    assert observed[0][1].cancelled()
    assert router.resolve_proxy(observed[0][0], {"ok": True}) is False


@pytest.mark.asyncio
async def test_send_failure_disposes_the_unresolved_future():
    router, _, observed = proxy("failure")
    result = await call(router)
    assert result["ok"] is False
    assert router.pending_proxies == {}
    assert observed[0][1].cancelled()


@pytest.mark.asyncio
async def test_success_during_send_is_not_lost():
    router, _, observed = proxy("success")
    assert await call(router) == {"ok": True, "output": "fixture result"}
    assert router.pending_proxies == {}
    assert observed[0][1].done()
    assert not observed[0][1].cancelled()


@pytest.mark.asyncio
async def test_exception_in_pending_reply_releases_registration():
    router, _, observed = proxy("future-error")
    with pytest.raises(RuntimeError, match="fixture reply failure"):
        await call(router)
    assert router.pending_proxies == {}
    assert observed[0][1].done()


@pytest.mark.asyncio
async def test_device_failure_never_reexecutes_the_tool_locally():
    router, _, _ = proxy("failure")
    router.device_registry["fixture"] = {"platform": "ios", "supported_tools": ["files"]}

    def forbidden(*_):
        pytest.fail("A failed device operation must not execute on another machine")

    router.local_executor = SimpleNamespace(execute=forbidden)
    result = await router.execute(SimpleNamespace(address="fixture"), "request", "files", {})
    assert result["ok"] is False
    assert router.pending_proxies == {}
