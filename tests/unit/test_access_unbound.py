"""A project the owner never set up (no access entry of its own) runs under General's
access: General's chosen mode, never looser than a project's default (Edit), and General's
folders. The integrator's ruling, so an unbound project's board runs (which keep the project
id) are never looser than General's chat. The real store, classifier and plugins."""

from __future__ import annotations

import asyncio
from pathlib import Path
from types import SimpleNamespace
from typing import Any

import pytest

from agent_host.adapters.access.store import AccessStateStore
from agent_host.adapters.storage.in_memory_plan_store import InMemoryPlanStore
from agent_host.adapters.tools.files import FilesPlugin
from agent_host.adapters.tools.files.plugin import READ_ONLY_FILES_TEXT
from agent_host.adapters.tools.shell.plugin import EDIT_OUTSIDE_TEXT, READ_ONLY_MODE_TEXT
from agent_host.contracts.ports.access import bind_workspace, reset_workspace, unbound_mode
from agent_host.contracts.types.agent_environment import AccessMode
from agent_host.contracts.types.errors import ToolExecutionError
from agent_host.tools.executor import ToolExecutor
import tests.unit.test_access_folder_writes as writes

w = writes.w  # the plugin fixture: the real access store, shell plugin and a fake app
_run = writes._run

UNBOUND = "ledger-app"  # a project id the store has never seen


def test_the_rule() -> None:
    assert unbound_mode(None) is None                              # nothing chosen: cards
    assert unbound_mode(AccessMode.READ_ONLY) == AccessMode.READ_ONLY
    assert unbound_mode(AccessMode.EDIT) == AccessMode.EDIT
    assert unbound_mode(AccessMode.FULL) == AccessMode.EDIT        # never looser than Edit


@pytest.mark.asyncio
@pytest.mark.parametrize("command", ["sed -i s/hello/bye/ notes.txt", "touch new.txt",
                                     "cp notes.txt copy.txt", "rm notes.txt"])
async def test_general_read_only_means_an_unbound_project_changes_nothing(w, command) -> None:
    w["store"].set("general", AccessMode.READ_ONLY, None)
    result, cards = await _run(w, command, UNBOUND)
    assert result["refused"] == READ_ONLY_MODE_TEXT  # refused before any card
    assert cards == [] and w["app"].runs == []
    assert sorted(p.name for p in w["site"].iterdir()) == ["notes.txt"]
    assert (w["site"] / "notes.txt").read_text() == "hello\n"


@pytest.mark.asyncio
@pytest.mark.parametrize("command", ["ls", "sed -i s/hello/bye/ notes.txt", "git commit -am x",
                                     "cp notes.txt /tmp/aiagent-unbound-copy.txt"])
async def test_general_edit_means_an_unbound_project_behaves_exactly_like_general(w, command) -> None:
    w["store"].set("general", AccessMode.EDIT, None)

    async def decide(workspace: str) -> tuple[Any, ...]:
        w["app"].runs.clear()
        result, cards = await _run(w, command, workspace)
        payload = w["app"].runs[-1] if w["app"].runs else {}
        workspace_payload = payload.get("vm_workspace") or {}
        return (result.get("refused"), len(cards), payload.get("vm"), workspace_payload.get("roots"),
                payload.get("write_roots"), payload.get("allowed_roots"))

    assert await decide(UNBOUND) == await decide("general")


@pytest.mark.asyncio
async def test_once_enforced_the_projects_own_mode_applies(w) -> None:
    w["store"].set("general", AccessMode.READ_ONLY, None)
    ledger = w["home"] / "ledger"
    ledger.mkdir()
    (ledger / "notes.txt").write_text("hello\n")
    granted = [*w["granted"], str(ledger)]
    w["plugin"].configure(allowed_roots=granted)  # the owner granted it
    w["client"].allowed_roots = granted
    w["store"].set(UNBOUND, AccessMode.EDIT, None)  # the owner's Enforce… (owner-authenticated)
    w["store"].add_folder(UNBOUND, str(ledger))
    w["client"].session("chat-1", "app-1").cwd = str(ledger)
    result, cards = await _run(w, "sed -i s/hello/bye/ notes.txt", UNBOUND)
    assert result.get("refused") != READ_ONLY_MODE_TEXT
    assert cards == [] and w["app"].runs[-1]["vm"] == "edit"  # Edit's card-free edit


@pytest.mark.asyncio
async def test_general_full_reaches_an_unbound_project_only_as_edit(w, tmp_path) -> None:
    w["store"].set("general", AccessMode.FULL, None)
    outside = tmp_path / "outside.txt"
    result, cards = await _run(w, f"cp notes.txt {outside}", UNBOUND)
    assert result["refused"] == EDIT_OUTSIDE_TEXT and cards == [] and not outside.exists()
    _, general_cards = await _run(w, f"cp notes.txt {outside}", "general")  # General itself: Full
    assert general_cards == []


@pytest.mark.asyncio
async def test_nothing_chosen_for_general_keeps_todays_cards(w) -> None:
    _, cards = await _run(w, "sed -i s/hello/bye/ notes.txt", UNBOUND)
    assert len(cards) == 1


def test_a_corrupt_store_fails_closed_to_the_same_rule(tmp_path) -> None:
    path = tmp_path / "modes.bin"
    path.write_bytes(b"not a sealed document")
    store = AccessStateStore(path, b"k" * 32)
    assert store.mode_for(UNBOUND) is None and not store.configured(UNBOUND)  # today's cards


def test_the_view_and_the_first_choice_count_from_generals_mode(tmp_path) -> None:
    store = AccessStateStore(tmp_path / "modes.bin", b"k" * 32)
    store.set("general", AccessMode.READ_ONLY, None)
    view = store.view(UNBOUND)
    assert (view["mode"], view["enforced"], view["folders"]) == ("read_only", False, [])
    assert store.mode_for(UNBOUND) == AccessMode.READ_ONLY and not store.configured(UNBOUND)
    assert store.is_loosening(UNBOUND, AccessMode.EDIT)  # so choosing Edit asks the owner
    folder = tmp_path / "proj"
    folder.mkdir()
    store.add_folder(UNBOUND, str(folder))  # its first entry keeps the mode it ran under
    assert store.configured(UNBOUND) and store.mode_for(UNBOUND) == AccessMode.READ_ONLY


def test_the_files_tool_follows_generals_mode_for_an_unbound_project(tmp_path) -> None:
    root = tmp_path.resolve()
    store = AccessStateStore(root / "state" / "modes.bin", b"k" * 32)
    store.set("general", AccessMode.READ_ONLY, None)
    plugin = FilesPlugin(plan_store=InMemoryPlanStore(), allowed_roots=[root], home=root)
    plugin.access = store  # type: ignore[attr-defined]
    executor = ToolExecutor(plugins=[plugin])

    async def execute(args: dict[str, Any]) -> dict[str, Any]:
        return await asyncio.to_thread(executor.execute, "files", args)

    token = bind_workspace(UNBOUND)
    try:
        with pytest.raises(ToolExecutionError, match="Read Only") as caught:
            asyncio.run(plugin.execute_scoped({"action": "create_folder", "path": str(root / "made")},
                                              ctx=SimpleNamespace(request_approval=None, execute=execute)))
    finally:
        reset_workspace(token)
    assert str(caught.value) == READ_ONLY_FILES_TEXT and not (root / "made").exists()
    _ = Path
