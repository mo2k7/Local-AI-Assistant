"""Workspaces with several folders (agent environment, Projects): a workspace binds a list of
folders; its mode applies to all of them, and a folder marked Read Only on its own only ever
tightens. Adding or loosening a folder needs the owner; removing or tightening is instant.
Every folder is checked against the always-blocked set, and each layer (edit clones, the
lander, the hidden Mac's shares) sees exactly the run's workspace's folders."""

from __future__ import annotations

import asyncio
import json
import os
from pathlib import Path
from typing import Any

import pytest

from agent_host.adapters.access.ipc import AccessIPCHandlers
from agent_host.adapters.access.store import AAD, AccessStateStore
from agent_host.adapters.ipc.owner_auth_asserted import AssertedOwnerAuth
from agent_host.contracts.ports.access import WorkspaceFolder, folder_mode
from agent_host.contracts.ports.roots import BlockedEntry, BlockedSet, fold_path
from agent_host.contracts.types.agent_environment import AccessMode
from agent_host.memory.sealed_file import SealedDocument

KEY = b"k" * 32


def _store(tmp_path: Path) -> AccessStateStore:
    return AccessStateStore(tmp_path / "access" / "modes.bin", KEY)


# ---------------------------------------------------------------------------- the store


def test_one_folder_workspaces_migrate_unchanged(tmp_path) -> None:
    path = tmp_path / "access" / "modes.bin"
    path.parent.mkdir(parents=True)
    SealedDocument(path, KEY, AAD, AccessStateStore.MAX_BYTES, source="access_state",
                   description="access modes file").save({"schema_version": 1, "workspaces": {
                       "site": {"mode": "edit", "last_non_full_mode": "edit", "folder": "/Users/o/site"},
                       "notes": {"mode": "read_only", "last_non_full_mode": "read_only", "folder": None},
                   }})
    store = AccessStateStore(path, KEY)
    assert store.mode_for("site") == AccessMode.EDIT
    assert store.folders_for("site") == [WorkspaceFolder("/Users/o/site", read_only=False)]
    assert store.folders_for("notes") == []
    view = store.view("site")
    assert view["folders"] == [{"path": "/Users/o/site", "read_only": False, "mode": "edit"}]
    assert view["folder"] == "/Users/o/site"
    # Saved as the new shape, and read back the same.
    store.set_folder("site", "/Users/o/site", read_only=False)
    assert AccessStateStore(path, KEY).folders_for("site") == [WorkspaceFolder("/Users/o/site")]


def test_a_folders_own_read_only_only_ever_tightens() -> None:
    assert folder_mode(AccessMode.EDIT, read_only=True) == AccessMode.READ_ONLY
    assert folder_mode(AccessMode.FULL, read_only=True) == AccessMode.READ_ONLY
    assert folder_mode(AccessMode.READ_ONLY, read_only=False) == AccessMode.READ_ONLY
    assert folder_mode(AccessMode.EDIT, read_only=False) == AccessMode.EDIT
    assert folder_mode(AccessMode.FULL, read_only=False) == AccessMode.FULL


def test_folders_are_added_removed_and_marked(tmp_path) -> None:
    store = _store(tmp_path)
    store.set("site", AccessMode.EDIT, None)
    store.add_folder("site", "/Users/o/site")
    store.add_folder("site", "/Users/o/reference", read_only=True)
    assert store.folders_for("site") == [WorkspaceFolder("/Users/o/site"),
                                         WorkspaceFolder("/Users/o/reference", read_only=True)]
    assert store.view("site")["folders"] == [
        {"path": "/Users/o/site", "read_only": False, "mode": "edit"},
        {"path": "/Users/o/reference", "read_only": True, "mode": "read_only"},
    ]
    with pytest.raises(ValueError, match="already"):
        store.add_folder("site", "/Users/o/site")
    store.set_folder("site", "/Users/o/reference", read_only=False)
    assert store.folders_for("site")[1] == WorkspaceFolder("/Users/o/reference")
    store.remove_folder("site", "/Users/o/site")
    assert store.folders_for("site") == [WorkspaceFolder("/Users/o/reference")]
    with pytest.raises(ValueError, match="isn't"):
        store.remove_folder("site", "/Users/o/site")
    assert _store(tmp_path).folders_for("site") == [WorkspaceFolder("/Users/o/reference")]


