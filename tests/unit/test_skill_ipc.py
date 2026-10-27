"""skill.* IPC handlers over a real SkillService (temp folders, no network)."""

from __future__ import annotations

import base64
import io
import json
import zipfile
from pathlib import Path
from types import SimpleNamespace
from typing import Any

import pytest

from agent_host.adapters.skills.library import FileSkillLibrary
from agent_host.adapters.skills.state_store import JsonSkillStateStore
from agent_host.contracts.types.ipc_messages import BROADCAST_DOMAINS
from agent_host.core.skills.service import SkillService
from agent_host.core.use_cases.manage_skills import SkillUseCases


class _Clock:
    def wall_ms(self) -> int:
        return 7

    def monotonic_ms(self) -> int:
        return 7


class _Client:
    def __init__(self, address: str = "test-client", *, owner: bool = True) -> None:
        self.address = address
        self.is_local_owner = owner
        self.sent: list[dict[str, Any]] = []

    async def send(self, payload: bytes) -> None:
        self.sent.append(json.loads(payload))


async def _direct(*, func, args=(), kwargs=None, **_ignored):
    return func(*args, **(kwargs or {}))


class Env:
    def __init__(self, tmp_path: Path) -> None:
        self.home = tmp_path / "home"
        self.global_dir = self.home / ".aiagent" / "skills"
        self.project = tmp_path / "chem-lab"
        (self.project / ".aiagent" / "skills").mkdir(parents=True)
        library = FileSkillLibrary(self.global_dir, lambda: [self.project], cache_ttl_s=0,
                                   trash_dir=self.home / ".Trash")
        self.service = SkillService(library, JsonSkillStateStore(tmp_path / "s.json"),
                                    clock=_Clock())
        self.events: list[tuple[str, str, dict]] = []

        async def broadcast(domain: str, action: str, payload: dict) -> int:
            self.events.append((domain, action, payload))
            return len(self.events)

        self.uc = SkillUseCases(service=self.service, run_blocking=_direct, timeout_seconds=5,
                                broadcast=broadcast)
        self.client = _Client()

    async def call(self, method: str, client: _Client | None = None,
                   **params: Any) -> dict[str, Any]:
        client = client or self.client
        handler = getattr(self.uc, "handle_" + method.split(".", 1)[1])
        await handler(SimpleNamespace(id=f"r{len(client.sent)}", method=method,
                                      params=params), client)
        reply = client.sent[-1]
        if reply["type"] == "result":
            return {"ok": True, **json.loads(reply["result"]["content"])}
        return {"ok": False, "reason": reply["error"]["data"]["reason"],
                "message": reply["error"]["message"]}

    def project_skill(self, name: str, text: str = "Steps") -> Path:
        folder = self.project / ".aiagent" / "skills" / name
        folder.mkdir()
        (folder / "SKILL.md").write_text(
            f"---\nname: {name}\ndescription: Use for {name}.\n---\n{text}\n")
        return folder


@pytest.fixture
def env(tmp_path: Path) -> Env:
    return Env(tmp_path)


def _zip(name: str = "lab-report") -> str:
    buffer = io.BytesIO()
    with zipfile.ZipFile(buffer, "w") as archive:
        archive.writestr(f"{name}/SKILL.md",
                         f"---\nname: {name}\ndescription: Lab reports.\n---\nSteps\n")
    return base64.b64encode(buffer.getvalue()).decode()


def test_skill_and_inbox_domains_are_broadcastable() -> None:
    assert {"skill", "inbox"} <= BROADCAST_DOMAINS


@pytest.mark.asyncio
async def test_skill_ipc_list_set_enabled_get_decide(env: Env) -> None:
    env.project_skill("titrate")
    listed = await env.call("skill.list")
    [skill] = listed["skills"]
    assert skill["status"] == "needs_review" and skill["scope"] == "project"
    review = await env.call("skill.get", key=skill["key"])
    assert review["approvable"] and review["skill_md"].startswith("---")
    decided = await env.call("skill.decide", key=skill["key"],
                             content_hash=review["content_hash"], decision="approve")
    assert decided["skill"]["status"] == "enabled"
    toggled = await env.call("skill.set_enabled", key=skill["key"], enabled=False)
    assert toggled["skill"]["status"] == "disabled"
    scoped = await env.call("skill.set_enabled", key=skill["key"], enabled=True,
                            workspace_id="proj")
    assert scoped["skill"]["workspaces"] == {"proj": True}
    assert [e[:2] for e in env.events] == [("skill", "changed")] * 3
    assert env.events[-1][2] == {"keys": [skill["key"]]}


