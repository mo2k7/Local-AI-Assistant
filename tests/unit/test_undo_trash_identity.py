"""Receipt reversals move only the reviewed item, through the files engine's guards."""


# ruff: noqa: F811 -- pytest injects the two shared file fixtures by name.
import errno
import os
from pathlib import Path
from unittest.mock import Mock

import pytest

from agent_host.adapters.tools.files import operation_engine as engine_module
from tests.unit.test_files_plan_undo import files, home  # noqa: F401


def _identity(path: Path) -> tuple[int, int]:
    status = path.lstat()
    return status.st_dev, status.st_ino


def test_undo_trash_records_the_origin_and_preserves_existing_trash(files, home, tmp_path):
    engine = files[0].changes.engine
    journal = engine._operation_journal = Mock()
    target = home / "inbox" / "report"
    target.write_text("copied")
    trash = tmp_path / "Trash"
    trash.mkdir()
    previous = trash / target.name
    previous.write_text("earlier")
    with engine.recording_undo("task-1", "op-1"):
        result = engine._trash_for_undo(target, expect_identity=_identity(target))
    assert previous.read_text() == "earlier"
    assert result.parent == trash and result.read_text() == "copied"
    assert not target.exists()
    engine._journal({"phase": "next"})
    before, after, ordinary = [call.args[0] for call in journal.record.call_args_list]
    assert before["phase"] == "before_mutation" and before["undo_of_task_id"] == "task-1"
    assert after["phase"] == "after_mutation" and after["op_id"] == "op-1"
    assert after["trashed_to"] == str(result)
    assert "undo_of_task_id" not in ordinary and "op_id" not in ordinary


def test_undo_trash_restores_a_replacement_encountered_at_rename(files, home, tmp_path, monkeypatch):
    engine = files[0].changes.engine
    target = home / "inbox" / "copied"
    target.write_text("expected")
    moved = target.with_suffix(".moved")
    rename = engine_module._rename_excl

    def swap_then_rename(parent, name, dest, staged):
        if name == target.name and not moved.exists():
            target.rename(moved)
            target.write_text("different")
        rename(parent, name, dest, staged)

    monkeypatch.setattr(engine_module, "_rename_excl", swap_then_rename)
    with pytest.raises(engine_module.FileChangedError):
        engine._trash_for_undo(target, expect_identity=_identity(target))
    assert target.read_text() == "different" and moved.read_text() == "expected"
    assert not list((tmp_path / "Trash").iterdir())


def test_undo_trash_checks_the_original_tree_after_staging(files, home, tmp_path, monkeypatch):
    engine = files[0].changes.engine
    folder = home / "archive" / "copied"
    folder.mkdir()
    rename = engine_module._rename_excl

    def add_protected_child_then_stage(parent, name, dest, staged):
        if name == folder.name and staged.startswith(engine_module._STAGING_PREFIX):
            (folder / ".envrc").write_text("kept")
        rename(parent, name, dest, staged)

    monkeypatch.setattr(engine_module, "_rename_excl", add_protected_child_then_stage)
    with pytest.raises(engine_module._GuardStop):
        engine._trash_for_undo(folder, expect_identity=_identity(folder))
    assert (folder / ".envrc").read_text() == "kept"
    assert not list((tmp_path / "Trash").iterdir())


def test_receipt_trash_tries_the_local_trash_when_the_home_trash_is_on_another_volume(
        files, home, tmp_path, monkeypatch):
    engine = files[0].changes.engine
    target = home / "archive" / "copied"
    target.write_text("expected")
    rename = engine_module._rename_excl

    def other_volume(parent, name, dest, staged):
        if engine_module._fd_path(dest) == tmp_path / "Trash":
            raise OSError(errno.EXDEV, "different volume")
        rename(parent, name, dest, staged)

    monkeypatch.setattr(engine_module, "_rename_excl", other_volume)
    identity = _identity(target)
    result = engine._trash_for_undo(target, expect_identity=identity)
    assert result.parent == home / ".ai-agent-trash"
    assert _identity(result) == identity and not target.exists()


def test_a_cross_volume_receipt_move_leaves_the_original_in_place(files, home, monkeypatch):
    engine = files[0].changes.engine
    target = home / "archive" / "moved"
    target.write_text("expected")
    original = home / "inbox" / "original"

    def other_volume(*args):
        raise OSError(errno.EXDEV, os.strerror(errno.EXDEV))

    monkeypatch.setattr(engine_module, "_rename_excl", other_volume)
    with pytest.raises(OSError) as refusal:
        engine._apply_move_rename(op_kind="move", src_path=target, dest_path=original,
                                  overwrite_policy_raw="fail", dry_run=False, verify_after=True,
                                  operation_index=0, results=[], expect_identity=_identity(target))
    assert refusal.value.errno == errno.EXDEV
    assert target.read_text() == "expected" and not original.exists()


