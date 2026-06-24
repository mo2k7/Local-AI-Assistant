# tests/unit/test_computer_use_backend_registry.py
import asyncio

from agent_host.computer_use.backend_os_client import PendingRegistry


def test_new_then_resolve():
    async def go():
        reg = PendingRegistry()
        rid, fut = reg.new()
        assert reg.resolve(rid, {"ok": True}) is True
        return await fut

    assert asyncio.run(go()) == {"ok": True}


def test_resolve_unknown_is_false():
    assert PendingRegistry().resolve("nope", {}) is False
