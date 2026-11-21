"""Access modes per workspace (agent environment E1): the sealed store, Full's reset on
relaunch, and access.get/list/set with owner auth for loosening only."""

from __future__ import annotations

import asyncio
import json
import os
from pathlib import Path
from typing import Any

import pytest

from agent_host.adapters.access.ipc import AccessIPCHandlers
from agent_host.adapters.access.store import AccessStateStore
from agent_host.adapters.ipc.owner_auth_asserted import AssertedOwnerAuth
from agent_host.contracts.ports.access import (
    bind_workspace, current_workspace, default_mode, is_workspace_id, reset_workspace,
)
from agent_host.contracts.types.agent_environment import AccessMode

KEY = b"a" * 32


def _store(tmp_path: Path) -> AccessStateStore:
    return AccessStateStore(tmp_path / "access" / "modes.bin", KEY)


@pytest.mark.parametrize("policy", ["fresh", "valid", "damaged", "unsupported", "partial"])
def test_receipt_reversal_requires_all_workspace_rules_to_be_readable(tmp_path, policy) -> None:
    from agent_host.adapters.storage.in_memory_plan_store import InMemoryPlanStore
    from agent_host.adapters.tools.files import FilesPlugin

    root = tmp_path / "files"
    root.mkdir()
    store = _store(tmp_path)
    if policy != "fresh":
        store.set("site", AccessMode.EDIT, str(root))
    if policy == "damaged":
        (tmp_path / "access" / "modes.bin").write_bytes(b"corrupt")
    elif policy == "unsupported":
        store._doc.save({"schema_version": 99, "workspaces": {}})
    elif policy == "partial":
        # Relaunch also downgrades Full. That housekeeping must preserve evidence of
        # the unreadable workspace across a second restart.
        store._doc.save({"schema_version": 2, "workspaces": {
            "site": {"mode": "full", "last_non_full_mode": "edit",
                     "folders": [{"path": str(root), "read_only": False}]},
            "references": {"mode": "read_only", "last_non_full_mode": "read_only",
                           "folders": "corrupt"},
        }})
    plugin = FilesPlugin(allowed_roots=[root], plan_store=InMemoryPlanStore(), home=root)
    for _ in range(2):
        plugin.access = _store(tmp_path)
        for workspace in ("site", None):
            refused = plugin._undo_access(workspace, [str(root / "scratch")])
            assert refused == ("blocked" if policy in {"damaged", "unsupported", "partial"}
                               else None)


def test_sealed_roundtrip(tmp_path) -> None:
    store = _store(tmp_path)
    store.set("site", AccessMode.EDIT, "/Users/o/site")
    again = _store(tmp_path)
    assert again.mode_for("site") == AccessMode.EDIT and again.folder_for("site") == "/Users/o/site"
    assert b"site" not in (tmp_path / "access" / "modes.bin").read_bytes()  # encrypted


def test_full_resets_on_restart(tmp_path) -> None:
    store = _store(tmp_path)
    store.set("site", AccessMode.EDIT, None)
    store.set("site", AccessMode.FULL, None)
    assert store.mode_for("site") == AccessMode.FULL
    assert _store(tmp_path).mode_for("site") == AccessMode.EDIT
    store2 = _store(tmp_path)
    store2.set("general", AccessMode.FULL, None)  # from the default (read only)
    assert _store(tmp_path).mode_for("general") == AccessMode.READ_ONLY


def test_unchosen_workspaces_keep_todays_behaviour(tmp_path) -> None:
    store = _store(tmp_path)
    assert store.mode_for("site") is None
    assert store.view("site") == {"workspace_id": "site", "mode": "edit", "last_non_full_mode": "edit",
                                  "enforced": False, "folders": [], "folder": None}
    assert store.view("general")["mode"] == "read_only"
    assert default_mode("general") == AccessMode.READ_ONLY and default_mode("x") == AccessMode.EDIT


def test_a_tampered_file_grants_nothing(tmp_path) -> None:
    store = _store(tmp_path)
    store.set("site", AccessMode.FULL, None)
    path = tmp_path / "access" / "modes.bin"
    data = bytearray(path.read_bytes())
    data[-1] ^= 0xFF
    path.write_bytes(bytes(data))
    assert _store(tmp_path).mode_for("site") is None


def test_loosening_and_tightening(tmp_path) -> None:
    store = _store(tmp_path)
    assert store.is_loosening("general", AccessMode.EDIT)
    assert not store.is_loosening("general", AccessMode.READ_ONLY)
    store.set("site", AccessMode.FULL, None)
    assert not store.is_loosening("site", AccessMode.EDIT)


def test_workspace_ids_and_binding() -> None:
    assert is_workspace_id("general") and is_workspace_id("my-site_2.0")
    assert not is_workspace_id("../x") and not is_workspace_id("") and not is_workspace_id("a/b")
    assert current_workspace() is None  # unbound: no mode applies, never "general"
    token = bind_workspace("site")
    try:
        assert current_workspace() == "site"
    finally:
        reset_workspace(token)
    with pytest.raises(ValueError):
        bind_workspace("../x")


