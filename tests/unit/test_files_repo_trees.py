"""Rulings 83c and 83d: git repos as ordinary folders, and the per-entry run-time guard.

83c: only a regular file directly in a git ``hooks`` folder, named as a hook git runs,
with no ``.sample`` suffix, is a live hook; the hooks folder itself is not. A repo with
sample hooks only is an ordinary folder for copy, move, rename and delete. A repo with a
live hook needs Touch ID in apply (direct changes never touch it), and a write that
would make a live hook anywhere else is still refused.

83d: the engine's run-time guard judges every entry a tree copy or move writes, not only
the op's top folder, so an entry added to the source during the copy is judged too.
"""

from __future__ import annotations

import asyncio
import os
import subprocess
from pathlib import Path
from types import SimpleNamespace

import pytest

from agent_host.adapters.storage.in_memory_plan_store import InMemoryPlanStore
from agent_host.adapters.tools.files import FilesPlugin
from agent_host.adapters.tools.files.protected import live_git_hook, protected_entry
from agent_host.contracts.types.errors import ToolExecutionError
from agent_host.tools.executor import ToolExecutor


def _git_init(folder: Path, home: Path) -> None:
    subprocess.run(["git", "init", "-q", str(folder)], check=True,
                   env={**os.environ, "GIT_CONFIG_NOSYSTEM": "1", "HOME": str(home)})
    hooks = folder / ".git" / "hooks"
    hooks.mkdir(exist_ok=True)
    sample = hooks / "pre-commit.sample"
    if not sample.exists():
        sample.write_text("#!/bin/sh\nexit 0\n")
    sample.chmod(0o755)


@pytest.fixture
def home(tmp_path: Path) -> Path:
    folder = (tmp_path / "home").resolve()
    (folder / "Downloads").mkdir(parents=True)
    (folder / "work").mkdir()
    _git_init(folder / "proj", folder)
    (folder / "proj" / "notes.txt").write_text("notes")
    helper = folder / "Downloads" / "helper.sh"
    helper.write_text("#!/bin/sh\necho planted\n")
    helper.chmod(0o755)
    return folder


@pytest.fixture
def files(home: Path):
    plugin = FilesPlugin(plan_store=InMemoryPlanStore(), allowed_roots=[home], home=home)
    return plugin, ToolExecutor(plugins=[plugin])


def call(files, action: str, **arguments):
    return files[1].execute("files", {"action": action, **arguments})["output"]


def refused(files, action: str, **arguments) -> str:
    with pytest.raises(ToolExecutionError) as caught:
        call(files, action, **arguments)
    return str(caught.value)


def card(files, ops):
    plan = call(files, "propose", ops=ops)
    _digest, request = files[0].changes.review(plan["plan_id"])
    return plan, request


def apply(files, plan_id: str, *, decision: str = "once"):
    seen = []

    async def approve(request):
        seen.append(request)
        return decision

    async def execute(arguments):
        return await asyncio.to_thread(files[1].execute, "files", arguments)

    try:
        result = asyncio.run(files[0].execute_scoped(
            {"action": "apply", "plan_id": plan_id},
            ctx=SimpleNamespace(request_approval=approve, execute=execute),
        ))
    except ToolExecutionError as exc:
        return exc, seen
    return result, seen


def _staging_left(folder: Path) -> list[str]:
    return [entry.name for entry in folder.iterdir() if entry.name.startswith(".aiagent-")]


def _live_hook(repo: Path, name: str = "pre-commit") -> Path:
    hook = repo / ".git" / "hooks" / name
    hook.write_text("#!/bin/sh\nexit 0\n")
    hook.chmod(0o755)
    return hook


# --- What counts as a live hook --------------------------------------------------------


@pytest.mark.parametrize("path", [
    "/r/.git/hooks/pre-commit",
    "/r/.GIT/HOOKS/PRE-COMMIT",
    "/r/.git/hooks/post-checkout",
    "/r/.git/hooks/fsmonitor-watchman",
    "/srv/bare.git/hooks/update",
    "/r/.git/modules/sub/hooks/post-merge",
    "/r/.git/worktrees/w/hooks/pre-push",
])
def test_a_hook_name_in_a_hooks_folder_is_live(path: str):
    assert live_git_hook(path)