def test_a_folder_added_to_an_unchosen_workspace_takes_its_default_mode(tmp_path) -> None:
    store = _store(tmp_path)
    store.add_folder("proj", "/Users/o/proj")
    assert store.mode_for("proj") == AccessMode.EDIT  # a project's default
    assert store.view("proj")["enforced"] is True


def test_read_only_folders_cover_read_only_workspaces_and_read_only_folders(tmp_path) -> None:
    store = _store(tmp_path)
    store.add_folder("site", "/Users/o/site")
    store.add_folder("site", "/Users/o/reference", read_only=True)
    store.add_folder("docs", "/Users/o/docs")
    store.add_folder("docs", "/Users/o/old")
    store.set("docs", AccessMode.READ_ONLY, None)
    assert store.read_only_folders() == ["/Users/o/docs", "/Users/o/old", "/Users/o/reference"]


def test_at_most_sixteen_folders(tmp_path) -> None:
    store = _store(tmp_path)
    for n in range(16):
        store.add_folder("big", f"/Users/o/f{n}")
    with pytest.raises(ValueError, match="16"):
        store.add_folder("big", "/Users/o/one-too-many")


def test_general_never_holds_folders(tmp_path) -> None:
    with pytest.raises(ValueError, match="general"):
        _store(tmp_path).add_folder("general", "/Users/o/x")


# ------------------------------------------------------------------------------- the RPCs


class Request:
    def __init__(self, params: dict[str, Any]) -> None:
        self.id = "r1"
        self.params = params


class Client:
    address = "app"

    def __init__(self) -> None:
        self.sent: list[dict[str, Any]] = []

    async def send(self, data: bytes) -> None:
        self.sent.append(json.loads(data))


def _call(handler, params: dict[str, Any]) -> dict[str, Any]:
    client = Client()
    asyncio.run(handler(Request(params), client))
    return client.sent[-1]


def _body(message: dict[str, Any]) -> dict[str, Any]:
    return json.loads(message["result"]["content"])


def _reason(message: dict[str, Any]) -> str:
    return message["error"]["data"]["reason"]


@pytest.fixture()
def world(tmp_path: Path) -> dict[str, Any]:
    home = tmp_path / "home"
    for folder in ("Projects/site", "Projects/reference", "Projects/other", ".ssh"):
        (home / folder).mkdir(parents=True)
    home_real = Path(os.path.realpath(home))
    blocked = BlockedSet((BlockedEntry(fold_path(str(home_real / ".ssh")), "SSH keys"),))
    audits: list[tuple[str, dict[str, Any]]] = []
    events: list[dict[str, Any]] = []

    async def broadcast(data: bytes) -> None:
        events.append(json.loads(data))

    store = _store(tmp_path)
    handlers = AccessIPCHandlers(store, AssertedOwnerAuth(), audit=lambda e, d: audits.append((e, d)),
                                 broadcast=broadcast, granted_roots=lambda: [home],
                                 blocked=lambda: blocked)
    return {"home": home_real, "store": store, "handlers": handlers, "audits": audits, "events": events}


def test_adding_a_folder_needs_the_owner(world) -> None:
    h, store = world["handlers"], world["store"]
    site = str(world["home"] / "Projects/site")
    refused = _call(h.handle_add_folder, {"workspace_id": "site", "folder": site})
    assert _reason(refused) == "owner_auth_required"
    assert store.folders_for("site") == [] and world["audits"] == [] and world["events"] == []
    ok = _call(h.handle_add_folder, {"workspace_id": "site", "folder": site, "owner_authenticated": True})
    assert _body(ok)["folders"] == [{"path": site, "read_only": False, "mode": "edit"}]
    event, data = world["audits"][-1]
    assert event == "access.folder_added" and data["folder"] == site and data["owner_authenticated"] is True
    payload = world["events"][-1]["system"]["payload"]
    assert payload["workspace_id"] == "site" and payload["folders"][0]["path"] == site


