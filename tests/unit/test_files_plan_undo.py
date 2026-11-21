"""Undoing an approved plan's changes (an owner's rewind): Phase 2's FileUndoPort, a strict
subset of docs/backend-plan/03 §6.3.2. Real files in temporary folders on this Mac's disk.
"""

from __future__ import annotations

import os
import re
import subprocess
from pathlib import Path

import pytest

from agent_host.adapters.storage.in_memory_plan_store import InMemoryPlanStore
from agent_host.adapters.tools.files.operation_engine import (
    _RENAME_EXCL, FileChangedError, _move_fd_relative, _rename_excl,
)
from agent_host.adapters.tools.files.plugin import FilesPlugin
from agent_host.contracts.types.receipts import UNDO_WINDOW_MS
from agent_host.observability import reset_request_context, set_request_context
from agent_host.tools.executor import ToolExecutor

_REQUEST = "run-" + "c" * 32
_RUN = frozenset({_REQUEST})


@pytest.fixture
def home(tmp_path: Path) -> Path:
    folder = tmp_path / "home"
    (folder / "inbox").mkdir(parents=True)
    (folder / "archive").mkdir()
    return folder


@pytest.fixture
def files(home: Path, tmp_path: Path):
    plugin = FilesPlugin(plan_store=InMemoryPlanStore(), allowed_roots=[home], home=home)
    trash = tmp_path / "Trash"
    plugin.changes.engine._trash_override = lambda: trash
    return plugin, ToolExecutor(plugins=[plugin])


def _apply(files, ops, *, owner_auth: bool = False) -> str:
    plan = files[1].execute("files", {"action": "propose", "ops": ops})["output"]
    changes = files[0].changes
    digest, _request, paths = changes.review_with_paths(plan["plan_id"])
    tokens = set_request_context(correlation_id=None, request_id=_REQUEST, method="prompt")
    try:
        changes.apply({"plan_id": plan["plan_id"]}, approved_digest=digest,
                      approved_owner_auth=owner_auth, approved_paths=paths if owner_auth else frozenset())
    finally:
        reset_request_context(tokens)
    return plan["plan_id"]


def _undo(files, *plan_ids: str, now_ms: int | None = None, request_ids=_RUN, tokens=()):
    import time
    return files[0].changes.undo_since(since_ms=0, tokens=list(tokens), proposed_plans=list(plan_ids),
                                       request_ids=request_ids,
                                       now_ms=now_ms if now_ms is not None else int(time.time() * 1000))


def test_a_move_and_a_rename_go_back_exactly(files, home: Path):
    (home / "inbox/report.txt").write_text("Q3", encoding="utf-8")
    (home / "inbox/notes.md").write_text("n", encoding="utf-8")
    plan = _apply(files, [{"op": "move", "from": str(home / "inbox/report.txt"), "to": str(home / "archive/report.txt")},
                          {"op": "rename", "from": str(home / "inbox/notes.md"), "to": str(home / "inbox/old notes.md")}])
    assert (home / "archive/report.txt").exists() and not (home / "inbox/report.txt").exists()
    results = _undo(files, plan)
    assert [(r.name, r.outcome) for r in results] == [("notes.md", "undone"), ("report.txt", "undone")]
    assert (home / "inbox/report.txt").read_text(encoding="utf-8") == "Q3"
    assert (home / "inbox/notes.md").exists() and not (home / "archive/report.txt").exists()
    assert _undo(files, plan) == []  # undone ops are gone: a second rewind changes nothing


def test_a_copy_goes_to_the_trash_and_a_trashed_item_comes_back(files, home: Path, tmp_path: Path):
    (home / "inbox/a.txt").write_text("a", encoding="utf-8")
    (home / "inbox/b.txt").write_text("b", encoding="utf-8")
    plan = _apply(files, [{"op": "copy", "from": str(home / "inbox/a.txt"), "to": str(home / "archive/a.txt")},
                          {"op": "delete", "from": str(home / "inbox/b.txt")}])
    assert not (home / "inbox/b.txt").exists()
    results = _undo(files, plan)
    assert [r.outcome for r in results] == ["undone", "undone"]
    assert (home / "inbox/b.txt").read_text(encoding="utf-8") == "b"  # put back from the Trash
    assert not (home / "archive/a.txt").exists()                    # the copy went to the Trash
    assert (home / "inbox/a.txt").read_text(encoding="utf-8") == "a"  # the original never moved
    assert (tmp_path / "Trash/a.txt").read_text(encoding="utf-8") == "a"  # never hard-deleted