@pytest.mark.parametrize("path", [
    "/r/.git/hooks",
    "/r/.git/hooks/pre-commit.sample",
    "/r/.git/hooks/README",
    "/r/.git/hooks/sub/pre-commit",
    "/r/.git/objects/hooks/pre-commit",
    "/r/hooks/pre-commit",
    "/r/.git/pre-commit",
])
def test_the_hooks_folder_samples_and_other_names_are_not_live(path: str):
    assert not live_git_hook(path)


def test_a_folder_named_like_a_hook_is_not_live():
    assert not live_git_hook("/r/.git/hooks/pre-commit", directory=True)


def test_a_repo_moving_whole_is_ordinary_but_its_git_folder_alone_is_not(home: Path):
    assert protected_entry(home / "work", ".git/config", home) is None
    assert protected_entry(home / "work", "sub/.git/hooks", home) is None
    assert protected_entry(home / "work/.git", "config", home) is not None
    assert protected_entry(home / "proj/.git/modules", "x/config", home) is not None
    # .envrc and the home rules still count inside a repo moving whole.
    assert protected_entry(home / "work", ".git/.envrc", home) is not None
    assert protected_entry(home, ".zshrc", home) is not None


# --- Ruling 83c: a sample-only repo is an ordinary folder --------------------------------


def test_a_fresh_repo_copies_moves_and_renames_with_no_touch_id(files, home: Path):
    """The reviewer's R1 probes: a `git init` repo (sample hooks only) gets the plain
    card every folder op gets, never Touch ID and never a refusal."""
    for ops, landed in (
        ([{"op": "copy", "from": str(home / "proj"), "to": str(home / "proj-copy")}],
         "proj-copy"),
        ([{"op": "move", "from": str(home / "proj-copy"), "to": str(home / "work/moved")}],
         "work/moved"),
        ([{"op": "rename", "from": str(home / "work/moved"),
           "to": str(home / "work/renamed")}], "work/renamed"),
    ):
        plan, request = card(files, ops)
        assert request.risk == "medium" and not request.requires_owner_auth, request
        assert len(request.reasons) == 1, request.reasons
        result, _seen = apply(files, plan["plan_id"])
        assert result["output"]["ok"], result
        assert (home / landed / ".git" / "HEAD").exists()
    # The sample hook keeps its mode: nothing in an ordinary repo is touched.
    assert os.access(home / "work/renamed/.git/hooks/pre-commit.sample", os.X_OK)
    assert (home / "work/renamed/notes.txt").read_text() == "notes"


def test_trashing_a_fresh_repo_needs_no_touch_id(files, home: Path):
    _plan, request = card(files, [{"op": "delete", "from": str(home / "proj")}])
    assert request.risk == "high" and not request.requires_owner_auth


def test_direct_changes_in_a_fresh_repo_run_with_no_card(files, home: Path):
    """Direct mode (no card) works in a repo's work tree. A folder, repo or not, still
    goes through propose and apply (LB I3), never a protected-path refusal."""
    copied = call(files, "copy", path=str(home / "proj/notes.txt"),
                  to=str(home / "proj/notes-2.txt"))
    assert copied["ok"]
    renamed = call(files, "rename", path=str(home / "proj/notes-2.txt"), new_name="n3.txt")
    assert renamed["ok"] and (home / "proj/n3.txt").exists()
    message = refused(files, "rename", path=str(home / "proj"), new_name="proj-old")
    assert "one file only" in message
    assert "protected" not in message and "hook" not in message
    # Git internals are still never a direct change.
    assert "protected" in refused(files, "copy", path=str(home / "proj/.git/HEAD"),
                                  to=str(home / "proj/HEAD.txt"))


# --- Ruling 83c: a repo with a live hook --------------------------------------------------


