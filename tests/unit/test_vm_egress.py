"""Guarded network for the agent's VM (Phase C1): package hosts free, any other host asks
the owner once per task (Read Only / Edit), Full Access any public host, private/loopback/
metadata addresses never. Real loopback sockets with an injected resolver and dialer."""

from __future__ import annotations

import asyncio
import base64
from urllib.parse import urlsplit

import pytest

from agent_host.adapters.tools.shell.vm_egress import (
    FREE_HOSTS, REGISTRY_HOSTS, TaskHostMemory, VmEgressPolicy, VmEgressProxy,
)
from agent_host.contracts.types.agent_environment import AccessMode

PUBLIC = "93.184.215.14"


async def _request(handle, target: str, *, method: str = "GET") -> bytes:
    endpoint = urlsplit(handle.url)
    reader, writer = await asyncio.open_connection("127.0.0.1", endpoint.port)
    credential = base64.b64encode(f"{endpoint.username}:{endpoint.password}".encode()).decode()
    writer.write(f"{method} {target} HTTP/1.1\r\nHost: x\r\nProxy-Authorization: Basic "
                 f"{credential}\r\n\r\n".encode())
    await writer.drain()
    try:
        return await asyncio.wait_for(reader.read(), 3)
    finally:
        writer.close()
        await writer.wait_closed()


class World:
    def __init__(self, answers: dict[str, list[str]] | None = None) -> None:
        self.answers = answers or {}
        self.asked: list[str] = []
        self.dials: list[str] = []
        self.port = 0

    async def origin(self, reader, writer) -> None:
        await reader.readuntil(b"\r\n\r\n")
        writer.write(b"HTTP/1.1 200 OK\r\nContent-Length: 2\r\nConnection: close\r\n\r\nok")
        await writer.drain()
        writer.close()

    async def resolve(self, host: str, port: int) -> list[str]:
        return self.answers.get(host, [PUBLIC])

    async def connect(self, ip: str, port: int):
        self.dials.append(ip)
        return await asyncio.open_connection("127.0.0.1", self.port)

    def approver(self, answer: bool):
        async def approve(host: str) -> bool:
            self.asked.append(host)
            return answer
        return approve


async def _proxy(world: World, mode: AccessMode | None, memory: TaskHostMemory, task: str,
                 answer: bool = True):
    server = await asyncio.start_server(world.origin, "127.0.0.1", 0)
    world.port = server.sockets[0].getsockname()[1]
    policy = VmEgressPolicy(mode=mode, approve=world.approver(answer), memory=memory, task_id=task)
    handle = await VmEgressProxy(resolve=world.resolve, connect=world.connect).start(policy, run_id="r")
    return server, handle


@pytest.mark.asyncio
async def test_free_host_allowed_without_card() -> None:
    world, memory = World(), TaskHostMemory()
    server, handle = await _proxy(world, AccessMode.EDIT, memory, "t1")
    try:
        assert (await _request(handle, "http://files.pythonhosted.org/pkg.whl")).endswith(b"ok")
        assert world.asked == [] and world.dials == [PUBLIC]
        assert {"files.pythonhosted.org", "codeload.github.com", "dl-cdn.alpinelinux.org"} <= FREE_HOSTS
    finally:
        await handle.close()
        server.close()


@pytest.mark.asyncio
async def test_unknown_host_asks_once_per_task() -> None:
    world, memory = World(), TaskHostMemory()
    server, handle = await _proxy(world, AccessMode.EDIT, memory, "t1")
    try:
        await _request(handle, "http://api.example.com/upload")
        await _request(handle, "http://api.example.com/again")
        assert world.asked == ["api.example.com"]
    finally:
        await handle.close()
        server.close()
    server2, handle2 = await _proxy(world, AccessMode.EDIT, memory, "t2")
    try:
        await _request(handle2, "http://api.example.com/x")
        assert world.asked == ["api.example.com", "api.example.com"]  # a new task asks again
    finally:
        await handle2.close()
        server2.close()


@pytest.mark.asyncio
async def test_a_denied_host_is_not_asked_again_in_the_task() -> None:
    world, memory = World(), TaskHostMemory()
    server, handle = await _proxy(world, AccessMode.READ_ONLY, memory, "t1", answer=False)
    try:
        first = await _request(handle, "http://tracker.example.net/")
        await _request(handle, "http://tracker.example.net/")
        assert world.asked == ["tracker.example.net"] and world.dials == []
        assert not first.endswith(b"ok")
    finally:
        await handle.close()
        server.close()


@pytest.mark.asyncio
async def test_full_mode_allows_any_public_host() -> None:
    world, memory = World(), TaskHostMemory()
    server, handle = await _proxy(world, AccessMode.FULL, memory, "t1")
    try:
        assert (await _request(handle, "http://anything.example.org/")).endswith(b"ok")
        assert world.asked == []
    finally:
        await handle.close()
        server.close()


@pytest.mark.asyncio
@pytest.mark.parametrize("target,answers", [
    ("http://10.0.0.1/", {}),
    ("http://127.0.0.1:8080/", {}),
    ("http://169.254.169.254/latest/meta-data/", {}),
    ("http://[::1]/", {}),
    ("http://internal.example.com/", {"internal.example.com": ["10.1.2.3"]}),
    ("http://meta.example.com/", {"meta.example.com": ["169.254.169.254"]}),
    ("http://ula.example.com/", {"ula.example.com": ["fc00::1"]}),
])
async def test_guest_cannot_reach_private_ranges(target, answers) -> None:
    world, memory = World(answers), TaskHostMemory()
    server, handle = await _proxy(world, AccessMode.FULL, memory, "t1")
    try:
        response = await _request(handle, target)
        assert not response.endswith(b"ok") and world.dials == []
    finally:
        await handle.close()
        server.close()


@pytest.mark.asyncio
async def test_redirect_to_private_is_refused() -> None:
    # The client follows a redirect with a new request; each one is vetted on its own.
    world, memory = World({"files.pythonhosted.org": ["127.0.0.1"]}), TaskHostMemory()
    server, handle = await _proxy(world, AccessMode.EDIT, memory, "t1")
    try:
        response = await _request(handle, "http://files.pythonhosted.org/pkg.whl")
        assert not response.endswith(b"ok") and world.dials == []
    finally:
        await handle.close()
        server.close()


def test_memory_is_bounded() -> None:
    memory = TaskHostMemory(max_tasks=3)
    for index in range(10):
        memory.approved(f"t{index}").add("x")
    assert len(memory._tasks) == 3  # noqa: SLF001



@pytest.mark.asyncio
@pytest.mark.parametrize("host", sorted(REGISTRY_HOSTS))
async def test_hosts_that_accept_uploads_ask_outside_full(host) -> None:
    assert host not in FREE_HOSTS
    world, memory = World(), TaskHostMemory()
    server, handle = await _proxy(world, AccessMode.EDIT, memory, "t1")
    try:
        await _request(handle, f"http://{host}/")
        assert world.asked == [host]
    finally:
        await handle.close()
        server.close()



@pytest.mark.asyncio
@pytest.mark.parametrize("target", ["http://93.184.215.14/", "http://169.254.169.254/", "http://[2001:db8::1]/"])
async def test_addresses_are_refused_without_asking(target) -> None:
    world, memory = World(), TaskHostMemory()
    server, handle = await _proxy(world, AccessMode.EDIT, memory, "t1")
    try:
        response = await _request(handle, target)
        assert not response.endswith(b"ok") and world.asked == [] and world.dials == []
    finally:
        await handle.close()
        server.close()
