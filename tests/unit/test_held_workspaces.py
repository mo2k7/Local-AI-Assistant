"""Held workspaces (Session 3's best-of-N with real edits, Session 5's clone-and-land).

A best-of-N variant edits only its own APFS clone. While its workspace is held, each command's
changes are only recorded; nothing reaches the real folder until the owner chooses that variant,
and then everything lands through `WorkspaceRegistry.land` (the lander's rules, undo and
journal). A clone that vanished or was replaced lands nothing, and a symlink reaches the lander
as a symlink, so the lander refuses it.
"""

from __future__ import annotations

import os
import shutil
from pathlib import Path

import pytest

from agent_host.adapters.tools.shell.lander import SYMLINK_REFUSAL, Lander, LandingUndo
from agent_host.adapters.tools.shell.workspaces import MAX_HELD_PATHS, WorkspaceRegistry

TASK = "task-" + "c" * 32


@pytest.fixture()
def env(tmp_path: Path) -> dict:
    home = tmp_path / "home"
    real = home / "proj"
    base = home / "Library" / "Caches" / "com.aiagent.AIAgentApp" / "workspaces"
    trash = home / ".Trash"
    for path in (real, base, trash):
        path.mkdir(parents=True)
    (real / "a.txt").write_text("a1\n")
    (real / "old.txt").write_text("old\n")
    lander = Lander(home=home, allowed_roots=[real], trash_dir=trash, workspaces_base=base,
                    undo=LandingUndo())
    registry = WorkspaceRegistry(lander=lander)
    root = str(real)
    registry.prepare(TASK, [root])
    registry.hold(TASK)
    clone = base / TASK / "0"
    clone.parent.mkdir(parents=True)
    shutil.copytree(real, clone)
    return {"real": real, "root": root, "clone": clone, "registry": registry,
            "clones": [{"root": root, "clone": str(clone)}]}


def record(env: dict, *relatives: str) -> None:
    env["registry"].record_held(TASK, env["clones"], [
        {"root": env["root"], "relative": rel, "kind": "upsert"} for rel in relatives])


def test_held_workspace_records_instead_of_landing(env) -> None:
    assert env["registry"].is_held(TASK)
    (env["clone"] / "a.txt").write_text("a2\n")
    (env["clone"] / "new.txt").write_text("new\n")
    record(env, "a.txt", "new.txt")
    record(env, "a.txt")                                  # a second command, same file
    assert env["registry"].pending(TASK) == {env["root"]: ("a.txt", "new.txt")}
    assert (env["real"] / "a.txt").read_text() == "a1\n"  # nothing landed
    assert not (env["real"] / "new.txt").exists()


def test_release_lands_only_through_land_with_final_clone_state(env) -> None:
    clone = env["clone"]
    (clone / "a.txt").write_text("a2\n")
    (clone / "gone.txt").write_text("made, then removed\n")
    (clone / "sub").mkdir()
    (clone / "sub" / "tool.sh").write_text("echo hi\n")
    os.chmod(clone / "sub" / "tool.sh", 0o755)
    record(env, "a.txt", "gone.txt", "sub", "sub/tool.sh")
    (clone / "gone.txt").unlink()                         # a later command removed it
    (clone / "old.txt").unlink()
    record(env, "gone.txt", "old.txt")
    reports = env["registry"].release(TASK, TASK, request_id="run-" + "d" * 32)
    (root, report), = reports
    assert root == env["root"]
    assert sorted((i.relative, i.action) for i in report.landed) == [
        ("a.txt", "replaced"), ("old.txt", "deleted"), ("sub", "folder"),
        ("sub/tool.sh", "created")]
    assert report.refused == () and report.conflicts == ()
    assert (env["real"] / "a.txt").read_text() == "a2\n"
    assert not (env["real"] / "old.txt").exists() and not (env["real"] / "gone.txt").exists()
    assert (env["real"] / "sub" / "tool.sh").read_text() == "echo hi\n"
    assert not env["registry"].is_held(TASK) and env["registry"].pending(TASK) == {}