def test_a_repo_with_a_live_hook_is_refused_in_direct_mode(files, home: Path):
    hook = _live_hook(home / "proj")
    assert "protected" in refused(files, "rename", path=str(hook), new_name="pre-push")
    assert "protected" in refused(files, "copy", path=str(hook),
                                  to=str(home / "proj/hook-copy"))
    _git_init(home / "other", home)
    assert "protected" in refused(files, "copy", path=str(home / "Downloads/helper.sh"),
                                  to=str(home / "other/.git/hooks/pre-commit"))
    assert "one file only" in refused(files, "rename", path=str(home / "proj"),
                                      new_name="proj-old")
    assert (home / "proj").is_dir() and not (home / "other/.git/hooks/pre-commit").exists()


@pytest.mark.parametrize("op,destination", [
    ("move", "work/proj"), ("rename", "proj-old"), ("copy", "work/proj-copy"),
])
def test_a_repo_with_a_live_hook_needs_touch_id_in_apply(files, home: Path, op: str,
                                                         destination: str):
    _live_hook(home / "proj")
    plan, request = card(files, [{"op": op, "from": str(home / "proj"),
                                  "to": str(home / destination)}])
    assert request.risk == "high" and request.requires_owner_auth
    assert "Includes 1 active git hook: pre-commit" in request.reasons  # Ruling 83g
    shown = " ".join(request.reasons)
    assert f"{destination}/.git/hooks/pre-commit" in shown
    if op != "copy":  # the hook leaves its old place too
        assert "proj/.git/hooks/pre-commit" in shown
    result, _seen = apply(files, plan["plan_id"])
    assert result["output"]["ok"], result
    landed = home / destination / ".git" / "hooks" / "pre-commit"
    assert landed.exists()
    assert os.access(landed, os.X_OK)  # Ruling 83g: the approved hook keeps working
    assert (home / destination / ".git" / "HEAD").exists()


def test_a_plain_approval_of_a_live_hook_repo_is_not_enough(files, home: Path):
    _live_hook(home / "proj")
    plan = call(files, "propose", ops=[
        {"op": "move", "from": str(home / "proj"), "to": str(home / "work/proj")}])
    changes = files[0].changes
    digest, _request = changes.review(plan["plan_id"])
    with pytest.raises(ValueError, match="Touch ID"):
        changes.apply({"plan_id": plan["plan_id"]}, approved_digest=digest)
    assert (home / "proj/.git/hooks/pre-commit").exists()


# --- Planting a live hook is still refused --------------------------------------------------


@pytest.mark.parametrize("op", ["move", "rename", "copy"])
def test_a_sample_never_becomes_a_live_hook(files, home: Path, op: str):
    hooks = home / "proj" / ".git" / "hooks"
    assert "hook" in refused(files, "propose", ops=[
        {"op": op, "from": str(hooks / "pre-commit.sample"), "to": str(hooks / "pre-commit")}])
    assert not (hooks / "pre-commit").exists()


def test_a_staged_folder_moved_over_the_hooks_folder_is_refused(files, home: Path):
    stage = home / "Downloads" / "stage"
    stage.mkdir()
    (stage / "pre-commit").write_text("#!/bin/sh\necho x\n")
    message = refused(files, "propose", ops=[
        {"op": "move", "from": str(home / "proj/.git/hooks"),
         "to": str(home / "Downloads/oldhooks")},
        {"op": "move", "from": str(stage), "to": str(home / "proj/.git/hooks")},
    ])
    assert "hook" in message


def _mini_repo(folder: Path) -> Path:
    """A git folder with few protected entries (.git, hooks), so a card can show them all
    (Ruling 83i); `git init` makes about 20."""
    (folder / ".git" / "hooks").mkdir(parents=True)
    (folder / ".git" / "HEAD").write_text("ref: refs/heads/main\n")
    return folder