def test_a_move_that_overwrote_restores_both(files, home: Path):
    (home / "inbox/plan.txt").write_text("new", encoding="utf-8")
    (home / "archive/plan.txt").write_text("old", encoding="utf-8")
    plan = _apply(files, [{"op": "move", "from": str(home / "inbox/plan.txt"), "to": str(home / "archive/plan.txt"),
                           "overwrite_policy": "overwrite"}])
    assert (home / "archive/plan.txt").read_text(encoding="utf-8") == "new"
    assert [r.outcome for r in _undo(files, plan)] == ["undone", "undone"]
    assert (home / "inbox/plan.txt").read_text(encoding="utf-8") == "new"
    assert (home / "archive/plan.txt").read_text(encoding="utf-8") == "old"


def test_an_item_the_owner_changed_is_kept(files, home: Path):
    (home / "inbox/report.txt").write_text("Q3", encoding="utf-8")
    plan = _apply(files, [{"op": "move", "from": str(home / "inbox/report.txt"), "to": str(home / "archive/report.txt")}])
    (home / "archive/report.txt").write_text("Q3 edited by the owner", encoding="utf-8")
    assert [(r.outcome, r.reason) for r in _undo(files, plan)] == [("cant_undo", "changed")]
    assert (home / "archive/report.txt").read_text(encoding="utf-8") == "Q3 edited by the owner"


def test_something_new_in_the_old_place_is_never_replaced(files, home: Path):
    (home / "inbox/report.txt").write_text("Q3", encoding="utf-8")
    plan = _apply(files, [{"op": "move", "from": str(home / "inbox/report.txt"), "to": str(home / "archive/report.txt")}])
    (home / "inbox/report.txt").write_text("a new report", encoding="utf-8")
    assert [(r.outcome, r.reason) for r in _undo(files, plan)] == [("cant_undo", "occupied")]
    assert (home / "inbox/report.txt").read_text(encoding="utf-8") == "a new report"
    assert (home / "archive/report.txt").read_text(encoding="utf-8") == "Q3"


def test_a_broken_link_in_the_original_place_is_occupied(files, home: Path):
    original = home / "inbox/report.txt"
    moved = home / "archive/report.txt"
    original.write_text("original")
    plan = _apply(files, [{"op": "move", "from": str(original), "to": str(moved)}])
    target = original.with_name("other")
    original.symlink_to(target)
    assert [(r.outcome, r.reason) for r in _undo(files, plan)] == [("cant_undo", "occupied")]
    assert original.is_symlink() and not target.exists()
    assert moved.read_text() == "original"


def test_a_folder_that_is_no_longer_writable_is_refused_with_a_reason(files, home: Path, tmp_path: Path):
    (home / "inbox/report.txt").write_text("Q3", encoding="utf-8")
    plan = _apply(files, [{"op": "move", "from": str(home / "inbox/report.txt"), "to": str(home / "archive/report.txt")}])
    # The owner narrows the agent's folders to archive/ only (Read Only elsewhere): the old
    # place is outside what it may change now.
    changes = files[0].changes
    changes.roots = (home / "archive",)
    assert [(r.outcome, r.reason) for r in _undo(files, plan)] == [("cant_undo", "outside_roots")]
    assert (home / "archive/report.txt").exists()


def test_an_old_change_and_a_parent_that_is_gone(files, home: Path):
    (home / "inbox/a.txt").write_text("a", encoding="utf-8")
    plan = _apply(files, [{"op": "move", "from": str(home / "inbox/a.txt"), "to": str(home / "archive/a.txt")}])
    import time
    late = int(time.time() * 1000) + UNDO_WINDOW_MS + 1
    assert [(r.outcome, r.reason) for r in _undo(files, plan, now_ms=late)] == [("cant_undo", "expired")]
    os.rmdir(home / "inbox")  # the old folder was removed: undo doesn't recreate it
    assert [(r.outcome, r.reason) for r in _undo(files, plan)] == [("cant_undo", "changed")]


