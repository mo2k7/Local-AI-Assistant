"""Request ownership must survive intentional delegation, never stale work."""

import asyncio
from types import SimpleNamespace

import pytest

from agent_host.core.services.ipc_bridge import IPCBridge


class Client:
    address = "owner-client"

    def __init__(self) -> None:
        self.sent: list[bytes] = []
        self.closed = False
        self.writer = SimpleNamespace(is_closing=lambda: self.closed)

    async def send(self, payload: bytes) -> None:
        self.sent.append(payload)


@pytest.mark.asyncio
async def test_only_explicitly_bound_sender_can_send_from_child_task() -> None:
    owner = asyncio.current_task()
    assert owner is not None
    client = Client()
    bridge = IPCBridge(server=None, active_tasks={"request": owner}, cancelled_requests=set())
    sender = bridge.bind_request_sender(
        client=client, request_id="request", require_in_flight=True,
    )

    assert await bridge.send_request_message(
        client=client, request_id="request", payload=b"owner", require_in_flight=True,
    )
    assert not await asyncio.create_task(bridge.send_request_message(
        client=client, request_id="request", payload=b"unbound", require_in_flight=True,
    ))
    assert await asyncio.create_task(sender(b"delegated"))
    assert client.sent == [b"owner", b"delegated"]


@pytest.mark.asyncio
async def test_non_owner_cannot_bind_a_sender_for_another_request() -> None:
    owner = asyncio.current_task()
    assert owner is not None
    client = Client()
    bridge = IPCBridge(server=None, active_tasks={"request": owner}, cancelled_requests=set())

    async def bind_from_other_task():
        return bridge.bind_request_sender(
            client=client, request_id="request", require_in_flight=True,
        )

    sender = await asyncio.create_task(bind_from_other_task())
    assert not await sender(b"not authorized even when invoked by the owner")
    assert client.sent == []


@pytest.mark.asyncio
@pytest.mark.parametrize("revocation", ["cancelled", "removed", "replaced", "disconnected"])
async def test_bound_sender_rechecks_request_and_connection_before_delivery(revocation: str) -> None:
    owner = asyncio.current_task()
    assert owner is not None
    active = {"request": owner}
    cancelled: set[str] = set()
    client = Client()
    bridge = IPCBridge(server=None, active_tasks=active, cancelled_requests=cancelled)
    sender = bridge.bind_request_sender(
        client=client, request_id="request", require_in_flight=True,
    )
    assert await asyncio.create_task(sender(b"before"))

    replacement = None
    if revocation == "cancelled":
        cancelled.add("request")
    elif revocation == "removed":
        active.clear()
    elif revocation == "replaced":
        replacement = asyncio.create_task(asyncio.Event().wait())
        active["request"] = replacement
    else:
        client.closed = True
    try:
        assert not await asyncio.create_task(sender(b"stale"))
        assert client.sent == [b"before"]
    finally:
        if replacement is not None:
            replacement.cancel()
            await asyncio.gather(replacement, return_exceptions=True)


@pytest.mark.asyncio
@pytest.mark.parametrize("cancel_owner", [False, True])
async def test_bound_sender_expires_when_owner_finishes_or_starts_cancelling(cancel_owner: bool):
    client = Client()
    active: dict[str, asyncio.Task] = {}
    bridge = IPCBridge(server=None, active_tasks=active, cancelled_requests=set())

    async def prompt():
        owner = asyncio.current_task()
        assert owner is not None
        active["request"] = owner
        sender = bridge.bind_request_sender(
            client=client, request_id="request", require_in_flight=True,
        )
        if cancel_owner:
            owner.cancel()
            # The owner is cancelling but has not observed cancellation or finished.
            assert not await sender(b"after cancel")
            await asyncio.sleep(0)
        return sender

    task = asyncio.create_task(prompt())
    if cancel_owner:
        with pytest.raises(asyncio.CancelledError):
            await task
    else:
        sender = await task
        assert not await sender(b"after completion")
    assert client.sent == []


@pytest.mark.asyncio
async def test_sender_bound_before_request_registration_never_becomes_authorized() -> None:
    client = Client()
    active: dict[str, asyncio.Task] = {}
    bridge = IPCBridge(server=None, active_tasks=active, cancelled_requests=set())
    sender = bridge.bind_request_sender(
        client=client, request_id="request", require_in_flight=True,
    )
    owner = asyncio.current_task()
    assert owner is not None
    active["request"] = owner
    assert not await sender(b"late registration")
    assert client.sent == []


@pytest.mark.asyncio
async def test_internal_rpc_sender_still_requires_a_connected_client() -> None:
    client = Client()
    bridge = IPCBridge(server=None, active_tasks={}, cancelled_requests=set())
    sender = bridge.bind_request_sender(
        client=client, request_id="rpc", require_in_flight=False,
    )
    assert await asyncio.create_task(sender(b"rpc"))
    client.closed = True
    assert not await sender(b"disconnected")
    assert client.sent == [b"rpc"]
