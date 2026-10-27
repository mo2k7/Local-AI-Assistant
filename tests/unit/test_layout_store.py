"""Session 3: the per-workspace layout memory file."""

import json
import stat

from agent_host.adapters.storage.layout_store import MAX_WORKSPACES, JsonLayoutStore
from agent_host.contracts.types.workspace_layout import LayoutIntent


def test_round_trip_survives_a_new_instance(tmp_path):
    path = tmp_path / "mission" / "layouts.json"
    store = JsonLayoutStore(path, now_ms=lambda: 5)
    store.load()
    store.remember("general", LayoutIntent.CODE)
    again = JsonLayoutStore(path, now_ms=lambda: 6)
    again.load()
    assert again.recall("general") is LayoutIntent.CODE
    assert again.recall("other") is None
    assert stat.S_IMODE(path.stat().st_mode) == 0o600
    body = json.loads(path.read_text())
    assert body == {"version": 1, "workspaces": {"general": {"intent": "code", "at_ms": 5}}}


def test_lru_cap_drops_the_oldest(tmp_path):
    clock = iter(range(10_000))
    store = JsonLayoutStore(tmp_path / "layouts.json", now_ms=lambda: next(clock))
    store.load()
    for i in range(MAX_WORKSPACES + 1):
        store.remember(f"w{i}", LayoutIntent.DATA)
    assert store.recall("w0") is None
    assert store.recall(f"w{MAX_WORKSPACES}") is LayoutIntent.DATA
    assert MAX_WORKSPACES == 500


def test_corrupt_file_is_moved_aside_and_memory_starts_empty(tmp_path):
    path = tmp_path / "layouts.json"
    path.write_text('{"version": 1, "workspaces": {"general": {"intent": "html"}}}')
    store = JsonLayoutStore(path, now_ms=lambda: 1)
    store.load()
    assert store.recall("general") is None
    assert (tmp_path / "layouts.json.corrupt").exists()


def test_bad_workspace_ids_are_ignored(tmp_path):
    store = JsonLayoutStore(tmp_path / "layouts.json", now_ms=lambda: 1)
    store.load()
    store.remember("../etc", LayoutIntent.CODE)
    assert store.recall("../etc") is None
    assert not (tmp_path / "layouts.json").exists()


def test_write_failure_keeps_memory_and_does_not_raise(tmp_path):
    blocker = tmp_path / "file"
    blocker.write_text("x")
    store = JsonLayoutStore(blocker / "layouts.json", now_ms=lambda: 1)
    store.load()
    store.remember("general", LayoutIntent.CODE)
    assert store.recall("general") is LayoutIntent.CODE