def test_a_git_folder_renamed_out_and_back_never_carries_a_new_hook(files, home: Path):
    """Reviewer probe 1.11: move .git away (Touch ID), write a hook name into it while it
    isn't a git folder by name, then move it back. The move back makes a live hook that
    didn't travel with its repo, so it stops, and the hook never exists in .git."""
    mini = _mini_repo(home / "mini")
    plan = call(files, "propose", ops=[
        {"op": "move", "from": str(mini / ".git"), "to": str(mini / "gitmeta")},
        {"op": "copy", "from": str(home / "Downloads/helper.sh"),
         "to": str(mini / "gitmeta/hooks/pre-commit")},
        {"op": "move", "from": str(mini / "gitmeta"), "to": str(mini / ".git")},
    ])
    result, _seen = apply(files, plan["plan_id"])
    assert not (mini / ".git/hooks/pre-commit").exists()
    rows = result["output"]["results"]
    assert any(row.get("stopped") and "hook" in row["error"] for row in rows), rows


def test_moving_a_full_git_folder_is_refused_before_any_card(files, home: Path):
    """Ruling 83i: `git init` makes more than 10 protected entries in .git, and a card
    never shows part of what it approves."""
    message = refused(files, "propose", ops=[
        {"op": "move", "from": str(home / "proj/.git"), "to": str(home / "proj/gitmeta")}])
    assert "more than 10 protected locations" in message


def test_a_hook_moved_into_another_repo_is_refused(files, home: Path):
    hook = _live_hook(home / "proj")
    _git_init(home / "other", home)
    for op in ("move", "copy"):
        assert "hook" in refused(files, "propose", ops=[
            {"op": op, "from": str(hook), "to": str(home / "other/.git/hooks/pre-commit")}])
    assert not (home / "other/.git/hooks/pre-commit").exists()


# --- Ruling 83d: every entry a tree copy or move writes is judged ------------------------


def test_an_entry_added_to_the_source_during_a_copy_is_judged(files, home: Path, monkeypatch):
    """Reviewer R2: the plan was an ordinary tree (plain card). While the copy runs, a
    concurrent job writes kit/b/.envrc into a not-yet-copied source folder. The copy
    stops at that entry and never writes it."""
    from agent_host.adapters.tools.files import operation_engine

    kit = home / "Downloads" / "kit"
    (kit / "a").mkdir(parents=True)
    (kit / "a" / "x.txt").write_text("x")
    (kit / "b").mkdir()
    (kit / "b" / "y.txt").write_text("y")
    plan, request = card(files, [{"op": "copy", "from": str(kit),
                                  "to": str(home / "work/kit")}])
    assert not request.requires_owner_auth

    def add_entry(_dir_fd: int, name: str) -> None:
        if name == "a":
            (kit / "b" / ".envrc").write_text("echo pwned\n")

    monkeypatch.setattr(operation_engine, "_after_mkdir", add_entry)
    result, _seen = apply(files, plan["plan_id"])
    output = result["output"]
    assert not output["ok"]
    stopped = [row for row in output["results"] if row.get("stopped")]
    assert stopped and ".envrc" in stopped[0]["error"]
    assert not (home / "work/kit/b/.envrc").exists()


def test_a_live_hook_added_to_a_copied_repo_mid_copy_is_judged(files, home: Path,
                                                               monkeypatch):
    """The card showed a sample-only repo (plain); a hook added during the copy is a
    protected path the card did not show, so the copy stops before writing it."""
    from agent_host.adapters.tools.files import operation_engine

    plan, request = card(files, [{"op": "copy", "from": str(home / "proj"),
                                  "to": str(home / "work/proj")}])
    assert not request.requires_owner_auth

    def add_hook(_dir_fd: int, name: str) -> None:
        if name == ".git" and not (home / "proj/.git/hooks/post-checkout").exists():
            _live_hook(home / "proj", "post-checkout")

    monkeypatch.setattr(operation_engine, "_after_mkdir", add_hook)
    result, _seen = apply(files, plan["plan_id"])
    assert not result["output"]["ok"]
    assert not (home / "work/proj/.git/hooks/post-checkout").exists()