@pytest.mark.asyncio
async def test_skill_ipc_import_preview_confirm_export_remove(env: Env) -> None:
    preview = await env.call("skill.import_preview",
                             source={"kind": "zip", "data_base64": _zip()})
    assert preview["name"] == "lab-report" and not env.global_dir.exists()
    confirmed = await env.call("skill.import_confirm", staging_id=preview["staging_id"])
    key = confirmed["skill"]["key"]
    assert confirmed["skill"]["status"] == "enabled" and confirmed["skill"]["source"] == "zip"
    exported = await env.call("skill.export", key=key)
    assert exported["filename"] == "lab-report.zip"
    assert zipfile.ZipFile(io.BytesIO(base64.b64decode(exported["data_base64"]))).namelist() \
        == ["lab-report/SKILL.md"]
    removed = await env.call("skill.remove", key=key)
    assert removed == {"ok": True, "removed": True}
    assert (await env.call("skill.list"))["skills"] == []


@pytest.mark.asyncio
@pytest.mark.parametrize(("method", "params", "reason"), [
    ("skill.get", {"key": "global:nope"}, "not_found"),
    ("skill.get", {}, "invalid_params"),
    ("skill.set_enabled", {"key": "global:nope", "enabled": "yes"}, "invalid_params"),
    ("skill.set_enabled", {"key": "global:nope", "enabled": True}, "not_found"),
    ("skill.set_enabled", {"key": "x", "enabled": True, "workspace_id": "bad id"},
     "invalid_params"),
    ("skill.decide", {"key": "global:nope", "content_hash": "h", "decision": "maybe"},
     "invalid_params"),
    ("skill.import_preview", {"source": {"kind": "zip", "data_base64": "%%%"}},
     "invalid_params"),
    ("skill.import_preview", {"source": {"kind": "ftp", "url": "x"}}, "invalid_params"),
    ("skill.import_preview", {"source": {"kind": "zip",
                                         "data_base64": base64.b64encode(b"x").decode()}},
     "invalid_params"),
    ("skill.import_confirm", {"staging_id": "stage-nope"}, "expired"),
    ("skill.list", {"workspace_id": 3}, "invalid_params"),
])
async def test_skill_ipc_rejects_bad_params(env: Env, method: str, params: dict,
                                            reason: str) -> None:
    reply = await env.call(method, **params)
    assert reply["ok"] is False and reply["reason"] == reason


@pytest.mark.asyncio
async def test_decide_after_an_edit_is_a_version_conflict(env: Env) -> None:
    folder = env.project_skill("titrate")
    [skill] = (await env.call("skill.list"))["skills"]
    review = await env.call("skill.get", key=skill["key"])
    (folder / "SKILL.md").write_text("---\nname: titrate\ndescription: Changed.\n---\nX\n")
    reply = await env.call("skill.decide", key=skill["key"],
                           content_hash=review["content_hash"], decision="approve")
    assert reply["reason"] == "version_conflict"


@pytest.mark.asyncio
@pytest.mark.parametrize("method", [
    "skill.list", "skill.get", "skill.set_enabled", "skill.decide", "skill.import_preview",
    "skill.import_confirm", "skill.export", "skill.remove",
])
async def test_skill_ipc_requires_the_local_owner(env: Env, method: str) -> None:
    paired = _Client("paired-phone", owner=False)
    reply = await env.call(method, client=paired, key="global:x", enabled=True)
    assert reply["ok"] is False and reply["reason"] == "owner_auth_required"


@pytest.mark.asyncio
async def test_a_staging_id_confirms_only_from_its_own_connection(env: Env) -> None:
    preview = await env.call("skill.import_preview",
                             source={"kind": "zip", "data_base64": _zip()})
    other = _Client("other-window")
    reply = await env.call("skill.import_confirm", client=other,
                           staging_id=preview["staging_id"])
    assert reply["reason"] == "not_owner"
    assert (await env.call("skill.import_confirm", staging_id=preview["staging_id"]))["ok"]
