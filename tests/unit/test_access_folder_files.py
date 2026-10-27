"""Workspaces with several folders, slice B: the files tool in a project reads only the
project's folders and changes only its editable ones. The real files plugin, executor and
sealed access store; refusals come before any card."""

from __future__ import annotations

import asyncio
from pathlib import Path
from types import SimpleNamespace
from typing import Any

import pytest

from agent_host.adapters.access.store import AccessStateStore
from agent_host.adapters.storage.in_memory_plan_store import InMemoryPlanStore
from agent_host.adapters.tools.files import FilesPlugin
from agent_host.adapters.tools.files.find import PROJECT_SEARCH_NOTE
from agent_host.adapters.tools.files.plugin import OUTSIDE_PROJECT_FILES_TEXT, READ_ONLY_FILES_TEXT
from agent_host.contracts.ports.access import bind_workspace, reset_workspace
from agent_host.contracts.types.agent_environment import AccessMode
from agent_host.contracts.types.errors import ToolExecutionError
from agent_host.tools.executor import ToolExecutor


class _Spotlight:
    """No Spotlight in tests: the local scanner finds everything."""

    async def query(self, query: str, roots: Any, limit: int) -> list[Path]:
        raise RuntimeError("no Spotlight here")


@pytest.fixture()
def w(tmp_path: Path) -> dict[str, Any]:
    base = tmp_path.resolve()
    folders = {name: base / name for name in ("site", "ref", "other", "loose")}
    for name, folder in folders.items():
        folder.mkdir()
        (folder / f"{name}-notes.txt").write_text(f"{name} notes\n")
    plugin = FilesPlugin(plan_store=InMemoryPlanStore(), allowed_roots=list(folders.values()),
                         spotlight=_Spotlight(), home=base)
    store = AccessStateStore(base / "state" / "modes.bin", b"k" * 32)
    # "site": a working folder plus a Read Only reference folder; "other": another project;
    # "loose": granted, in no workspace.
    store.set("site", AccessMode.EDIT, None)
    store.add_folder("site", str(folders["site"]))
    store.add_folder("site", str(folders["ref"]), read_only=True)
    store.set("other", AccessMode.EDIT, None)
    store.add_folder("other", str(folders["other"]))
    plugin.access = store  # type: ignore[attr-defined]
    return {"plugin": plugin, "executor": ToolExecutor(plugins=[plugin]), "store": store,
            "cards": [], **folders}


async def _call(w: dict[str, Any], workspace: str, action: str, **arguments: Any) -> dict[str, Any]:
    async def approve(request: Any) -> str:
        w["cards"].append(request)
        return "once"

    async def execute(args: dict[str, Any]) -> dict[str, Any]:
        return await asyncio.to_thread(w["executor"].execute, "files", args)

    token = bind_workspace(workspace)
    try:
        return await w["plugin"].execute_scoped(
            {"action": action, **arguments},
            ctx=SimpleNamespace(request_approval=approve, execute=execute))
    finally:
        reset_workspace(token)


def _refused(w: dict[str, Any], workspace: str, action: str, text: str = OUTSIDE_PROJECT_FILES_TEXT,
             **arguments: Any) -> None:
    with pytest.raises(ToolExecutionError) as caught:
        asyncio.run(_call(w, workspace, action, **arguments))
    assert str(caught.value) == text
    assert w["cards"] == []  # refused before any card


def test_a_project_reads_its_own_folders_including_the_read_only_one(w) -> None:
    for name in ("site", "ref"):
        result = asyncio.run(_call(w, "site", "read", path=str(w[name] / f"{name}-notes.txt")))
        assert result["output"]["text"] == f"{name} notes\n"


@pytest.mark.parametrize("name", ["other", "loose"])
def test_a_project_never_reads_another_folder(w, name) -> None:
    for action in ("read", "info"):
        _refused(w, "site", action, path=str(w[name] / f"{name}-notes.txt"))


@pytest.mark.parametrize("workspace", ["general", "never-set-up"])
def test_general_and_an_unset_workspace_read_every_granted_folder(w, workspace) -> None:
    result = asyncio.run(_call(w, workspace, "read", path=str(w["other"] / "other-notes.txt")))
    assert result["output"]["text"] == "other notes\n"


def test_find_in_a_project_lists_only_its_folders(w) -> None:
    found = asyncio.run(_call(w, "site", "find", query="notes"))["output"]
    assert sorted(Path(r["path"]).name for r in found["results"]) == ["ref-notes.txt", "site-notes.txt"]
    assert PROJECT_SEARCH_NOTE in found["notes"]
    everything = asyncio.run(_call(w, "general", "find", query="notes"))["output"]
    assert len(everything["results"]) == 4 and PROJECT_SEARCH_NOTE not in everything["notes"]


@pytest.mark.parametrize("mode", [AccessMode.EDIT, AccessMode.FULL])
def test_a_project_never_changes_another_projects_or_a_loose_folder(w, mode) -> None:
    w["store"].set("site", mode, None)
    for name in ("other", "loose"):
        _refused(w, "site", "create_folder", path=str(w[name] / "made"))
        _refused(w, "site", "rename", path=str(w[name] / f"{name}-notes.txt"), new_name="x.txt")
        # A copy reads from the project but writes elsewhere: the destination counts.
        _refused(w, "site", "copy", path=str(w["site"] / "site-notes.txt"), to=str(w[name] / "copy.txt"))
        _refused(w, "site", "propose", ops=[
            {"op": "move", "from": str(w["site"] / "site-notes.txt"), "to": str(w[name] / "moved.txt")}])
        assert sorted(p.name for p in w[name].iterdir()) == [f"{name}-notes.txt"]


def test_a_project_changes_its_editable_folder_but_not_its_read_only_one(w) -> None:
    made = asyncio.run(_call(w, "site", "create_folder", path=str(w["site"] / "made")))
    assert made["output"]["ok"] and (w["site"] / "made").is_dir()
    _refused(w, "site", "create_folder", READ_ONLY_FILES_TEXT, path=str(w["ref"] / "made"))
    assert not (w["ref"] / "made").exists()


def test_a_plan_from_general_touching_another_project_is_refused_in_a_project(w) -> None:
    # Planned in the general chat (which sees every folder), applied from the project: the
    # stored plan's paths decide, before the apply card.
    proposed = asyncio.run(_call(w, "general", "propose", ops=[
        {"op": "move", "from": str(w["other"] / "other-notes.txt"), "to": str(w["site"] / "moved.txt")}]))
    w["cards"].clear()
    _refused(w, "site", "apply", plan_id=proposed["output"]["plan_id"])
    assert (w["other"] / "other-notes.txt").exists()


def test_a_project_without_folders_reads_and_finds_nothing(w) -> None:
    for name in ("site", "ref"):
        w["store"].remove_folder("site", str(w[name]))
    _refused(w, "site", "read", path=str(w["site"] / "site-notes.txt"))
    _refused(w, "site", "create_folder", path=str(w["site"] / "made"))
    found = asyncio.run(_call(w, "site", "find", query="notes"))["output"]
    assert found == {"results": [], "notes": [PROJECT_SEARCH_NOTE]}