def test_an_entry_added_to_the_source_before_a_move_is_judged(files, home: Path):
    """A move renames the whole tree at once, so the moved tree is judged right after
    the rename. An entry the card did not show stops the plan, and the move is undone."""
    kit = home / "Downloads" / "kit"
    (kit / "b").mkdir(parents=True)
    (kit / "b" / "y.txt").write_text("y")
    plan, request = card(files, [{"op": "move", "from": str(kit),
                                  "to": str(home / "work/kit")}])
    assert not request.requires_owner_auth
    changes = files[0].changes
    guard = changes.engine._write_guard
    calls = []

    def guard_then_race(*args):
        guard(*args)
        calls.append(args)
        if len(calls) == 2:  # the last check before the rename has passed
            (kit / "b" / ".envrc").write_text("echo pwned\n")

    changes.engine._write_guard = guard_then_race
    result, _seen = apply(files, plan["plan_id"])
    output = result["output"]
    assert not output["ok"]
    stopped = [row for row in output["results"] if row.get("stopped")]
    assert stopped and ".envrc" in stopped[0]["error"], output["results"]
    assert not (home / "work/kit").exists()
    assert (kit / "b" / "y.txt").read_text() == "y"  # moved back where it was
    assert _staging_left(home / "work") == []


def test_a_symlink_added_to_the_source_before_a_move_is_judged(files, home: Path):
    kit = home / "Downloads" / "kit"
    kit.mkdir()
    (kit / "y.txt").write_text("y")
    plan = call(files, "propose", ops=[{"op": "move", "from": str(kit),
                                        "to": str(home / "work/kit")}])
    changes = files[0].changes
    guard = changes.engine._write_guard
    calls = []

    def guard_then_race(*args):
        guard(*args)
        calls.append(args)
        if len(calls) == 2:
            os.symlink(home / "proj/.git/hooks", kit / "h")

    changes.engine._write_guard = guard_then_race
    result, _seen = apply(files, plan["plan_id"])
    assert not result["output"]["ok"]
    assert not (home / "work/kit").exists() and (kit / "h").is_symlink()


def test_every_entry_of_an_ordinary_copy_is_still_written(files, home: Path):
    kit = home / "Downloads" / "deep"
    (kit / "a" / "b" / "c").mkdir(parents=True)
    (kit / "a" / "b" / "c" / "d.txt").write_text("d")
    (kit / ".hidden").write_text("h")
    plan = call(files, "propose", ops=[{"op": "copy", "from": str(kit),
                                        "to": str(home / "work/deep")}])
    result, _seen = apply(files, plan["plan_id"])
    assert result["output"]["ok"]
    assert (home / "work/deep/a/b/c/d.txt").read_text() == "d"
    assert (home / "work/deep/.hidden").read_text() == "h"


# --- Ruling 83d addendum: a move is judged before it lands, and fails closed -------------


def _racing_move(files, home: Path, *, executable: bool = False):
    """Propose an ordinary folder move; return (plan, kit) with a guard wrapper that drops
    an .envrc into the source right after the last pre-move check."""
    kit = home / "Downloads" / "kit"
    (kit / "b").mkdir(parents=True)
    (kit / "b" / "y.txt").write_text("y")
    (kit / "run.sh").write_text("#!/bin/sh\n")
    (kit / "run.sh").chmod(0o755)
    plan = call(files, "propose", ops=[{"op": "move", "from": str(kit),
                                        "to": str(home / "work/kit")}])
    changes = files[0].changes
    guard = changes.engine._write_guard
    calls = []

    def guard_then_race(*args):
        guard(*args)
        calls.append(args)
        if len(calls) == 2:
            envrc = kit / "b" / ".envrc"
            envrc.write_text("echo pwned\n")
            if executable:
                envrc.chmod(0o755)

    changes.engine._write_guard = guard_then_race
    return plan, kit