def test_removing_and_tightening_are_instant_loosening_needs_the_owner(world) -> None:
    h, store = world["handlers"], world["store"]
    site, ref = (str(world["home"] / f"Projects/{n}") for n in ("site", "reference"))
    for folder in (site, ref):
        _call(h.handle_add_folder, {"workspace_id": "site", "folder": folder, "owner_authenticated": True})
    tight = _call(h.handle_set_folder, {"workspace_id": "site", "folder": ref, "read_only": True})
    assert _body(tight)["folders"][1] == {"path": ref, "read_only": True, "mode": "read_only"}
    loose = _call(h.handle_set_folder, {"workspace_id": "site", "folder": ref, "read_only": False})
    assert _reason(loose) == "owner_auth_required" and store.folders_for("site")[1].read_only is True
    ok = _call(h.handle_set_folder, {"workspace_id": "site", "folder": ref, "read_only": False,
                                     "owner_authenticated": True})
    assert _body(ok)["folders"][1]["read_only"] is False
    gone = _call(h.handle_remove_folder, {"workspace_id": "site", "folder": site})
    assert [f["path"] for f in _body(gone)["folders"]] == [ref]
    assert [e for e, _ in world["audits"]] == ["access.folder_added", "access.folder_added",
                                               "access.folder_changed", "access.folder_changed",
                                               "access.folder_removed"]
    assert world["audits"][-1][1]["owner_authenticated"] is False  # site was editable: instant


def test_a_folder_holding_an_always_blocked_location_cant_be_added(world) -> None:
    h, store = world["handlers"], world["store"]
    for folder in (world["home"], world["home"] / ".ssh"):  # holds ~/.ssh; is inside it
        refused = _call(h.handle_add_folder, {"workspace_id": "site", "folder": str(folder),
                                              "owner_authenticated": True})
        assert _reason(refused) == "blocked_path", folder
        assert refused["error"]["data"]["folder_problem"] == "folder_blocked"
    assert store.folders_for("site") == [] and world["audits"] == []


def test_without_a_blocked_set_no_folder_can_be_added(tmp_path, world) -> None:
    store = _store(tmp_path / "other")
    handlers = AccessIPCHandlers(store, AssertedOwnerAuth(), audit=lambda e, d: None, broadcast=None,
                                 granted_roots=lambda: [world["home"]], blocked=lambda: None)
    refused = _call(handlers.handle_add_folder, {"workspace_id": "site", "owner_authenticated": True,
                                                 "folder": str(world["home"] / "Projects/site")})
    assert _reason(refused) == "blocked_path"


@pytest.mark.parametrize(("params", "reason"), [
    ({"workspace_id": "general", "folder": "Projects/site"}, "invalid_params"),
    ({"workspace_id": "site", "folder": "relative/path"}, "invalid_params"),
    ({"workspace_id": "site", "folder": "Projects/missing"}, "not_found"),
    ({"workspace_id": "../x", "folder": "Projects/site"}, "invalid_params"),
])
def test_bad_folders_are_refused_with_a_reason(world, params, reason) -> None:
    folder = params["folder"]
    if not folder.startswith("relative"):
        folder = str(world["home"] / folder)
    refused = _call(world["handlers"].handle_add_folder,
                    {**params, "folder": folder, "owner_authenticated": True})
    assert _reason(refused) == reason


def test_a_folder_outside_the_granted_folders_is_refused(world, tmp_path) -> None:
    outside = tmp_path / "elsewhere"
    outside.mkdir()
    refused = _call(world["handlers"].handle_add_folder,
                    {"workspace_id": "site", "folder": str(outside), "owner_authenticated": True})
    assert _reason(refused) == "outside_ceiling"
    assert refused["error"]["data"]["folder_problem"] == "folder_not_granted"


def test_the_same_folder_twice_is_refused(world) -> None:
    site = str(world["home"] / "Projects/site")
    params = {"workspace_id": "site", "folder": site, "owner_authenticated": True}
    _call(world["handlers"].handle_add_folder, params)
    again = _call(world["handlers"].handle_add_folder, params)
    assert _reason(again) == "invalid_params" and again["error"]["data"]["folder_problem"] == "folder_exists"


