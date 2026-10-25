"""Optional flags stay additive and distinct from model tools."""

import pytest

from agent_host.core.services.ipc_bridge import IPCBridge
from agent_host.ipc.server import IPCServer
from tests.unit.test_ipc_bridge_events import Server


def test_advertise_feature_adds_flag():
    server = IPCServer()
    baseline = set(server._auth_feature_list())
    server.advertise_feature("system.x_events")
    server.advertise_feature("system.x_events")
    assert server._auth_feature_list() == sorted(baseline | {"system.x_events"})


@pytest.mark.parametrize("name", ["", "simple", "Bad.name", "bad.name1", "a..b", "a.b\n", 1, None])
def test_advertise_feature_rejects_invalid_names(name):
    server = IPCServer()
    before = server._auth_feature_list()
    with pytest.raises(ValueError):
        server.advertise_feature(name)
    assert server._auth_feature_list() == before


@pytest.mark.asyncio
async def test_owner_auth_is_a_broadcast_domain():
    bridge = IPCBridge(server=Server(), active_tasks={}, cancelled_requests=set())
    assert await bridge.broadcast_lifecycle("owner_auth", "changed", {}) == 1