# ----------------------------------------------------------------------------- IPC

class Request:
    def __init__(self, params: dict[str, Any]) -> None:
        self.id, self.params = "req-1", params


class Client:
    address = "conn-1"

    def __init__(self) -> None:
        self.sent: list[dict[str, Any]] = []

    async def send(self, data: bytes) -> None:
        self.sent.append(json.loads(data))


def _handlers(tmp_path: Path, audits: list, events: list) -> tuple[AccessIPCHandlers, AccessStateStore]:
    granted = tmp_path / "granted"
    (granted / "site").mkdir(parents=True, exist_ok=True)
    store = _store(tmp_path)

    async def broadcast(data: bytes) -> None:
        events.append(json.loads(data))

    from agent_host.contracts.ports.roots import BlockedEntry, BlockedSet, fold_path

    blocked = BlockedSet((BlockedEntry(fold_path(str(tmp_path / "keys")), "keys"),))
    handlers = AccessIPCHandlers(store, AssertedOwnerAuth(),
                                 audit=lambda event, data: audits.append((event, data)),
                                 broadcast=broadcast, granted_roots=lambda: [granted],
                                 blocked=lambda: blocked)
    return handlers, store


def _call(coro_fn, params: dict[str, Any]) -> dict[str, Any]:
    client = Client()
    asyncio.run(coro_fn(Request(params), client))
    return client.sent[-1]


def _body(message: dict[str, Any]) -> dict[str, Any]:
    """The result envelope shell.allow_list uses too: result.content is the JSON body."""
    return json.loads(message["result"]["content"])


def test_set_full_requires_owner_auth(tmp_path) -> None:
    audits: list = []
    events: list = []
    handlers, store = _handlers(tmp_path, audits, events)
    refused = _call(handlers.handle_set, {"workspace_id": "site", "mode": "full"})
    assert refused["error"]["data"]["reason"] == "owner_auth_required"
    assert store.mode_for("site") is None and audits == [] and events == []
    ok = _call(handlers.handle_set, {"workspace_id": "site", "mode": "full",
                                     "owner_authenticated": True})
    assert _body(ok)["mode"] == "full"
    assert audits[0][0] == "access.changed" and audits[0][1]["owner_authenticated"] is True
    assert events[0]["system"]["domain"] == "access" and events[0]["system"]["payload"]["mode"] == "full"


def test_tightening_is_instant(tmp_path) -> None:
    handlers, store = _handlers(tmp_path, [], [])
    _call(handlers.handle_set, {"workspace_id": "site", "mode": "full", "owner_authenticated": True})
    ok = _call(handlers.handle_set, {"workspace_id": "site", "mode": "read_only"})
    assert _body(ok)["mode"] == "read_only"


def test_folder_must_be_granted_and_never_for_general(tmp_path) -> None:
    handlers, store = _handlers(tmp_path, [], [])
    granted_site = tmp_path / "granted" / "site"
    ok = _call(handlers.handle_set, {"workspace_id": "site", "mode": "edit", "folder": str(granted_site),
                                     "owner_authenticated": True})
    assert _body(ok)["folder"] == os.path.realpath(granted_site)
    outside = tmp_path / "elsewhere"
    outside.mkdir()
    refused = _call(handlers.handle_set, {"workspace_id": "x", "mode": "edit", "folder": str(outside)})
    assert refused["error"]["data"]["reason"] == "outside_ceiling"
    general = _call(handlers.handle_set, {"workspace_id": "general", "mode": "read_only",
                                          "folder": str(granted_site)})
    assert general["error"]["data"]["reason"] == "invalid_params"


def test_get_list_and_bad_params(tmp_path) -> None:
    handlers, _ = _handlers(tmp_path, [], [])
    assert _body(_call(handlers.handle_get, {"workspace_id": "general"}))["mode"] == "read_only"
    assert _call(handlers.handle_get, {"workspace_id": "../x"})["error"]["data"]["reason"] == "invalid_params"
    assert _call(handlers.handle_set, {"workspace_id": "w", "mode": "root"})["error"]["data"]["reason"] \
        == "invalid_params"
    modes = _body(_call(handlers.handle_list, {}))["modes"]
    assert [m["workspace_id"] for m in modes] == ["general"]


def test_access_set_refused_from_model_path() -> None:
    # No tool exposes access changes: the model's only path is tools, and none is named or
    # accepts a mode. (D-21: access.* are app RPCs on the authenticated connection.)
    from agent_host.adapters.tools.shell.plugin import ShellPlugin

    schema = ShellPlugin().input_schema
    assert "mode" not in schema["properties"] and "workspace_id" not in schema["properties"]
    import agent_host.tools.registry as registry
    names = {getattr(t, "name", "") for t in getattr(registry, "ALL_TOOLS", [])}
    assert not any(name.startswith("access") for name in names)