def test_owner_edits_meanwhile_are_conflicts_not_overwrites(env) -> None:
    (env["clone"] / "a.txt").write_text("agent\n")
    record(env, "a.txt")
    (env["real"] / "a.txt").write_text("owner\n")         # the owner edits during the variants
    (_, report), = env["registry"].release(TASK, TASK)
    assert [c.relative for c in report.conflicts] == ["a.txt"]
    assert (env["real"] / "a.txt").read_text() == "owner\n"


@pytest.mark.parametrize("how", ["replaced", "missing"])
def test_release_refuses_a_replaced_or_missing_clone(env, how) -> None:
    (env["clone"] / "a.txt").write_text("a2\n")
    record(env, "a.txt")
    shutil.rmtree(env["clone"])
    if how == "replaced":                                 # a fresh re-clone at the same path
        shutil.copytree(env["real"], env["clone"])
    (_, report), = env["registry"].release(TASK, TASK)
    assert report.landed == ()
    assert [(r.relative, r.reason) for r in report.refused] == [
        ("a.txt", "this version's own copy is gone or was replaced, so nothing landed")]
    assert (env["real"] / "a.txt").read_text() == "a1\n"


def test_release_walk_sends_symlinks_as_symlinks(env) -> None:
    os.symlink("/etc/hosts", env["clone"] / "link.txt")
    (env["clone"] / "dir").mkdir()
    os.symlink(env["real"], env["clone"] / "dir" / "into")  # a symlinked folder on the way
    record(env, "link.txt", "dir/into/a.txt")
    (_, report), = env["registry"].release(TASK, TASK)
    assert report.landed == ()
    assert sorted((r.relative, r.reason) for r in report.refused) == [
        ("dir/into/a.txt", "the path goes through a symbolic link or a file"),
        ("link.txt", SYMLINK_REFUSAL)]
    assert not (env["real"] / "link.txt").exists()
    assert (env["real"] / "a.txt").read_text() == "a1\n"


def test_cap_is_checked_before_recording(env) -> None:
    assert MAX_HELD_PATHS == 20_000
    small = WorkspaceRegistry(lander=env["registry"].lander, max_held_paths=3)
    small.prepare(TASK, [env["root"]])
    small.hold(TASK)
    small.record_held(TASK, env["clones"], [
        {"root": env["root"], "relative": rel, "kind": "upsert"} for rel in ("a", "b")])
    with pytest.raises(ValueError, match="too many changes"):
        small.record_held(TASK, env["clones"], [
            {"root": env["root"], "relative": rel, "kind": "upsert"} for rel in ("c", "d")])
    assert small.pending(TASK) == {env["root"]: ("a", "b")}   # no partial record


def test_bad_paths_and_unknown_folders_are_not_recorded(env) -> None:
    env["registry"].record_held(TASK, env["clones"], [
        {"root": env["root"], "relative": "../escape", "kind": "upsert"},
        {"root": env["root"], "relative": "/abs", "kind": "upsert"},
        {"root": "/somewhere/else", "relative": "x", "kind": "upsert"},
        {"root": env["root"], "relative": "ok.txt", "kind": "delete"}])
    assert env["registry"].pending(TASK) == {env["root"]: ("ok.txt",)}


def test_discard_drops_the_hold_and_what_was_recorded(env) -> None:
    record(env, "a.txt")
    env["registry"].discard(TASK)
    assert not env["registry"].is_held(TASK) and env["registry"].pending(TASK) == {}
    with pytest.raises(ValueError):
        env["registry"].release(TASK, TASK)


def test_held_workspaces_are_never_evicted(env) -> None:
    small = WorkspaceRegistry(lander=env["registry"].lander, max_workspaces=1)
    small.prepare(TASK, [env["root"]])
    small.hold(TASK)
    small.prepare("task-other", [env["root"]])            # would evict TASK if it weren't held
    assert small.is_held(TASK)
    small.record_held(TASK, env["clones"], [
        {"root": env["root"], "relative": "a.txt", "kind": "upsert"}])
    assert small.pending(TASK) == {env["root"]: ("a.txt",)}