@pytest.mark.parametrize("action", ["trash", "move", "put_back"])
def test_changed_contents_during_staging_restore_the_item(files, home, tmp_path, monkeypatch, action):
    from agent_host.adapters.tools.files.undo import capture_undo_fingerprint

    engine = files[0].changes.engine
    trash = tmp_path / "Trash"
    trash.mkdir()
    original = home / "inbox" / "report"
    target = (trash if action == "put_back" else home / "archive") / "report"
    target.write_text("copied")
    fingerprint = capture_undo_fingerprint(target, None).fingerprint
    assert fingerprint is not None
    identity = _identity(target)
    rename = engine_module._rename_excl

    def edit_during_staging(parent, name, dest, staged):
        if name == target.name and staged.startswith(engine_module._STAGING_PREFIX):
            with target.open("w") as opened:
                opened.write("edited")
            # Same identity, size and mtime. Only a full content check notices.
            os.utime(target, ns=(fingerprint.mtime_ns, fingerprint.mtime_ns))
        rename(parent, name, dest, staged)

    monkeypatch.setattr(engine_module, "_rename_excl", edit_during_staging)
    with pytest.raises(engine_module.FileChangedError), engine.recording_undo("task", "op", fingerprint):
        if action == "trash":
            engine._trash_for_undo(target, expect_identity=identity)
        elif action == "move":
            engine._apply_move_rename(op_kind="move", src_path=target, dest_path=original,
                                      overwrite_policy_raw="fail", dry_run=False, verify_after=True,
                                      operation_index=0, results=[], expect_identity=identity)
        else:
            engine._put_back_from_trash(target, original, expect_identity=identity)
    assert target.read_text() == "edited" and not original.exists()
    assert engine._undo_origin.get() is None


def test_expired_during_fingerprint_restores_the_staged_copy(files, home, tmp_path):
    engine = files[0].changes.engine
    target = home / "inbox" / "copied"
    target.write_text("kept")

    def expired():
        raise OSError(errno.ETIMEDOUT, "expired")

    with pytest.raises(OSError) as refusal, engine.recording_undo("task", "op", before_commit=expired):
        engine._trash_for_undo(target, expect_identity=_identity(target))
    assert refusal.value.errno == errno.ETIMEDOUT
    assert target.read_text() == "kept" and not list((tmp_path / "Trash").iterdir())


def test_put_back_rejects_a_redirected_trash_even_with_the_same_item(files, home, tmp_path):
    engine = files[0].changes.engine
    trash, other = tmp_path / "Trash", tmp_path / "other"
    other.mkdir()
    trash.symlink_to(other, target_is_directory=True)
    item = other / "report"
    item.write_text("kept")
    original = home / "archive" / "report"
    for candidate in [item, trash / item.name]:
        with pytest.raises(engine_module.FileChangedError):
            engine._put_back_from_trash(candidate, original, expect_identity=_identity(item))
    assert not original.exists() and item.read_text() == "kept"


def test_missing_original_parent_is_never_created_by_receipt_move(files, home):
    engine = files[0].changes.engine
    target = home / "archive" / "copied"
    target.write_text("kept")
    original = home / "gone" / "report"
    with pytest.raises(engine_module._GuardStop):
        engine._apply_move_rename(op_kind="move", src_path=target, dest_path=original,
                                  overwrite_policy_raw="fail", dry_run=False, verify_after=True,
                                  operation_index=0, results=[], expect_identity=_identity(target))
    assert not original.parent.exists() and target.read_text() == "kept"


def test_post_mutation_log_failure_does_not_hide_a_completed_undo(files, home):
    engine = files[0].changes.engine
    journal = engine._operation_journal = Mock()
    target = home / "inbox" / "copied"
    target.write_text("copied")
    journal.record.side_effect = [None, OSError("log full")]
    with engine.recording_undo("task", "op"):
        result = engine._trash_for_undo(target, expect_identity=_identity(target))
    assert result.read_text() == "copied" and not target.exists()


def test_pre_mutation_log_failure_keeps_item(files, home):
    engine = files[0].changes.engine
    engine._operation_journal = Mock()
    engine._operation_journal.record.side_effect = OSError("log full")
    target = home / "inbox" / "copied"
    target.write_text("copied")
    with pytest.raises(OSError), engine.recording_undo("task", "op"):
        engine._trash_for_undo(target, expect_identity=_identity(target))
    assert target.read_text() == "copied"
