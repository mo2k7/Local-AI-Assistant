"""Backend RPC handlers for the shell: acks, the Settings allow-list RPCs, lifecycle hooks."""

from __future__ import annotations

import asyncio
import json
from pathlib import Path
from types import SimpleNamespace
from typing import Any

import pytest

from agent_host.adapters.tools.shell.allow_store import ExactCommandAllowStore
from agent_host.adapters.tools.shell.ipc_handlers import ShellIPCHandlers
from agent_host.adapters.tools.shell.session_client import ShellSessionClient


class Conn:
    def __init__(self, address: str = "app-1") -> None:
        self.address = address
        self.sent: list[dict[str, Any]] = []

    async def send(self, data: bytes) -> None:
        self.sent.append(json.loads(data))


def req(rid: str, **params: Any) -> Any:
    return SimpleNamespace(id=rid, params=params)


def make(tmp_path: Path, store: bool = True):
    client = ShellSessionClient(home="/Users/me", base_path="/usr/bin",
                                allowed_roots=["/Users/me"])
    allow = ExactCommandAllowStore(tmp_path / "allow.bin", b"k" * 32) if store else None
    return client, allow, ShellIPCHandlers(client, allow)


@pytest.mark.asyncio
async def test_unknown_run_messages_are_acked_and_dropped(tmp_path):
    _, _, handlers = make(tmp_path)
    conn = Conn()
    for handler in (handlers.handle_output, handlers.handle_done, handlers.handle_app_stop,
                    handlers.handle_jobs):
        await handler(req("x", run_id="shell-nope", text="hi"), conn)
    assert [m["result"]["content"] for m in conn.sent] == ["ok"] * 4


@pytest.mark.asyncio
async def test_allow_list_and_remove(tmp_path):
    _, allow, handlers = make(tmp_path)
    assert allow is not None
    allow.add("git push")
    allow.add("npm install")
    conn = Conn()
    await handlers.handle_allow_list(req("l"), conn)
    assert json.loads(conn.sent[-1]["result"]["content"]) == {
        "commands": ["git push", "npm install"]}
    await handlers.handle_allow_remove(req("r", command="git push"), conn)
    assert json.loads(conn.sent[-1]["result"]["content"]) == {
        "removed": True, "commands": ["npm install"]}
    await handlers.handle_allow_remove(req("bad", command=7), conn)
    assert conn.sent[-1]["type"] == "error"


@pytest.mark.asyncio
async def test_allow_list_without_store_is_empty_and_remove_errors(tmp_path):
    _, _, handlers = make(tmp_path, store=False)
    conn = Conn()
    await handlers.handle_allow_list(req("l"), conn)
    assert json.loads(conn.sent[-1]["result"]["content"]) == {"commands": []}
    await handlers.handle_allow_remove(req("r", command="ls"), conn)
    assert conn.sent[-1]["type"] == "error"


@pytest.mark.asyncio
async def test_session_deleted_event_ends_the_shell(tmp_path):
    client, _, handlers = make(tmp_path)
    sent: list[tuple[str, dict[str, Any]]] = []

    async def control(action: str, payload: dict[str, Any]) -> bool:
        sent.append((action, payload))
        return True

    client.session("chat-9", "app-1").send_control = control
    handlers.on_session_deleted(SimpleNamespace(payload={"session_id": "chat-9"}))
    handlers.on_session_deleted(SimpleNamespace(payload={}))  # ignored
    for _ in range(50):
        if sent:
            break
        await asyncio.sleep(0.005)
    assert sent == [("end", {"session_id": "chat-9"})]


@pytest.mark.asyncio
async def test_disconnect_wrapper_forgets_then_calls_inner(tmp_path):
    client, _, handlers = make(tmp_path)
    client.session("chat-1", "app-1").cwd = "/Users/me/x"
    calls: list[str] = []

    async def inner(conn: Any) -> None:
        calls.append(conn.address)

    await handlers.wrap_disconnect(inner)(Conn("app-1"))
    assert calls == ["app-1"]
    assert client.session("chat-1", "app-1").cwd == "/Users/me"
    await handlers.wrap_disconnect(None)(Conn("app-2"))  # no inner handler is fine