def test_after_a_restart_each_plan_says_why(files, home: Path):
    (home / "inbox/a.txt").write_text("a", encoding="utf-8")
    plan = _apply(files, [{"op": "move", "from": str(home / "inbox/a.txt"), "to": str(home / "archive/a.txt")}])
    restarted = FilesPlugin(plan_store=InMemoryPlanStore(), allowed_roots=[home], home=home)
    before_restart = restarted.changes.plan_undo.started_ms - 1  # the checkpoint predates it
    results = restarted.changes.undo_since(since_ms=before_restart, tokens=["a-token-from-before"],
                                           proposed_plans=[plan], request_ids=_RUN, now_ms=0)
    assert [(r.outcome, r.reason) for r in results] == [("cant_undo", "restarted"), ("cant_undo", "restarted")]
    # A plan proposed after this backend started that it never applied (the owner denied it)
    # is nothing to undo: no line for it.
    after = restarted.changes.plan_undo.started_ms + 1
    assert restarted.changes.undo_since(since_ms=after, tokens=[], proposed_plans=["plan-never-applied"],
                                        request_ids=_RUN, now_ms=0) == []
    assert (home / "archive/a.txt").exists()


def test_direct_changes_and_plans_are_undone_newest_first_together(files, home: Path):
    (home / "inbox/a.txt").write_text("a", encoding="utf-8")
    plan = _apply(files, [{"op": "move", "from": str(home / "inbox/a.txt"), "to": str(home / "archive/a.txt")}])
    renamed = files[1].execute("files", {"action": "rename", "path": str(home / "archive/a.txt"),
                                         "new_name": "b.txt"})["output"]
    results = _undo(files, plan, tokens=[renamed["undo_token"]])
    # The rename (newest) goes back first, so the plan finds a.txt where it left it.
    assert [(r.name, r.outcome) for r in results] == [("a.txt", "undone"), ("a.txt", "undone")]
    assert (home / "inbox/a.txt").read_text(encoding="utf-8") == "a"
    assert not (home / "archive/b.txt").exists() and not (home / "archive/a.txt").exists()


def test_another_tasks_plan_is_not_this_runs_to_undo(files, home: Path):
    (home / "inbox/a.txt").write_text("a", encoding="utf-8")
    plan = _apply(files, [{"op": "move", "from": str(home / "inbox/a.txt"), "to": str(home / "archive/a.txt")}])
    results = _undo(files, plan, request_ids=frozenset({"run-" + "d" * 32}))
    assert [(r.outcome, r.reason) for r in results] == [("cant_undo", "not_this_run")]
    assert (home / "archive/a.txt").exists()


def test_a_protected_change_approved_with_touch_id_is_not_undone_without_it(files, home: Path):
    (home / "inbox/.envrc").write_text("export A=1", encoding="utf-8")
    plan = _apply(files, [{"op": "move", "from": str(home / "inbox/.envrc"), "to": str(home / "archive/.envrc")}],
                  owner_auth=True)
    assert (home / "archive/.envrc").exists()
    assert [(r.outcome, r.reason) for r in _undo(files, plan)] == [("cant_undo", "blocked")]
    assert (home / "archive/.envrc").exists() and not (home / "inbox/.envrc").exists()


def test_the_move_checks_the_items_identity_right_before_it_renames(tmp_path: Path):
    source = tmp_path / "a.txt"
    source.write_text("a", encoding="utf-8")
    identity = (os.stat(source).st_dev, os.stat(source).st_ino)
    source.unlink()
    source.write_text("a stand-in", encoding="utf-8")  # same name, another item
    with pytest.raises(FileChangedError):
        _move_fd_relative(source, tmp_path / "b.txt", expect_identity=identity)
    assert source.exists() and not (tmp_path / "b.txt").exists()