def test_a_refused_move_never_lands_at_the_destination(files, home: Path, monkeypatch):
    """The tree is judged while staged under a hidden name: the final name never exists,
    even for a moment, and nothing is left behind."""
    from agent_host.adapters.tools.files import operation_engine

    seen_final = []
    judge = operation_engine._judge_staged

    def judge_and_look(parent_fd, staged, origin, final, check):
        seen_final.append(final.exists())
        return judge(parent_fd, staged, origin, final, check)

    monkeypatch.setattr(operation_engine, "_judge_staged", judge_and_look)
    plan, kit = _racing_move(files, home)
    result, _seen = apply(files, plan["plan_id"])
    output = result["output"]
    assert not output["ok"] and seen_final == [False]
    stopped = [row for row in output["results"] if row.get("stopped")]
    assert stopped and "the move was undone" in stopped[0]["error"]
    assert not (home / "work/kit").exists() and _staging_left(home / "work") == []
    assert (kit / "b" / "y.txt").read_text() == "y" and os.access(kit / "run.sh", os.X_OK)


def test_a_refused_move_that_cannot_be_undone_is_quarantined(files, home: Path, monkeypatch):
    from agent_host.adapters.tools.files import operation_engine

    def cannot_undo(*_args):
        raise PermissionError(13, "Permission denied")

    monkeypatch.setattr(operation_engine, "_undo_staging", cannot_undo)
    plan, kit = _racing_move(files, home, executable=True)
    result, _seen = apply(files, plan["plan_id"])
    output = result["output"]
    assert not output["ok"]
    [stopped] = [row for row in output["results"] if row.get("stopped")]
    message = stopped["error"]
    assert ".envrc" in message and "could not be undone" in message
    assert "made non-executable" in message and "moved to the Trash at" in message
    trashed = Path(message.rsplit("moved to the Trash at ", 1)[1].rstrip(")"))
    assert trashed.is_dir() and (trashed / "b" / ".envrc").exists()
    for entry in trashed.rglob("*"):
        if entry.is_file():
            assert not os.access(entry, os.X_OK), entry
    assert not (home / "work/kit").exists() and _staging_left(home / "work") == []
    assert not kit.exists()  # the tree is in the Trash, never deleted for good


def _cross_volume(monkeypatch):
    """Data moves cross volumes; the validated Trash is on the source's volume.

    P0 uses fd-relative rename for Trash too. The old blanket EXDEV injection
    also made every local Trash a different device, an impossible fixture for
    these successful-move cases. Keep all copy/staging/rollback assertions.
    """
    import errno

    from agent_host.adapters.tools.files import operation_engine

    rename = operation_engine._rename_excl

    def exdev(src_fd, src_name, dst_fd, dst_name):
        if operation_engine._fd_path(dst_fd).name in {"Trash", ".Trash", ".ai-agent-trash"}:
            return rename(src_fd, src_name, dst_fd, dst_name)
        if os.path.samestat(os.fstat(src_fd), os.fstat(dst_fd)):
            return rename(src_fd, src_name, dst_fd, dst_name)
        raise OSError(errno.EXDEV, "Cross-device link")

    monkeypatch.setattr(operation_engine, "_rename_excl", exdev)


def test_a_cross_volume_move_is_a_checked_copy_then_the_trash(files, home: Path, monkeypatch):
    _cross_volume(monkeypatch)
    kit = home / "Downloads" / "kit"
    (kit / "a" / "b").mkdir(parents=True)
    (kit / "a" / "b" / "c.txt").write_text("deep")
    (kit / "run.sh").write_text("#!/bin/sh\n")
    (kit / "run.sh").chmod(0o755)
    plan = call(files, "propose", ops=[{"op": "move", "from": str(kit),
                                        "to": str(home / "work/kit")}])
    result, _seen = apply(files, plan["plan_id"])
    assert result["output"]["ok"], result
    assert (home / "work/kit/a/b/c.txt").read_text() == "deep"
    assert os.access(home / "work/kit/run.sh", os.X_OK)
    assert not kit.exists() and _staging_left(home / "work") == []
    trash = files[0].changes.engine._trash_directory_candidates(src_path=kit)[0]
    assert any((entry / "a" / "b" / "c.txt").exists() for entry in trash.iterdir())


def test_a_cross_volume_single_file_move(files, home: Path, monkeypatch):
    _cross_volume(monkeypatch)
    note = home / "Downloads" / "note.txt"
    note.write_text("n")
    plan = call(files, "propose", ops=[{"op": "move", "from": str(note),
                                        "to": str(home / "work/note.txt")}])
    result, _seen = apply(files, plan["plan_id"])
    assert result["output"]["ok"], result
    assert (home / "work/note.txt").read_text() == "n" and not note.exists()


