# tests/unit/test_computer_use_backend_client.py
import asyncio

from agent_host.computer_use.backend_os_client import BackendOSActionClient, PendingRegistry
from agent_host.computer_use.types import Screenshot, ExecResult


def test_capture_round_trip():
    reg = PendingRegistry()
    sent = []

    async def sender(action, rid, payload):
        sent.append((action, payload))
        reg.resolve(rid, {"image_data": "img", "width_pt": 100, "height_pt": 50, "error": ""})

    c = BackendOSActionClient(sender, reg)
    shot = asyncio.run(c.capture())
    assert isinstance(shot, Screenshot) and shot.image_b64 == "img" and shot.width_pt == 100
    assert sent[0][0] == "capture"


def test_execute_round_trip():
    reg = PendingRegistry()

    async def sender(action, rid, payload):
        reg.resolve(rid, {"ok": True, "error": ""})

    c = BackendOSActionClient(sender, reg)
    r = asyncio.run(c.execute({"type": "click", "x": 1, "y": 2}))
    assert isinstance(r, ExecResult) and r.ok