# -- verify while copying: the lander lands exactly the reviewed bytes, or nothing ----------


def _sha(path: Path) -> str:
    import hashlib
    return hashlib.sha256(path.read_bytes()).hexdigest()


def test_a_file_changed_after_review_lands_nothing_and_puts_back_what_landed(env) -> None:
    from agent_host.adapters.tools.shell.lander import CHANGED_AFTER_REVIEW

    clone = env["clone"]
    (clone / "a.txt").write_text("a2\n")
    (clone / "new.txt").write_text("reviewed\n")
    record(env, "a.txt", "new.txt")
    reviewed = {env["root"]: {"a.txt": _sha(clone / "a.txt"), "new.txt": _sha(clone / "new.txt")}}
    (clone / "new.txt").write_text("swapped after review\n")    # a.txt lands first, then this
    (_, report), = env["registry"].release(TASK, TASK, expected=reviewed)
    assert report.landed == () and report.conflicts == ()
    assert {(r.relative, r.reason) for r in report.refused} == {
        ("a.txt", CHANGED_AFTER_REVIEW), ("new.txt", CHANGED_AFTER_REVIEW)}
    assert CHANGED_AFTER_REVIEW == ("the chosen version changed after you reviewed it; nothing "
                                    "was applied")
    assert (env["real"] / "a.txt").read_text() == "a1\n"        # put back
    assert not (env["real"] / "new.txt").exists()
    assert env["registry"].is_held(TASK)                        # the owner can review again


def test_a_file_missing_from_the_review_never_lands(env) -> None:
    clone = env["clone"]
    (clone / "a.txt").write_text("a2\n")
    record(env, "a.txt")
    (_, report), = env["registry"].release(TASK, TASK, expected={env["root"]: {}})
    assert report.landed == () and (env["real"] / "a.txt").read_text() == "a1\n"


def test_a_folder_made_for_a_refused_file_is_removed(env) -> None:
    clone = env["clone"]
    (clone / "sub").mkdir()
    (clone / "sub" / "x.txt").write_text("new\n")
    record(env, "sub/x.txt")
    (_, report), = env["registry"].release(TASK, TASK, expected={env["root"]: {"sub/x.txt": "0" * 64}})
    assert report.landed == () and not (env["real"] / "sub").exists()


def test_the_reviewed_bytes_land_as_usual(env) -> None:
    clone = env["clone"]
    (clone / "a.txt").write_text("a2\n")
    record(env, "a.txt")
    (_, report), = env["registry"].release(TASK, TASK,
                                          expected={env["root"]: {"a.txt": _sha(clone / "a.txt")}})
    assert [i.action for i in report.landed] == ["replaced"]
    assert (env["real"] / "a.txt").read_text() == "a2\n" and not env["registry"].is_held(TASK)