def test_a_folder_belongs_to_one_workspace_never_nested_across(world) -> None:
    """Session 4: one project's Read Only must never quietly tighten another's folder."""
    h, home = world["handlers"], world["home"]
    site = home / "Projects/site"
    (site / "src").mkdir()
    _call(h.handle_add_folder, {"workspace_id": "ledger", "folder": str(site), "owner_authenticated": True})
    for folder in (site, site / "src", home / "Projects"):  # the same, inside it, holding it
        refused = _call(h.handle_add_folder, {"workspace_id": "other", "folder": str(folder),
                                              "owner_authenticated": True})
        assert _reason(refused) == "locked", folder
        assert refused["error"]["data"] == {"reason": "locked", "folder_problem": "folder_in_use",
                                            "workspace_id": "ledger"}
    nested = _call(h.handle_add_folder, {"workspace_id": "ledger", "folder": str(site / "src"),
                                         "owner_authenticated": True})
    assert nested["error"]["data"]["folder_problem"] == "folder_exists"
    assert world["store"].folders_for("other") == []


def test_removing_the_last_folder_leaves_a_workspace_without_folders(world) -> None:
    h = world["handlers"]
    site = str(world["home"] / "Projects/site")
    _call(h.handle_add_folder, {"workspace_id": "site", "folder": site, "owner_authenticated": True})
    empty = _call(h.handle_remove_folder, {"workspace_id": "site", "folder": site})
    assert _body(empty)["folders"] == [] and _body(empty)["folder"] is None
    missing = _call(h.handle_remove_folder, {"workspace_id": "site", "folder": site})
    assert _reason(missing) == "not_found"


def test_access_set_with_a_folder_still_adds_it_with_the_owner(world) -> None:
    """Session 4's existing flow: access.set(edit, folder) binds the project's folder. Binding
    a new folder loosens, so it needs the owner like add_folder (security review)."""
    h, store = world["handlers"], world["store"]
    site = str(world["home"] / "Projects/site")
    refused = _call(h.handle_set, {"workspace_id": "site", "mode": "edit", "folder": site})
    assert _reason(refused) == "owner_auth_required" and store.folders_for("site") == []
    ok = _call(h.handle_set, {"workspace_id": "site", "mode": "edit", "folder": site, "owner_authenticated": True})
    assert _body(ok)["folders"] == [{"path": site, "read_only": False, "mode": "edit"}]
    again = _call(h.handle_set, {"workspace_id": "site", "mode": "edit", "folder": site})  # already bound
    assert len(_body(again)["folders"]) == 1


def test_removing_a_folder_that_is_read_only_needs_the_owner(world) -> None:
    """Regression (security review): removing a Read Only folder lifts its protection for
    every run, so it loosens."""
    h, store = world["handlers"], world["store"]
    site, ref = (str(world["home"] / f"Projects/{n}") for n in ("site", "reference"))
    _call(h.handle_add_folder, {"workspace_id": "site", "folder": site, "owner_authenticated": True})
    _call(h.handle_add_folder, {"workspace_id": "site", "folder": ref, "read_only": True, "owner_authenticated": True})
    refused = _call(h.handle_remove_folder, {"workspace_id": "site", "folder": ref})
    assert _reason(refused) == "owner_auth_required" and store.has_folder("site", ref)
    ok = _call(h.handle_remove_folder, {"workspace_id": "site", "folder": ref, "owner_authenticated": True})
    assert [f["path"] for f in _body(ok)["folders"]] == [site]
    event, data = world["audits"][-1]
    assert event == "access.folder_removed" and data["folder"] == ref and data["owner_authenticated"] is True
    # Every folder of a Read Only workspace is Read Only: removing one needs the owner too.
    _call(h.handle_set, {"workspace_id": "site", "mode": "read_only"})
    refused = _call(h.handle_remove_folder, {"workspace_id": "site", "folder": site})
    assert _reason(refused) == "owner_auth_required"


# ---------------------------------------------------------------- each layer, each workspace


