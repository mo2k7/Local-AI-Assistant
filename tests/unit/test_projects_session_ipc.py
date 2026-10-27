"""Projects (Session 4): chats are created in a project, moved in and out, and listed with it."""

from __future__ import annotations

import base64
import json
from types import SimpleNamespace

import pytest

from agent_host.contracts.types.ipc_messages import IncomingRequest
from agent_host.core.services.ipc_bridge import IPCBridge
from agent_host.core.use_cases.manage_session import SessionUseCases
from agent_host.memory.manager import MemoryManager

pytestmark = pytest.mark.asyncio


class _Client:
    def __init__(self, owner: bool = True) -> None:
        self.is_local_owner = owner
        self.sent: list[dict] = []

    async def send(self, data: bytes) -> None:
        self.sent.append(json.loads(data))

    @property
    def last(self) -> dict:
        return self.sent[-1]


async def _direct(*, func, args=(), kwargs=None, **_ignored):
    return func(*args, **(kwargs or {}))


@pytest.fixture
def setup(tmp_path, monkeypatch):
    monkeypatch.setenv("AI_AGENT_MEMORY_MASTER_KEY_B64", base64.b64encode(b"q" * 32).decode("ascii"))
    memory = MemoryManager(tmp_path / "memory")
    events: list[tuple[str, dict]] = []

    async def broadcast(*, action, session):
        events.append((action, session))

    bridge = SimpleNamespace(session_payload=IPCBridge.session_payload, broadcast_session_event=broadcast)
    use_case = SessionUseCases(memory_manager=memory, ipc_bridge=bridge, run_blocking=_direct, db_timeout_seconds=5)
    return memory, use_case, events


def _result(client: _Client) -> object:
    assert "error" not in client.last, client.last
    return json.loads(client.last["result"]["content"]) if isinstance(client.last.get("result"), dict) \
        else json.loads(client.last["result"])


def _request(method: str, **params) -> IncomingRequest:
    return IncomingRequest(id="r-1", method=method, params=params)


async def test_a_chat_is_created_in_a_project_and_lists_with_it(setup) -> None:
    memory, use_case, events = setup
    client = _Client()
    await use_case.handle_create(_request("session.create", title="Plan", project_id="ledger-app"), client)
    created = _result(client)
    assert created["project_id"] == "ledger-app"
    assert events[-1][0] == "created" and events[-1][1]["project_id"] == "ledger-app"
    await use_case.handle_create(_request("session.create", title="Groceries"), client)
    assert _result(client)["project_id"] is None
    await use_case.handle_list(_request("session.list"), client)
    listed = {row["title"]: row["project_id"] for row in _result(client)}
    assert listed == {"Plan": "ledger-app", "Groceries": None}


@pytest.mark.parametrize("bad", ["general", "../x", "", 7, "a b"])
async def test_an_invalid_project_is_refused_and_nothing_is_created(setup, bad) -> None:
    memory, use_case, _ = setup
    client = _Client()
    await use_case.handle_create(_request("session.create", title="x", project_id=bad), client)
    assert "error" in client.last
    assert memory.list_sessions() == []


async def test_a_chat_moves_into_and_out_of_a_project(setup) -> None:
    memory, use_case, events = setup
    session = memory.create_session(title="Draft")
    client = _Client()
    await use_case.handle_set_project(_request("session.set_project", session_id=session.session_id,
                                               project_id="thesis"), client)
    assert _result(client)["project_id"] == "thesis"
    assert memory.get_session(session.session_id).project_id == "thesis"
    assert events[-1][0] == "updated"
    await use_case.handle_set_project(_request("session.set_project", session_id=session.session_id,
                                               project_id=None), client)
    assert _result(client)["project_id"] is None


async def test_moving_needs_a_known_chat_and_a_valid_project(setup) -> None:
    memory, use_case, _ = setup
    session = memory.create_session(title="Draft")
    client = _Client()
    await use_case.handle_set_project(_request("session.set_project", session_id="nope", project_id="thesis"), client)
    assert "error" in client.last
    await use_case.handle_set_project(_request("session.set_project", session_id=session.session_id,
                                               project_id="Bad Id"), client)
    assert "error" in client.last
    await use_case.handle_set_project(_request("session.set_project", session_id=session.session_id), client)
    assert "error" in client.last
    assert memory.get_session(session.session_id).project_id is None


async def test_a_paired_device_cant_put_a_chat_in_a_project(setup) -> None:
    memory, use_case, _ = setup
    phone = _Client(owner=False)
    await use_case.handle_create(_request("session.create", title="x", project_id="ledger-app"), phone)
    assert phone.last["error"]["data"]["reason"] == "owner_auth_required"
    await use_case.handle_create(_request("session.create", title="Phone chat"), phone)
    created = _result(phone)
    assert created["project_id"] is None  # normal chats still work from a paired device
    await use_case.handle_set_project(_request("session.set_project", session_id=created["session_id"],
                                               project_id="ledger-app"), phone)
    assert phone.last["error"]["data"]["reason"] == "owner_auth_required"
    assert memory.get_session(created["session_id"]).project_id is None
