"""M9: every parent is opened without following links, including metadata and undo."""

import pytest

from agent_host.adapters.tools.files import operation_engine as engine
from agent_host.adapters.tools.files.info import file_info
from agent_host.adapters.tools.files.scan import _read_head


@pytest.fixture
def swapped(tmp_path):
    allowed = tmp_path / "allowed"
    secret = tmp_path / "private"
    for folder, value in ((allowed, "ordinary"), (secret, "LOCAL_FIXTURE_SECRET")):
        (folder / "parent/nested").mkdir(parents=True)
        (folder / "parent/nested/a.txt").write_text(value)
    parent = allowed / "parent"
    parent.rename(allowed / "old-parent")
    parent.symlink_to(secret / "parent", target_is_directory=True)
    return allowed, secret


def test_copy_refuses_replaced_source_parent(swapped):
    allowed, secret = swapped
    destination = allowed / "copy.txt"
    with pytest.raises((OSError, ValueError)):
        engine._copy_file_nofollow(allowed / "parent/nested/a.txt", destination)
    assert not destination.exists()
    assert (secret / "parent/nested/a.txt").read_text() == "LOCAL_FIXTURE_SECRET"


def test_copy_refuses_replaced_destination_parent(swapped):
    allowed, secret = swapped
    with pytest.raises((OSError, ValueError)):
        engine._copy_file_nofollow(allowed / "old-parent/nested/a.txt",
                                   allowed / "parent/nested/planted.txt")
    assert not (secret / "parent/nested/planted.txt").exists()


def test_tree_copy_refuses_replaced_source_parent(swapped):
    allowed, _ = swapped
    with pytest.raises((OSError, ValueError)):
        engine._copy_tree_nofollow(allowed / "parent/nested", allowed / "copy")
    assert not (allowed / "copy").exists()


def test_move_or_undo_refuses_replaced_parent(swapped):
    allowed, secret = swapped
    with pytest.raises((OSError, ValueError)):
        engine._move_fd_relative(allowed / "parent/nested/a.txt", allowed / "moved.txt",
                                  lambda *_: None, lambda *_: None, lambda p: p)
    assert not (allowed / "moved.txt").exists()
    assert (secret / "parent/nested/a.txt").exists()


def test_info_refuses_replaced_parent(swapped, monkeypatch):
    from agent_host.adapters.tools.files import info

    called = []
    monkeypatch.setattr(info, "run_bounded", lambda *a, **k: called.append(a) or b"")
    allowed, _ = swapped
    with pytest.raises((OSError, ValueError)):
        file_info(allowed / "parent/nested/a.txt")
    assert not called


def test_scan_head_refuses_replaced_parent(swapped):
    allowed, _ = swapped
    with pytest.raises((OSError, ValueError)):
        _read_head(allowed / "parent/nested/a.txt", 100)


def test_undo_fingerprint_refuses_replaced_parent(swapped):
    from agent_host.adapters.tools.files.undo import fingerprint

    allowed, _ = swapped
    with pytest.raises((OSError, ValueError)):
        fingerprint(allowed / "parent/nested")


def test_nofollow_copy_still_copies_an_ordinary_file(tmp_path):
    source, dest = tmp_path / "source.txt", tmp_path / "dest.txt"
    source.write_text("ordinary")
    source.chmod(0o640)
    engine._copy_file_nofollow(source, dest)
    assert dest.read_text() == "ordinary"
    assert dest.stat().st_mode & 0o777 == 0o640


def test_tree_copy_rechecks_opened_file_type_before_reading(tmp_path, monkeypatch):
    """A FIFO substituted after stat must neither hang nor become an empty copy."""
    import os

    source, dest = tmp_path / "source", tmp_path / "dest"
    source.mkdir()
    item = source / "a.txt"
    item.write_text("ordinary")
    original_open = os.open
    seen_flags = []

    def swap_before_open(path, flags, *args, **kwargs):
        if path == "a.txt" and kwargs.get("dir_fd") is not None and not flags & os.O_CREAT:
            item.unlink()
            os.mkfifo(item)
            seen_flags.append(flags)
            # Keep the unfixed implementation's RED run from blocking on the FIFO.
            flags |= os.O_NONBLOCK
        return original_open(path, flags, *args, **kwargs)

    monkeypatch.setattr(engine.os, "open", swap_before_open)
    with pytest.raises(ValueError, match="regular file"):
        engine._copy_tree_nofollow(source, dest)
    assert seen_flags and seen_flags[0] & os.O_NONBLOCK
    assert not (dest / "a.txt").exists()


