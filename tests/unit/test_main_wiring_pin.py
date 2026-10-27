"""main.py's wiring, pinned, so moving it into composition.py helpers changes nothing.

The real run_server runs on a recording IPC server: every RPC method in registration order
(repeats kept), every advertised feature in order, the disconnect handler, the version reply's
feature list and the startup order (the Plan Mode warm-up first, then the mission, usage and
Inbox stores, then the socket). The golden lists were captured from main.py before the wiring
moved; a change to any of them is a behaviour change, not a refactor.
"""

from __future__ import annotations

import asyncio
import base64
from pathlib import Path
from typing import Any

import pytest

from agent_host import main as main_module
from agent_host.config import Config
from agent_host.ipc.protocol import IncomingRequest
from tests.unit.test_computer_use_task_approval import (
    _Client,
    _ComputerUseCallingClient,
    _ReloadManager,
    _Streamer,
)
from tests.unit.wiring_golden import (
    GOLDEN_FEATURES,
    GOLDEN_METHODS,
    GOLDEN_STARTUP,
    GOLDEN_VERSION_FEATURES,
)


@pytest.fixture
def anyio_backend() -> str:
    return "asyncio"


class _RecordingServer:
    latest: _RecordingServer | None = None
    events: list[str] = []

    def __init__(self, host: str = "127.0.0.1", port: int = 8765, **_kw: object) -> None:
        self.host, self.port = host, port
        self.endpoint_url = f"ws://{host}:{port}"
        self.handlers: dict[str, Any] = {}
        self.order: list[str] = []
        self.features: list[str] = []
        self.disconnect_handlers = 0
        self._stop = asyncio.Event()
        type(self).latest = self

    def register_handler(self, method: str, handler: Any) -> None:
        self.order.append(method)
        self.handlers[method] = handler

    def advertise_feature(self, name: str) -> None:
        self.features.append(name)

    def set_disconnect_handler(self, _handler: Any) -> None:
        self.disconnect_handlers += 1

    def create_streaming_handler(self, _client: Any, _request_id: str) -> _Streamer:
        return _Streamer()

    async def start(self) -> None:
        type(self).events.append("server.start")

    async def serve_forever(self) -> None:
        await self._stop.wait()

    async def stop(self) -> None:
        return None

    async def broadcast(self, _data: bytes) -> None:
        return None


async def wiring(monkeypatch: pytest.MonkeyPatch, tmp_path: Path) -> dict[str, Any]:
    """Run the real run_server on the recording server; return what it wired."""
    import agent_host.ipc.hot_reload as hot_reload_module
    import agent_host.ipc.server as server_module
    from agent_host.composition import MissionServices, UsageServices
    from agent_host.core.background.service import BackgroundService
    from agent_host.core.handlers.infrastructure import InfrastructureHandlers

    monkeypatch.setenv("AI_AGENT_MEMORY_MASTER_KEY_B64",
                       base64.b64encode(b"w" * 32).decode("ascii"))
    monkeypatch.setattr(main_module, "GeminiClient", _ComputerUseCallingClient)
    monkeypatch.setattr(main_module, "_preload_plan_mode_nlp_classifier", lambda _log: "stub")
    monkeypatch.setattr(server_module, "IPCServer", _RecordingServer)
    monkeypatch.setattr(hot_reload_module, "init_reload_manager", lambda **_k: _ReloadManager())
    events = _RecordingServer.events = []

    def recorded(cls: type, name: str, label: str) -> None:
        original = getattr(cls, name)
        if asyncio.iscoroutinefunction(original):
            async def wrapper(self, *args, **kwargs):  # type: ignore[no-untyped-def]
                events.append(label)
                return await original(self, *args, **kwargs)
        else:
            def wrapper(self, *args, **kwargs):  # type: ignore[no-untyped-def]
                events.append(label)
                return original(self, *args, **kwargs)
        monkeypatch.setattr(cls, name, wrapper)

    recorded(InfrastructureHandlers, "set_nlp_preload_task", "plan_mode_warm_up")
    recorded(MissionServices, "start", "mission.start")
    recorded(UsageServices, "start", "usage.start")
    recorded(BackgroundService, "start", "inbox.start")
    config = Config(gemini_api_key="test-key",
                    schemas_dir=Path(__file__).resolve().parents[2] / "schemas",
                    audit_log_path=tmp_path / "audit" / "audit.log",
                    memory_root=tmp_path / "memory", allowed_roots=[tmp_path])
    run_task = asyncio.create_task(
        main_module.run_server(config=config, host="127.0.0.1", port=8765, verbose=False))
    deadline = asyncio.get_running_loop().time() + 30
    while "server.start" not in events:
        assert not run_task.done(), run_task.result()
        assert asyncio.get_running_loop().time() < deadline, "run_server never started"
        await asyncio.sleep(0.01)
    server = _RecordingServer.latest
    assert server is not None
    client = _Client()
    try:
        await server.handlers["version"](
            IncomingRequest(id="req-version", method="version", params={}), client)
        version = client.sent[-1]
    finally:
        server._stop.set()
        assert await asyncio.wait_for(run_task, timeout=10) == main_module.EXIT_SUCCESS
    assert version["system"]["event"] == "version", version
    return {"methods": server.order, "features": server.features,
            "disconnect_handlers": server.disconnect_handlers,
            "version_features": version["system"]["features"], "startup": list(events)}


@pytest.mark.anyio
async def test_every_rpc_method_is_registered_in_the_same_order(monkeypatch, tmp_path) -> None:
    wired = await wiring(monkeypatch, tmp_path)
    assert wired["methods"] == GOLDEN_METHODS


@pytest.mark.anyio
async def test_the_advertised_features_and_version_reply_are_unchanged(
        monkeypatch, tmp_path) -> None:
    wired = await wiring(monkeypatch, tmp_path)
    assert wired["features"] == GOLDEN_FEATURES
    assert wired["version_features"] == GOLDEN_VERSION_FEATURES
    assert wired["disconnect_handlers"] == 2  # register_shell wraps the first one


@pytest.mark.anyio
async def test_the_startup_order_is_unchanged(monkeypatch, tmp_path) -> None:
    wired = await wiring(monkeypatch, tmp_path)
    assert wired["startup"] == GOLDEN_STARTUP
