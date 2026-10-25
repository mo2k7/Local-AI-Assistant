"""P0 deny comparisons must not open alternate path spellings or adjacent names."""

import pytest

from agent_host.contracts.ports.roots import BlockedEntry, BlockedSet, fold_path


def test_fold_is_case_and_nfc_insensitive():
    assert fold_path("/Users/Mu\u0308ller/LIBRARY/") == "/users/müller/library"


def test_fold_strips_data_volume_prefix_only_at_start():
    assert fold_path("/SYSTEM/VOLUMES/DATA/Users/Me/.SSH") == "/users/me/.ssh"
    assert fold_path("/x/System/Volumes/Data/y") == "/x/system/volumes/data/y"
    assert fold_path("/System/Volumes/Database/y") == "/system/volumes/database/y"


@pytest.mark.parametrize("key", ["/", "relative", "/Users/Me", "/users/me/"])
def test_entry_rejects_root_and_unfolded_keys(key):
    with pytest.raises(ValueError):
        BlockedEntry(key, "home")


def test_name_prefix_entry_covers_rotations_not_siblings():
    blocked = BlockedSet((BlockedEntry("/home", "audit", "audit."),))
    assert blocked.match("/home/audit.log")
    assert blocked.match("/HOME/audit.1761.jsonl")
    assert blocked.match("/home/auditor.txt") is None
    assert blocked.match("/home/other/audit.log") is None


def test_match_requires_absolute_path():
    with pytest.raises(ValueError):
        BlockedSet((BlockedEntry("/home/.ssh", "keys"),)).match(".ssh/x")


def test_empty_set_rejected():
    with pytest.raises(ValueError):
        BlockedSet(())


def test_first_matching_entry_label_wins():
    blocked = BlockedSet((BlockedEntry("/home/library", "library"),
                          BlockedEntry("/home/library/state", "state")))
    assert blocked.match("/home/library/state/x").label == "library"
    assert blocked.labels == ("library", "state")


@pytest.mark.parametrize("key", ["/home/library", "/home/.ssh/x", "/tmp/x", "~/Library"])
def test_lifted_key_must_sit_inside_liftable_entry(key):
    blocked = BlockedSet((BlockedEntry("/home/library", "library", liftable=True),))
    with pytest.raises(ValueError):
        blocked.with_lifted([key])


def test_lift_skips_only_liftable_entries():
    blocked = BlockedSet((
        BlockedEntry("/home/library", "library", liftable=True),
        BlockedEntry("/home/library/cloudstorage/box/state", "state"),
    )).with_lifted(["/home/Library/CloudStorage/Box"])
    assert blocked.match("/home/library/cloudstorage/box/doc.txt") is None
    assert blocked.match("/home/library/keychains/x").label == "library"
    assert blocked.match("/home/library/cloudstorage/box/state/x").label == "state"


@pytest.mark.parametrize(("path", "blocked"), [
    ("Library", True), ("Library/Preferences/x", True),
    ("Library/Mobile Documents", True),
    ("Library/Mobile Documents/com~apple~TextEdit/x", True),
    ("Library/Mobile Documents/com~apple~CloudDocs", False),
    ("Library/Mobile Documents/com~apple~CloudDocs/x", False),
    ("Library/CloudStorage", True), ("Library/CloudStorage/loose.txt", True),
    ("Library/CloudStorage/Box", True), ("Library/CloudStorage/Box/doc.txt", False),
    ("Library/CloudStoragex/Box/doc.txt", True),
])
def test_p0_cloud_shapes_preserve_a21(tmp_path, path, blocked):
    from agent_host.adapters.tools._path_security import build_blocked_set

    home = tmp_path / "home"
    paths = build_blocked_set(home=home)
    assert (paths.match(str(home / path)) is not None) is blocked


def test_cloud_exception_never_lifts_app_data(tmp_path):
    from agent_host.adapters.tools._path_security import build_blocked_set

    home = tmp_path / "home"
    memory = home / "Library/CloudStorage/Box/private-state/memory"
    paths = build_blocked_set(home=home, memory_root=memory)
    assert paths.match(str(memory / "memory.db"))
    assert paths.match(str(memory.parent / "folders.bin"))
    assert paths.match(str(memory.parent.parent / "ordinary.txt")) is None


def test_explicit_owner_snapshot_replaces_p0_cloud_compatibility(tmp_path):
    from agent_host.adapters.tools._path_security import build_blocked_set

    home = tmp_path / "home"
    blocked = build_blocked_set(home=home)
    assert blocked.lifted == ()  # The P0 compatibility rule is not an owner grant.
    assert blocked.match(str(home / "Library/CloudStorage/Box/doc.txt")) is None
    explicit = blocked.with_lifted([])
    assert explicit.match(str(home / "Library/CloudStorage/Box/doc.txt"))
    selected = explicit.with_lifted([str(home / "Library/CloudStorage/Box")])
    assert selected.match(str(home / "Library/CloudStorage/Box/doc.txt")) is None
    assert selected.match(str(home / "Library/CloudStorage/Other/doc.txt"))