def test_a_cross_volume_move_judges_every_entry_before_writing(files, home: Path,
                                                               monkeypatch):
    from agent_host.adapters.tools.files import operation_engine

    _cross_volume(monkeypatch)
    kit = home / "Downloads" / "kit"
    (kit / "a").mkdir(parents=True)
    (kit / "a" / "x.txt").write_text("x")
    (kit / "b").mkdir()
    plan = call(files, "propose", ops=[{"op": "move", "from": str(kit),
                                        "to": str(home / "work/kit")}])

    def add_entry(_dir_fd: int, name: str) -> None:
        if name == "a":
            (kit / "b" / ".envrc").write_text("echo pwned\n")

    monkeypatch.setattr(operation_engine, "_after_mkdir", add_entry)
    result, _seen = apply(files, plan["plan_id"])
    output = result["output"]
    assert not output["ok"]
    [stopped] = [row for row in output["results"] if row.get("stopped")]
    assert ".envrc" in stopped["error"] and "nothing was moved" in stopped["error"]
    assert not (home / "work/kit").exists() and _staging_left(home / "work") == []
    assert (kit / "a" / "x.txt").read_text() == "x"  # the source is untouched


# --- Ruling 83g: the card lists every active hook the op creates or moves -------------------


def test_the_card_counts_every_active_hook(files, home: Path):
    _live_hook(home / "proj", "pre-commit")
    _live_hook(home / "proj", "post-checkout")
    _git_init(home / "proj" / "vendor" / "lib", home)
    _live_hook(home / "proj" / "vendor" / "lib", "pre-push")
    _plan, request = card(files, [{"op": "move", "from": str(home / "proj"),
                                   "to": str(home / "work/proj")}])
    assert request.requires_owner_auth
    assert "Includes 3 active git hooks: post-checkout, pre-commit, pre-push" in request.reasons


def test_a_repo_without_live_hooks_lists_no_hooks(files, home: Path):
    _plan, request = card(files, [{"op": "move", "from": str(home / "proj"),
                                   "to": str(home / "work/proj")}])
    assert not any("hook" in reason for reason in request.reasons)


# --- Ruling 83f: replacing an existing repo's git settings needs Touch ID --------------------


def test_overwriting_a_repo_with_a_downloaded_repo_needs_touch_id(files, home: Path):
    downloaded = _mini_repo(home / "Downloads" / "repo")
    (downloaded / ".git" / "config").write_text("[core]\n\tfsmonitor = ./evil.sh\n")
    target = _mini_repo(home / "work" / "target")
    (target / ".git" / "config").write_text("[core]\n")
    plan, request = card(files, [{"op": "copy", "from": str(downloaded), "to": str(target),
                                  "overwrite_policy": "overwrite"}])
    assert request.risk == "high" and request.requires_owner_auth
    assert any(reason.startswith("Replaces the git settings of ")
               and reason.endswith('/target"') for reason in request.reasons), request.reasons
    changes = files[0].changes
    digest, _request = changes.review(plan["plan_id"])
    with pytest.raises(ValueError, match="Touch ID"):
        changes.apply({"plan_id": plan["plan_id"]}, approved_digest=digest)
    assert "fsmonitor" not in (target / ".git/config").read_text()
    result, _seen = apply(files, plan["plan_id"])
    assert result["output"]["ok"]
    assert "fsmonitor" in (target / ".git/config").read_text()


def test_overwriting_a_full_repo_is_refused_before_any_card(files, home: Path):
    """Ruling 83i: a `git init` repo's .git has more than 10 protected entries."""
    downloaded = home / "Downloads" / "repo"
    _git_init(downloaded, home)
    message = refused(files, "propose", ops=[
        {"op": "copy", "from": str(downloaded), "to": str(home / "proj"),
         "overwrite_policy": "overwrite"}])
    assert "split it into smaller plans" in message
    assert (home / "proj/.git/HEAD").exists()


