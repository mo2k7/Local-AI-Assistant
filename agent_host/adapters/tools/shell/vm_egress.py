"""Guarded network for the agent's VM (agent environment, Phase C).

The VM has no network device. A lane reaches the internet only through this proxy: its
HTTP(S)_PROXY points at a loopback port inside the guest that agentd tunnels over vsock to
the app, which relays it here. The proxy is the host-scoped egress proxy (token auth, DNS
over HTTPS, every address vetted, numeric dial, budgets) with a policy in place of a fixed
host list:

- read-only package and source mirrors (``FREE_HOSTS``) are free in every mode;
- registries and forges that accept uploads (``REGISTRY_HOSTS``) and any other host ask
  the owner once per task in Read Only and Edit (CONNECT is opaque TLS, so "uploads ask"
  is enforced per host: open decision O1, recommended option);
- Full Access allows any public host;
- private, loopback, link-local and metadata addresses are refused in every mode.
"""

from __future__ import annotations

import asyncio
import ipaddress
import socket
from collections import OrderedDict
from collections.abc import Awaitable, Callable
from urllib.parse import urlsplit

from agent_host.adapters.tools.browse_web.security import (
    URLSecurityViolation,
    _validate_url_structure,
)
from agent_host.adapters.tools.browse_web.ssrf_proxy import (
    Connector, Resolver, SSRFProxy, connect_ip, resolve_doh,
)
from agent_host.adapters.tools.shell.egress_proxy import ProxyHandle, _ScopedProxy, normalise_host
from agent_host.contracts.types.agent_environment import AccessMode

#: Read-only mirrors: free in every mode (they don't accept uploads).
FREE_HOSTS = frozenset({
    "files.pythonhosted.org", "static.crates.io", "index.crates.io", "proxy.golang.org",
    "sum.golang.org", "dl-cdn.alpinelinux.org", "codeload.github.com",
    "objects.githubusercontent.com", "raw.githubusercontent.com",
})
#: Package registries and forges that also accept writes (publish, push) with someone's
#: token: asked once per task outside Full Access, so an injected command can't publish
#: the owner's data under an attacker's account unnoticed.
REGISTRY_HOSTS = frozenset({"pypi.org", "registry.npmjs.org", "crates.io", "github.com"})


class TaskHostMemory:
    """Hosts the owner allowed or refused, per task (bounded: oldest tasks forgotten)."""

    def __init__(self, *, max_tasks: int = 64) -> None:
        self._tasks: OrderedDict[str, tuple[set[str], set[str]]] = OrderedDict()
        self._max = max_tasks

    def _entry(self, task_id: str) -> tuple[set[str], set[str]]:
        entry = self._tasks.setdefault(task_id, (set(), set()))
        self._tasks.move_to_end(task_id)
        while len(self._tasks) > self._max:
            self._tasks.popitem(last=False)
        return entry

    def approved(self, task_id: str) -> set[str]:
        return self._entry(task_id)[0]

    def denied(self, task_id: str) -> set[str]:
        return self._entry(task_id)[1]


class VmEgressPolicy:
    def __init__(self, *, mode: AccessMode | None, approve: Callable[[str], Awaitable[bool]],
                 memory: TaskHostMemory, task_id: str,
                 free_hosts: frozenset[str] = FREE_HOSTS) -> None:
        self.mode = mode
        self._approve = approve
        self._memory = memory
        self._task = task_id
        self._free = free_hosts
        self._lock = asyncio.Lock()  # one card per host, even with parallel connections

    async def allow(self, host: str) -> bool:
        if host in self._free or self.mode == AccessMode.FULL:
            return True
        approved, denied = self._memory.approved(self._task), self._memory.denied(self._task)
        if host in approved:
            return True
        if host in denied:
            return False
        async with self._lock:
            if host in approved or host in denied:
                return host in approved
            ok = await self._approve(host)
            (approved if ok else denied).add(host)
            return ok


class _VmProxy(_ScopedProxy):
    def __init__(self, policy: VmEgressPolicy, *, resolve: Resolver, connect: Connector) -> None:
        super().__init__(frozenset(), resolve=resolve, connect=connect)
        self.policy = policy

    async def check_url(self, url: str, *, policy: bool = True) -> tuple[str, int, list[str]]:
        _, host, _, _ = _validate_url_structure(url)
        try:
            ipaddress.ip_address(host.strip("[]"))
        except ValueError:
            pass
        else:  # never ask the owner about an address: a host policy for names only
            raise URLSecurityViolation("Only named hosts are reachable from the VM")
        try:
            name = normalise_host(host)
        except ValueError as exc:  # an odd spelling: never dialed directly
            raise URLSecurityViolation("Only named hosts are reachable from the VM") from exc
        if not await self.policy.allow(name):
            raise URLSecurityViolation("The owner didn't allow this site for this task")
        return await SSRFProxy.check_url(self, url, policy=policy)


class VmEgressProxy:
    """Factory; the injected resolver/connector are for local-origin tests only."""

    def __init__(self, *, resolve: Resolver = resolve_doh, connect: Connector = connect_ip) -> None:
        self.resolve = resolve
        self.connect = connect

    async def start(self, policy: VmEgressPolicy, *, run_id: str) -> ProxyHandle:
        proxy = _VmProxy(policy, resolve=self.resolve, connect=self.connect)
        await proxy.__aenter__()
        reservation: socket.socket | None = None
        try:
            reservation = socket.socket(socket.AF_INET6, socket.SOCK_STREAM)
            reservation.setsockopt(socket.IPPROTO_IPV6, socket.IPV6_V6ONLY, 1)
            reservation.bind(("::1", urlsplit(proxy.url).port))
            return ProxyHandle(proxy, run_id, reservation)
        except BaseException:
            if reservation is not None:
                reservation.close()
            await proxy.__aexit__(None, None, None)
            raise