@pytest.mark.asyncio
async def test_finder_refuses_metadata_after_parent_swap(tmp_path, monkeypatch):
    from agent_host.adapters.tools.files import find

    root, outside = tmp_path / "root", tmp_path / "outside"
    (root / "parent").mkdir(parents=True)
    outside.mkdir()
    (root / "parent/report.txt").write_text("ordinary")
    (outside / "report.txt").write_text("LOCAL_FIXTURE_SECRET")

    class Spotlight:
        async def query(self, *_):
            return [root / "parent/report.txt"]

    class Scanner:
        async def query(self, *_, **kwargs):
            return []

    normalize = find.normalize_user_path

    def checked_then_swapped(*args, **kwargs):
        result = normalize(*args, **kwargs)
        (root / "parent").rename(root / "old")
        (root / "parent").symlink_to(outside, target_is_directory=True)
        return result

    monkeypatch.setattr(find, "normalize_user_path", checked_then_swapped)
    result = await find.FileFinder([root], spotlight=Spotlight(), scanner=Scanner()).find(
        {"query": "report"})
    assert result["results"] == []


@pytest.mark.asyncio
@pytest.mark.parametrize("swap_after_open", [False, True])
async def test_scanner_never_lists_a_replaced_private_directory(tmp_path, monkeypatch, swap_after_open):
    import os

    from agent_host.adapters.tools._path_security import build_blocked_set
    from agent_host.adapters.tools.files.scan import FileScanner

    home = tmp_path / "home"
    root, secret = home / "Documents", home / ".ssh"
    for folder in (root, secret):
        folder.mkdir(parents=True)
        (folder / "report.txt").write_text("ordinary" if folder == root else "LOCAL_FIXTURE_SECRET")
    scanner = FileScanner([root], blocked=build_blocked_set(home=home))
    swapped = False

    def swap():
        nonlocal swapped
        if not swapped:
            root.rename(home / "old")
            root.symlink_to(secret, target_is_directory=True)
            swapped = True

    if swap_after_open:
        scandir = os.scandir

        def listing(path):
            result = scandir(path)
            actual = engine._fd_path(path) if isinstance(path, int) else path
            if str(actual) == str(root):
                swap()
            return result

        monkeypatch.setattr(os, "scandir", listing)
    else:
        def targets(_):
            swap()
            return [(root, set())]

        monkeypatch.setattr(scanner, "_ordered_walk_targets", targets)
    result = await scanner.query("report", limit=10, include_hidden=True)
    assert swapped
    assert result == []


@pytest.mark.parametrize("action", ["copy", "create_folder"])
def test_parent_swap_before_mutation_never_creates_outside_roots(tmp_path, action):
    from agent_host.adapters.storage.in_memory_plan_store import InMemoryPlanStore
    from agent_host.adapters.tools.files import FilesPlugin
    from agent_host.contracts.types.result import Failure

    allowed, outside = tmp_path / "allowed", tmp_path / "outside"
    (allowed / "parent/nested").mkdir(parents=True)
    (outside / "nested").mkdir(parents=True)
    source = allowed / "safe.txt"
    source.write_text("ordinary")

    class Journal:
        def record(self, event):
            if event.get("phase") == "before_mutation":
                (allowed / "parent").rename(allowed / "old-parent")
                (allowed / "parent").symlink_to(outside, target_is_directory=True)

    plugin = FilesPlugin(allowed_roots=[allowed], plan_store=InMemoryPlanStore(),
                         operation_journal=Journal())
    if action == "create_folder":
        result = plugin.execute({"action": action, "path": str(allowed / "parent/nested/new")})
        assert isinstance(result, Failure)
    else:
        with pytest.raises((OSError, ValueError)):
            plugin.changes.engine._apply_copy(src_path=source,
                dest_path=allowed / "parent/nested/new/copy.txt", overwrite_policy_raw="fail",
                dry_run=False, verify_after=True, operation_index=0, results=[])
    assert not (outside / "nested/new").exists()
    assert source.read_text() == "ordinary"
