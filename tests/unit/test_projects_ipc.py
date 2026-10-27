"""Projects (Session 4): project.* over IPC, owner-only."""

from __future__ import annotations

import json

import pytest

from agent_host.adapters.storage.project_store import FileProjectStore
from agent_host.contracts.types.ipc_messages import BROADCAST_DOMAINS, IncomingRequest
from agent_host.core.use_cases.manage_projects import PROJECT_METHODS, ProjectUseCases

pytestmark = pytest.mark.asyncio


class _Client:
    def __init__(self, owner: bool = True) -> None:
        self.is_local_owner = owner
        self.sent: list[dict] = []

    async def send(self, data: bytes) -> None:
        self.sent.append(json.loads(data))


async def _direct(*, func, args=(), kwargs=None, **_ignored):
    return func(*args, **(kwargs or {}))


@pytest.fixture
def ipc(tmp_path):
    events: list[tuple[str, str, dict]] = []

    async def broadcast(domain, action, payload):
        events.append((domain, action, dict(payload)))
    store = FileProjectStore(tmp_path / "projects.json")
    return ProjectUseCases(store=store, run_blocking=_direct, timeout_seconds=5, broadcast=broadcast), events


async def _call(use_cases, method: str, client=None, **params) -> dict:
    client = client or _Client()
    await getattr(use_cases, "handle_" + method.split(".", 1)[1])(
        IncomingRequest(id="r", method=method, params=params), client)
    reply = client.sent[-1]
    if "error" in reply:
        return {"error": reply["error"]}
    result = reply["result"]
    return json.loads(result["content"] if isinstance(result, dict) else result)


async def test_the_full_project_lifecycle(ipc) -> None:
    use_cases, events = ipc
    created = await _call(use_cases, "project.create", project_id="ledger-app", name="Ledger App")
    assert created["project"]["name"] == "Ledger App" and created["project"]["instructions"] is None
    await _call(use_cases, "project.set_instructions", project_id="ledger-app", text="Be brief.")
    saved = await _call(use_cases, "project.set_instructions", project_id="ledger-app", text="Be brief. Cite.")
    assert saved["project"]["instructions"] == {"text": "Be brief. Cite.", "version": 2,
                                                "saved_ms": saved["project"]["instructions"]["saved_ms"]}
    history = await _call(use_cases, "project.instructions_history", project_id="ledger-app")
    assert [v["version"] for v in history["versions"]] == [2, 1]
    await _call(use_cases, "project.rename", project_id="ledger-app", name="Ledger")
    await _call(use_cases, "project.trash", project_id="ledger-app")
    assert (await _call(use_cases, "project.list"))["projects"] == []
    listed = await _call(use_cases, "project.list", include_trashed=True)
    assert [p["name"] for p in listed["projects"]] == ["Ledger"]
    await _call(use_cases, "project.restore", project_id="ledger-app")
    assert [p["project_id"] for p in (await _call(use_cases, "project.list"))["projects"]] == ["ledger-app"]
    assert {(d, a) for d, a, _ in events} == {("project", "changed")}
    assert all(set(payload) == {"project_id"} for _, _, payload in events)  # ids only


async def test_a_paired_device_is_refused(ipc) -> None:
    use_cases, _ = ipc
    for method in PROJECT_METHODS:
        reply = await _call(use_cases, method, client=_Client(owner=False), project_id="x", name="x", text="x")
        assert reply["error"]["data"]["reason"] == "owner_auth_required", method


async def test_bad_or_unknown_requests_fail_with_a_reason(ipc) -> None:
    use_cases, _ = ipc
    assert (await _call(use_cases, "project.create", project_id="general", name="x"))["error"]["data"]["reason"] == "invalid_params"
    assert (await _call(use_cases, "project.create", name="x"))["error"]["data"]["reason"] == "invalid_params"
    assert (await _call(use_cases, "project.rename", project_id="nope", name="x"))["error"]["data"]["reason"] == "not_found"
    assert (await _call(use_cases, "project.set_instructions", project_id="nope", text=7))["error"]["data"]["reason"] == "invalid_params"


async def test_the_project_domain_can_be_broadcast() -> None:
    assert "project" in BROADCAST_DOMAINS