def test_a_mismatch_in_one_folder_puts_back_every_folder_of_the_release(tmp_path) -> None:
    from agent_host.adapters.tools.shell.lander import CHANGED_AFTER_REVIEW

    home = tmp_path / "home"
    real_a, real_b = home / "app", home / "docs"
    base = home / "Library" / "Caches" / "com.aiagent.AIAgentApp" / "workspaces"
    for path in (real_a, real_b, base, home / ".Trash"):
        path.mkdir(parents=True)
    (real_a / "a.txt").write_text("a1\n")
    (real_b / "b.txt").write_text("b1\n")
    lander = Lander(home=home, allowed_roots=[real_a, real_b], trash_dir=home / ".Trash",
                    workspaces_base=base, undo=LandingUndo())
    registry = WorkspaceRegistry(lander=lander)
    roots = [str(real_a), str(real_b)]
    registry.prepare(TASK, roots)
    registry.hold(TASK)
    clones = []
    for index, real in enumerate((real_a, real_b)):
        clone = base / TASK / str(index)
        clone.parent.mkdir(parents=True, exist_ok=True)
        shutil.copytree(real, clone)
        clones.append({"root": str(real), "clone": str(clone)})
    (base / TASK / "0" / "a.txt").write_text("a2\n")
    (base / TASK / "1" / "b.txt").write_text("b2\n")
    registry.record_held(TASK, clones, [{"root": roots[0], "relative": "a.txt", "kind": "upsert"},
                                        {"root": roots[1], "relative": "b.txt", "kind": "upsert"}])
    reviewed = {roots[0]: {"a.txt": _sha(base / TASK / "0" / "a.txt")},
                roots[1]: {"b.txt": "0" * 64}}             # the second folder's file differs
    reports = registry.release(TASK, TASK, expected=reviewed)
    assert all(r.landed == () for _, r in reports)
    assert {(root, r.relative, r.reason) for root, report in reports for r in report.refused} == {
        (roots[0], "a.txt", CHANGED_AFTER_REVIEW), (roots[1], "b.txt", CHANGED_AFTER_REVIEW)}
    assert (real_a / "a.txt").read_text() == "a1\n"        # the first folder is put back too
    assert (real_b / "b.txt").read_text() == "b1\n"
    assert registry.is_held(TASK)


def test_a_landing_that_cant_be_put_back_is_reported_not_hidden(env, monkeypatch) -> None:
    clone = env["clone"]
    (clone / "a.txt").write_text("a2\n")
    (clone / "new.txt").write_text("reviewed\n")
    record(env, "a.txt", "new.txt")
    reviewed = {env["root"]: {"a.txt": _sha(clone / "a.txt"), "new.txt": "0" * 64}}

    def cannot(token):
        raise ValueError("Cannot undo: a.txt changed after it landed")

    monkeypatch.setattr(env["registry"].lander.undo, "reverse", cannot)
    (_, report), = env["registry"].release(TASK, TASK, expected=reviewed)
    stuck = [r for r in report.refused if r.reason.startswith("couldn't be put back")]
    assert len(stuck) == 1 and stuck[0].relative.startswith("(land-")
    assert stuck[0].reason == "couldn't be put back: Cannot undo: a.txt changed after it landed"


# -- Session 5's review: the reviewed map states every path's final state ------------------


def test_reviewed_as_changed_then_deleted_from_the_copy_lands_nothing(env) -> None:
    clone = env["clone"]
    (clone / "a.txt").write_text("a2\n")
    record(env, "a.txt")
    reviewed = {env["root"]: {"a.txt": _sha(clone / "a.txt")}}
    (clone / "a.txt").unlink()                                   # after the re-check
    (_, report), = env["registry"].release(TASK, TASK, expected=reviewed)
    assert report.landed == ()
    assert (env["real"] / "a.txt").read_text() == "a1\n"        # never moved to the Trash


def test_reviewed_as_deleted_then_recreated_lands_nothing(env) -> None:
    clone = env["clone"]
    (clone / "old.txt").unlink()
    record(env, "old.txt")
    reviewed = {env["root"]: {"old.txt": "deleted"}}
    (clone / "old.txt").write_text("came back\n")                # after the re-check
    (_, report), = env["registry"].release(TASK, TASK, expected=reviewed)
    assert report.landed == () and (env["real"] / "old.txt").read_text() == "old\n"


def test_a_delete_not_in_the_review_never_lands(env) -> None:
    (env["clone"] / "old.txt").unlink()
    record(env, "old.txt")
    (_, report), = env["registry"].release(TASK, TASK, expected={env["root"]: {}})
    assert report.landed == () and (env["real"] / "old.txt").exists()


