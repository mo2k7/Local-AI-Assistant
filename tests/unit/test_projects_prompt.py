"""Projects (Session 4) end to end: a chat or run in a project gets its instructions in the
system prompt; a normal chat doesn't (the orchestrator's real `_project_block`)."""

from __future__ import annotations

import base64
from types import SimpleNamespace

import pytest

from agent_host.adapters.storage.project_store import FileProjectStore
from agent_host.core.orchestrator import PromptOrchestrator
from agent_host.memory.manager import MemoryManager

pytestmark = pytest.mark.asyncio


@pytest.fixture
def world(tmp_path, monkeypatch):
    monkeypatch.setenv("AI_AGENT_MEMORY_MASTER_KEY_B64", base64.b64encode(b"o" * 32).decode("ascii"))
    memory = MemoryManager(tmp_path / "memory")
    store = FileProjectStore(tmp_path / "memory" / "projects.json")
    store.create(project_id="ledger-app", name="Ledger App")
    store.set_instructions("ledger-app", "Always answer in British English.")
    owner = SimpleNamespace(_project_store=store, _memory_manager=memory)
    return memory, store, owner


_OWNER = SimpleNamespace(is_local_owner=True)
_PAIRED = SimpleNamespace(is_local_owner=False)


async def _block(owner, session_id: str | None, client=_OWNER, **params) -> str:
    return await PromptOrchestrator._project_block(owner, SimpleNamespace(params=params), session_id, client)  # noqa: SLF001


async def test_a_project_chat_gets_its_instructions_even_from_the_legacy_composer(world) -> None:
    memory, _store, owner = world
    chat = memory.create_session(title="Plan", project_id="ledger-app").session_id
    for params in ({}, {"workspace_id": "general"}, {"workspace_id": "ledger-app"}):
        block = await _block(owner, chat, **params)
        assert "Always answer in British English." in block, params
        assert "Ledger App" in block


async def test_a_run_in_the_projects_workspace_gets_them(world) -> None:
    memory, _store, owner = world
    run_chat = memory.create_session(title="Run", project_id="ledger-app").session_id
    assert "British English" in await _block(owner, run_chat, workspace_id="ledger-app")
    assert "British English" in await _block(owner, None, workspace_id="ledger-app")


async def test_a_normal_chat_and_another_project_get_none(world) -> None:
    memory, store, owner = world
    normal = memory.create_session(title="Groceries").session_id
    assert await _block(owner, normal) == ""
    assert await _block(owner, normal, workspace_id="general") == ""
    store.create(project_id="thesis", name="Thesis")
    other = memory.create_session(title="Ch 3", project_id="thesis").session_id
    assert await _block(owner, other) == ""


async def test_editing_the_instructions_applies_to_the_next_prompt(world) -> None:
    memory, store, owner = world
    chat = memory.create_session(title="Plan", project_id="ledger-app").session_id
    store.set_instructions("ledger-app", "Use US spelling.")
    block = await _block(owner, chat)
    assert "Use US spelling." in block and "British" not in block


async def test_a_broken_store_never_blocks_the_prompt(world) -> None:
    memory, _store, _owner = world

    class Broken:
        def get(self, _project_id):
            raise OSError("disk")
    owner = SimpleNamespace(_project_store=Broken(), _memory_manager=memory)
    chat = memory.create_session(title="Plan", project_id="ledger-app").session_id
    assert await _block(owner, chat) == ""
    assert await _block(SimpleNamespace(_project_store=None, _memory_manager=memory), chat) == ""


async def test_only_the_owner_can_name_a_project_by_workspace(world) -> None:
    # A paired device naming a project it isn't chatting in gets nothing; its own chat's
    # project (placed there by the owner) still applies.
    memory, _store, owner = world
    normal = memory.create_session(title="Phone chat").session_id
    assert await _block(owner, normal, client=_PAIRED, workspace_id="ledger-app") == ""
    assert await _block(owner, None, client=_PAIRED, workspace_id="ledger-app") == ""
    assert "British" in await _block(owner, normal, client=_OWNER, workspace_id="ledger-app")
    placed = memory.create_session(title="Owner placed", project_id="ledger-app").session_id
    assert "British" in await _block(owner, placed, client=_PAIRED, workspace_id="general")