def test_rename_excl_matches_the_macos_header_and_refuses_an_existing_name(tmp_path: Path):
    try:
        sdk = subprocess.run(["xcrun", "--show-sdk-path"], capture_output=True, text=True, timeout=20,
                             check=True).stdout.strip()
    except (OSError, subprocess.SubprocessError):
        pytest.skip("no macOS SDK here")
    header = (Path(sdk) / "usr/include/sys/stdio.h").read_text(encoding="utf-8")
    match = re.search(r"#define\s+RENAME_EXCL\s+(0x[0-9A-Fa-f]+)", header)
    assert match is not None and int(match.group(1), 16) == _RENAME_EXCL
    (tmp_path / "a").write_text("a", encoding="utf-8")
    (tmp_path / "b").write_text("b", encoding="utf-8")
    fd = os.open(tmp_path, os.O_RDONLY | os.O_DIRECTORY)
    try:
        with pytest.raises(FileExistsError):
            _rename_excl(fd, "a", fd, "b")  # this Mac's real APFS temp folder
    finally:
        os.close(fd)
    assert (tmp_path / "b").read_text(encoding="utf-8") == "b"


class _Clock:
    def __init__(self, now_ms: int) -> None:
        self.now_ms = now_ms

    def __call__(self) -> int:
        return self.now_ms


def _ledger_clock(files) -> _Clock:
    import time

    from agent_host.adapters.tools.files.plan_undo import PlanUndoLedger
    clock = _Clock(int(time.time() * 1000))
    files[0].changes.plan_undo = PlanUndoLedger(clock_ms=clock)
    return clock


def _move(files, home: Path, name: str) -> str:
    (home / f"inbox/{name}").write_text(name, encoding="utf-8")
    return _apply(files, [{"op": "move", "from": str(home / f"inbox/{name}"), "to": str(home / f"archive/{name}")}])


def test_changes_past_their_undo_window_free_their_place_under_the_cap(files, home: Path, monkeypatch):
    # A backend that runs for days: the cap bounds the changes it can still undo, never every
    # change it ever made (before, the 2,000th undoable op since launch made every later plan
    # record "cap", so rewind stopped undoing anything until a restart).
    from agent_host.contracts.types.receipts import ReceiptLimits
    monkeypatch.setattr(ReceiptLimits, "MAX_UNDO_RECORDS", 2)
    clock = _ledger_clock(files)
    _move(files, home, "a.txt")
    _move(files, home, "b.txt")
    clock.now_ms += UNDO_WINDOW_MS + 1  # both are past their window now
    plan = _move(files, home, "c.txt")
    assert [(r.name, r.outcome) for r in _undo(files, plan, now_ms=clock.now_ms)] == [("c.txt", "undone")]


def test_an_undone_change_frees_its_place_under_the_cap(files, home: Path, monkeypatch):
    from agent_host.contracts.types.receipts import ReceiptLimits
    monkeypatch.setattr(ReceiptLimits, "MAX_UNDO_RECORDS", 1)
    clock = _ledger_clock(files)
    first = _move(files, home, "a.txt")
    assert [r.outcome for r in _undo(files, first, now_ms=clock.now_ms)] == ["undone"]
    plan = _move(files, home, "b.txt")
    assert [(r.name, r.outcome) for r in _undo(files, plan, now_ms=clock.now_ms)] == [("b.txt", "undone")]


def test_a_plan_past_its_window_is_let_go_and_a_rewind_still_says_why(files, home: Path):
    clock = _ledger_clock(files)
    old = _move(files, home, "a.txt")
    clock.now_ms += UNDO_WINDOW_MS + 1
    _move(files, home, "b.txt")  # the next apply lets the expired plan go
    ledger = files[0].changes.plan_undo
    assert ledger.plan(old) is None  # its ops are no longer kept in memory
    assert [(r.outcome, r.reason) for r in _undo(files, old, now_ms=clock.now_ms)] == [("cant_undo", "expired")]
    # Another run's expired plan is still not this run's to report.
    other = frozenset({"run-" + "d" * 32})
    assert [(r.outcome, r.reason) for r in _undo(files, old, now_ms=clock.now_ms, request_ids=other)] == [
        ("cant_undo", "not_this_run")]
    assert (home / "archive/a.txt").exists()