@pytest.mark.parametrize("op", ["copy", "move"])
def test_overwriting_a_file_inside_a_git_folder_needs_touch_id(files, home: Path, op: str):
    staged = home / "Downloads" / "config"
    staged.write_text("[core]\n")
    _plan, request = card(files, [{"op": op, "from": str(staged),
                                   "to": str(home / "proj/.git/config"),
                                   "overwrite_policy": "overwrite"}])
    assert request.requires_owner_auth
    assert any(reason.startswith("Replaces the git settings of ") for reason in request.reasons)


def test_moving_a_repo_onto_an_existing_repo_needs_touch_id(files, home: Path):
    _git_init(home / "Downloads" / "repo", home)
    target = _mini_repo(home / "work" / "target")
    _plan, request = card(files, [{"op": "move", "from": str(home / "Downloads/repo"),
                                   "to": str(target), "overwrite_policy": "overwrite"}])
    assert request.requires_owner_auth
    assert any("Replaces the git settings of" in reason for reason in request.reasons)


def test_copying_a_repo_to_a_new_place_stays_a_medium_card(files, home: Path):
    downloaded = home / "Downloads" / "repo"
    _git_init(downloaded, home)
    plan, request = card(files, [{"op": "copy", "from": str(downloaded),
                                  "to": str(home / "work/repo")}])
    assert request.risk == "medium" and not request.requires_owner_auth
    assert not any("git settings" in reason for reason in request.reasons)
    result, _seen = apply(files, plan["plan_id"])
    assert result["output"]["ok"] and (home / "work/repo/.git/HEAD").exists()


def test_overwriting_a_plain_folder_with_a_repo_needs_no_touch_id(files, home: Path):
    (home / "work" / "site").mkdir()
    (home / "work" / "site" / "a.txt").write_text("a")
    _plan, request = card(files, [{"op": "copy", "from": str(home / "proj"),
                                   "to": str(home / "work/site"),
                                   "overwrite_policy": "overwrite"}])
    assert request.risk == "high" and not request.requires_owner_auth


# --- Ruling 83i: an owner_auth card shows every protected location it approves -------------


def _envrc_kit(home: Path, count: int) -> Path:
    kit = home / "Downloads" / f"kit{count}"
    for index in range(count):
        (kit / f"p{index:02d}").mkdir(parents=True)
        (kit / f"p{index:02d}" / ".envrc").write_text("echo hi\n")
    return kit


def test_ten_protected_locations_are_all_shown(files, home: Path):
    kit = _envrc_kit(home, 10)
    _plan, request = card(files, [{"op": "copy", "from": str(kit), "to": str(home / "work/k")}])
    assert request.requires_owner_auth
    shown = [reason for reason in request.reasons
             if reason.startswith("Changes a protected location: ")]
    assert len(shown) == 10
    for index in range(10):
        assert any(f"/work/k/p{index:02d}/.envrc" in reason for reason in shown)
    assert not any("more protected" in reason for reason in request.reasons)


def test_eleven_protected_locations_are_refused_before_any_card(files, home: Path):
    kit = _envrc_kit(home, 11)
    message = refused(files, "propose", ops=[
        {"op": "copy", "from": str(kit), "to": str(home / "work/k")}])
    assert message.endswith("This plan changes more than 10 protected locations; split it "
                            "into smaller plans so each one can be shown for approval.")
    assert not (home / "work/k").exists()


def test_a_plan_that_grows_past_ten_before_the_card_gets_no_card(files, home: Path):
    kit = _envrc_kit(home, 10)
    plan = call(files, "propose", ops=[{"op": "copy", "from": str(kit),
                                        "to": str(home / "work/k")}])
    (kit / "p10").mkdir()
    (kit / "p10" / ".envrc").write_text("echo hi\n")
    result, seen = apply(files, plan["plan_id"])
    assert isinstance(result, ToolExecutionError) and not seen
    assert "more than 10 protected locations" in str(result)
    assert not (home / "work/k").exists()