def test_reviewed_deletes_folders_and_links_land_as_reviewed(env) -> None:
    clone = env["clone"]
    (clone / "old.txt").unlink()
    (clone / "sub").mkdir()
    (clone / "sub" / "x.txt").write_text("x\n")
    os.symlink("/etc/hosts", clone / "link")
    record(env, "old.txt", "sub", "sub/x.txt", "link")
    reviewed = {env["root"]: {"old.txt": "deleted", "sub": "dir",
                              "sub/x.txt": _sha(clone / "sub" / "x.txt"), "link": "link"}}
    (_, report), = env["registry"].release(TASK, TASK, expected=reviewed)
    assert sorted((i.relative, i.action) for i in report.landed) == [
        ("old.txt", "deleted"), ("sub", "folder"), ("sub/x.txt", "created")]
    assert [(r.relative, r.reason) for r in report.refused] == [("link", SYMLINK_REFUSAL)]


def test_a_reviewed_folder_that_became_a_file_lands_nothing(env) -> None:
    clone = env["clone"]
    (clone / "sub").write_text("now a file\n")
    record(env, "sub")
    (_, report), = env["registry"].release(TASK, TASK, expected={env["root"]: {"sub": "dir"}})
    assert report.landed == () and not (env["real"] / "sub").exists()


def test_the_lander_checks_the_clone_it_actually_opened(env) -> None:
    from agent_host.adapters.tools.shell.lander import Change
    from agent_host.adapters.tools.shell.workspaces import HELD_CLONE_GONE

    (env["clone"] / "a.txt").write_text("a2\n")
    status = os.lstat(env["clone"])
    lander = env["registry"].lander
    baseline = {"a.txt": __import__(
        "agent_host.adapters.tools.shell.lander", fromlist=["fingerprint_of"]).fingerprint_of(
            os.lstat(env["real"] / "a.txt"))}
    report = lander.land(real_root=env["real"], clone_root=env["clone"],
                         changes=[Change(0, "a.txt", "upsert")], baseline=baseline,
                         task_id=TASK, expected_content={"a.txt": _sha(env["clone"] / "a.txt")},
                         clone_identity=(status.st_dev, status.st_ino + 1))
    assert report.landed == ()
    assert [(r.relative, r.reason) for r in report.refused] == [("a.txt", HELD_CLONE_GONE)]
    assert (env["real"] / "a.txt").read_text() == "a1\n"


def test_a_replaced_clone_in_a_later_folder_puts_back_the_earlier_ones(tmp_path) -> None:
    home = tmp_path / "home"
    real_a, real_b = home / "app", home / "docs"
    base = home / "Library" / "Caches" / "com.aiagent.AIAgentApp" / "workspaces"
    for path in (real_a, real_b, base, home / ".Trash"):
        path.mkdir(parents=True)
    (real_a / "a.txt").write_text("a1\n")
    (real_b / "b.txt").write_text("b1\n")
    registry = WorkspaceRegistry(lander=Lander(
        home=home, allowed_roots=[real_a, real_b], trash_dir=home / ".Trash",
        workspaces_base=base, undo=LandingUndo()))
    roots = [str(real_a), str(real_b)]
    registry.prepare(TASK, roots)
    registry.hold(TASK)
    clones = []
    for index, real in enumerate((real_a, real_b)):
        clone = base / TASK / str(index)
        clone.parent.mkdir(parents=True, exist_ok=True)
        shutil.copytree(real, clone)
        clones.append({"root": str(real), "clone": str(clone)})
    (base / TASK / "0" / "a.txt").write_text("a2\n")
    (base / TASK / "1" / "b.txt").write_text("b2\n")
    registry.record_held(TASK, clones, [{"root": roots[0], "relative": "a.txt", "kind": "upsert"},
                                        {"root": roots[1], "relative": "b.txt", "kind": "upsert"}])
    shutil.rmtree(base / TASK / "1")
    shutil.copytree(real_b, base / TASK / "1")                 # the second copy was replaced
    reports = registry.release(TASK, TASK)
    assert all(r.landed == () for _, r in reports)
    assert (real_a / "a.txt").read_text() == "a1\n" and (real_b / "b.txt").read_text() == "b1\n"