def test_an_edit_landing_in_a_read_only_folder_of_an_edit_workspace_is_refused(tmp_path) -> None:
    import shutil

    from agent_host.adapters.tools.shell.lander import Change, Lander, LandingUndo, snapshot

    home = tmp_path / "home"
    work, ref = home / "work", home / "reference"
    base = home / "Library" / "Caches" / "com.aiagent.AIAgentApp" / "workspaces"
    for folder in (work, ref, base, home / ".Trash"):
        folder.mkdir(parents=True)
    (ref / "spec.md").write_text("v1\n")
    store = _store(tmp_path)
    store.add_folder("site", os.path.realpath(work))
    store.add_folder("site", os.path.realpath(ref), read_only=True)
    assert store.mode_for("site") == AccessMode.EDIT
    clone = base / "req-1" / "1"
    clone.parent.mkdir(parents=True)
    shutil.copytree(ref, clone)
    (clone / "spec.md").write_text("changed\n")
    lander = Lander(home=home, allowed_roots=[work, ref], trash_dir=home / ".Trash", workspaces_base=base,
                    undo=LandingUndo(), read_only_folders=store.read_only_folders)
    report = lander.land(real_root=ref, clone_root=clone, changes=[Change(0, "spec.md", "upsert", size=8)],
                         baseline=snapshot(ref), task_id="task-" + "a" * 32)
    assert report.landed == ()
    assert [r.relative for r in report.refused] == ["spec.md"] and "Read Only" in report.refused[0].reason
    assert (ref / "spec.md").read_text() == "v1\n"


def _shell_plugin(roots: list[Path], store: AccessStateStore):
    from agent_host.adapters.tools.shell.plugin import ShellPlugin

    plugin = ShellPlugin()
    plugin.configure(allowed_roots=roots, access=store)
    return plugin


def test_two_runs_in_different_workspaces_never_see_each_others_folders(tmp_path) -> None:
    a1, a2, b1 = (tmp_path / n for n in ("a-work", "a-docs", "b-work"))
    for folder in (a1, a2, b1):
        folder.mkdir()
    real = {p: os.path.realpath(p) for p in (a1, a2, b1)}
    store = _store(tmp_path)
    store.add_folder("a", real[a1])
    store.add_folder("a", real[a2], read_only=True)
    store.add_folder("b", real[b1])
    plugin = _shell_plugin([a1, a2, b1], store)
    # Edit clones: only the run's workspace's editable folders.
    assert plugin._edit_roots("a") == [real[a1]]
    assert plugin._edit_roots("b") == [real[b1]]
    assert plugin._edit_roots("general") == sorted(real.values())  # general: every granted folder
    # The hidden Mac: only the run's workspace's folders (read-only shares).
    blocked = BlockedSet((BlockedEntry(fold_path(str(tmp_path / "nothing-blocked")), "x"),))
    plugin.bridge._blocked = lambda: blocked
    assert plugin.bridge.share_roots("a") == sorted([real[a1], real[a2]])
    assert plugin.bridge.share_roots("b") == [real[b1]]
    assert plugin.bridge.share_roots(None) == sorted(real.values())


def test_a_project_whose_folders_were_removed_fails_closed(tmp_path) -> None:
    """Regression (security review): a project left without folders edited and shared every
    granted folder, like general. It now has nothing; a workspace never chosen and general keep
    today's view."""
    work, other = tmp_path / "work", tmp_path / "other"
    for folder in (work, other):
        folder.mkdir()
    store = _store(tmp_path)
    store.add_folder("a", os.path.realpath(work))
    store.remove_folder("a", os.path.realpath(work))
    plugin = _shell_plugin([work, other], store)
    blocked = BlockedSet((BlockedEntry(fold_path(str(tmp_path / "nothing-blocked")), "x"),))
    plugin.bridge._blocked = lambda: blocked
    assert plugin._edit_roots("a") == [] and plugin.bridge.share_roots("a") == []
    everything = sorted(os.path.realpath(p) for p in (work, other))
    assert plugin._edit_roots("never-chosen") == everything
    assert plugin._edit_roots("general") == everything and plugin.bridge.share_roots("general") == everything


def test_a_workspace_whose_folders_are_all_read_only_has_nothing_to_edit(tmp_path) -> None:
    ref = tmp_path / "reference"
    ref.mkdir()
    store = _store(tmp_path)
    store.add_folder("a", os.path.realpath(ref), read_only=True)
    assert _shell_plugin([ref], store)._edit_roots("a") == []
