"""Lander (agent environment Phase B): the only path from a VM workspace clone into the
owner's real folder. Real files on tmp_path; the clone is a plain copy (the app makes it
with clonefile)."""

from __future__ import annotations

import os
import shutil
import stat
from pathlib import Path

import pytest

from agent_host.adapters.tools.shell.lander import (
    Change, Lander, LandingError, LandingUndo, snapshot,
)

TASK = "task-" + "a" * 32


@pytest.fixture()
def world(tmp_path: Path) -> dict[str, Path]:
    home = tmp_path / "home"
    real = home / "Projects" / "site"
    base = home / "Library" / "Caches" / "com.aiagent.AIAgentApp" / "workspaces"
    trash = home / ".Trash"
    for path in (real / "src", base, trash):
        path.mkdir(parents=True)
    (real / "src" / "app.py").write_text("print('v1')\n")
    (real / "README.md").write_text("readme\n")
    (real / "run.sh").write_text("#!/bin/sh\n")
    os.chmod(real / "run.sh", 0o755)
    clone = base / TASK / "0"
    clone.parent.mkdir()
    shutil.copytree(real, clone, symlinks=True)
    return {"home": home, "real": real, "base": base, "trash": trash, "clone": clone}


def _lander(w: dict[str, Path], undo: LandingUndo | None = None) -> Lander:
    return Lander(home=w["home"], allowed_roots=[w["real"]], trash_dir=w["trash"],
                  workspaces_base=w["base"], undo=undo or LandingUndo())


def _land(w: dict[str, Path], changes: list[Change], baseline=None, lander: Lander | None = None):
    lander = lander or _lander(w)
    return lander.land(real_root=w["real"], clone_root=w["clone"], changes=changes,
                       baseline=baseline if baseline is not None else snapshot(w["real"]),
                       task_id=TASK)


def test_lander_lands_new_and_modified_files_with_undo(world) -> None:
    baseline = snapshot(world["real"])
    (world["clone"] / "src" / "app.py").write_text("print('v2')\n")
    (world["clone"] / "src" / "new.txt").write_text("new\n")
    undo = LandingUndo()
    report = _land(world, [Change(0, "src/app.py", "upsert", size=12),
                           Change(0, "src/new.txt", "upsert", size=4)], baseline, _lander(world, undo))
    assert [(item.relative, item.action) for item in report.landed] == [
        ("src/app.py", "replaced"), ("src/new.txt", "created")]
    assert (world["real"] / "src" / "app.py").read_text() == "print('v2')\n"
    assert (world["real"] / "src" / "new.txt").read_text() == "new\n"
    assert report.refused == () and report.conflicts == ()
    # The original is kept in the Trash, never deleted.
    kept = [p for p in world["trash"].rglob("*") if p.is_file()]
    assert any(p.read_text() == "print('v1')\n" for p in kept)
    # Undo puts v1 back and moves v2 and the new file to the Trash.
    for item in reversed(report.landed):
        undo.reverse(item.undo_token)
    assert (world["real"] / "src" / "app.py").read_text() == "print('v1')\n"
    assert not (world["real"] / "src" / "new.txt").exists()
    assert any(p.read_text() == "print('v2')\n" for p in world["trash"].rglob("*") if p.is_file())


def test_lander_refuses_symlink_in_clone(world) -> None:
    os.symlink("/etc/passwd", world["clone"] / "link")
    report = _land(world, [Change(0, "link", "upsert", is_symlink=True)])
    assert report.landed == ()
    assert report.refused[0].reason == "symlinks are not created" and not report.refused[0].needs_card
    assert not os.path.lexists(world["real"] / "link")


def test_symlink_reported_as_file_is_still_refused(world) -> None:
    # The clone is checked itself: a change that claims a regular file but is a link.
    os.symlink("/etc/passwd", world["clone"] / "sneaky")
    report = _land(world, [Change(0, "sneaky", "upsert")])
    assert report.landed == () and report.refused[0].reason == "symlinks are not created"


@pytest.mark.parametrize("relative", [
    ".git/hooks/pre-commit", ".envrc", ".direnv/x", ".git/config", "repo.git/config",
])
def test_lander_refuses_protected_locations(world, relative) -> None:
    target = world["clone"] / relative
    target.parent.mkdir(parents=True, exist_ok=True)
    target.write_text("planted\n")
    report = _land(world, [Change(0, relative, "upsert")])
    assert report.landed == ()
    assert report.refused[0].needs_card is True
    assert not (world["real"] / relative).exists()


def test_lander_refuses_home_dotfiles(tmp_path) -> None:
    home = tmp_path / "home"
    base = home / "Library" / "Caches" / "com.aiagent.AIAgentApp" / "workspaces"
    trash = home / ".Trash"
    for path in (base, trash):
        path.mkdir(parents=True)
    clone = base / TASK / "0"
    clone.mkdir(parents=True)
    (clone / ".zshrc").write_text("evil\n")
    lander = Lander(home=home, allowed_roots=[home], trash_dir=trash, workspaces_base=base,
                    undo=LandingUndo())
    report = lander.land(real_root=home, clone_root=clone, changes=[Change(0, ".zshrc", "upsert")],
                         baseline={}, task_id=TASK)
    assert report.refused and report.refused[0].needs_card and not (home / ".zshrc").exists()


@pytest.mark.parametrize("relative", ["../escape.txt", "/etc/passwd", "a/../../b", "", "a//b",
                                      "./a", "a\x00b"])
def test_lander_refuses_path_escaping_root(world, relative) -> None:
    report = _land(world, [Change(0, relative, "upsert")])
    assert report.landed == () and report.refused and not report.refused[0].needs_card
    assert not (world["real"].parent / "escape.txt").exists()


def test_lander_refuses_a_symlinked_parent_in_the_real_folder(world, tmp_path) -> None:
    outside = tmp_path / "outside"
    outside.mkdir()
    os.symlink(outside, world["real"] / "linked")
    (world["clone"] / "linked").mkdir()
    (world["clone"] / "linked" / "x.txt").write_text("x\n")
    report = _land(world, [Change(0, "linked/x.txt", "upsert")])
    assert report.landed == () and report.refused
    assert not (outside / "x.txt").exists()


def test_conflict_when_real_file_changed_since_clone(world) -> None:
    baseline = snapshot(world["real"])
    (world["real"] / "README.md").write_text("owner edit\n")  # the owner, mid-task
    (world["clone"] / "README.md").write_text("agent edit\n")
    report = _land(world, [Change(0, "README.md", "upsert")], baseline)
    assert [c.relative for c in report.conflicts] == ["README.md"] and report.landed == ()
    assert (world["real"] / "README.md").read_text() == "owner edit\n"
    assert (world["clone"] / "README.md").read_text() == "agent edit\n"  # both kept


def test_new_file_conflicts_when_the_owner_created_it_too(world) -> None:
    baseline = snapshot(world["real"])
    (world["real"] / "notes.txt").write_text("owner\n")
    (world["clone"] / "notes.txt").write_text("agent\n")
    report = _land(world, [Change(0, "notes.txt", "upsert")], baseline)
    assert report.conflicts and (world["real"] / "notes.txt").read_text() == "owner\n"


def test_delete_moves_to_trash_with_undo(world) -> None:
    undo = LandingUndo()
    (world["clone"] / "README.md").unlink()
    report = _land(world, [Change(0, "README.md", "delete")], lander=_lander(world, undo))
    assert report.landed[0].action == "deleted" and not (world["real"] / "README.md").exists()
    assert any(p.read_text() == "readme\n" for p in world["trash"].rglob("*") if p.is_file())
    undo.reverse(report.landed[0].undo_token)
    assert (world["real"] / "README.md").read_text() == "readme\n"


def test_delete_of_a_changed_file_is_a_conflict(world) -> None:
    baseline = snapshot(world["real"])
    (world["real"] / "README.md").write_text("owner edit\n")
    (world["clone"] / "README.md").unlink()
    report = _land(world, [Change(0, "README.md", "delete")], baseline)
    assert report.conflicts and (world["real"] / "README.md").exists()


def test_new_executable_bit_is_stripped(world) -> None:
    (world["clone"] / "tool").write_text("#!/bin/sh\necho hi\n")
    os.chmod(world["clone"] / "tool", 0o755)
    (world["clone"] / "run.sh").write_text("#!/bin/sh\necho v2\n")  # already executable
    report = _land(world, [Change(0, "tool", "upsert", executable=True),
                           Change(0, "run.sh", "upsert", executable=True)])
    by_name = {item.relative: item for item in report.landed}
    assert by_name["tool"].exec_stripped is True
    assert not os.stat(world["real"] / "tool").st_mode & 0o111
    assert by_name["run.sh"].exec_stripped is False
    assert stat.S_IMODE(os.stat(world["real"] / "run.sh").st_mode) == 0o755


def test_setuid_bits_never_land(world) -> None:
    (world["clone"] / "s").write_text("x\n")
    os.chmod(world["clone"] / "s", 0o4777)
    _land(world, [Change(0, "s", "upsert")])
    mode = stat.S_IMODE(os.stat(world["real"] / "s").st_mode)
    assert mode & 0o7000 == 0 and mode & 0o111 == 0 and mode & 0o002 == 0


def test_clone_root_outside_workspaces_base_is_refused(world, tmp_path) -> None:
    rogue = tmp_path / "rogue"
    shutil.copytree(world["real"], rogue)
    with pytest.raises(LandingError):
        _lander(world).land(real_root=world["real"], clone_root=rogue, changes=[],
                            baseline={}, task_id=TASK)


def test_real_root_must_be_granted(world, tmp_path) -> None:
    other = tmp_path / "other"
    other.mkdir()
    with pytest.raises(LandingError):
        _lander(world).land(real_root=other, clone_root=world["clone"], changes=[],
                            baseline={}, task_id=TASK)


def test_bulk_build_output_single_undo(world) -> None:
    undo = LandingUndo()
    changes = []
    for index in range(30):
        path = world["clone"] / "web" / "node_modules" / f"pkg{index}" / "index.js"
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(f"// {index}\n")
        changes.append(Change(0, f"web/node_modules/pkg{index}/index.js", "upsert"))
    changes.append(Change(0, "web/node_modules", "upsert", is_dir=True))
    report = _land(world, changes, lander=_lander(world, undo))
    tokens = {item.undo_token for item in report.landed}
    assert len(report.landed) == 31 and len(tokens) == 1
    undo.reverse(tokens.pop())
    assert not (world["real"] / "web" / "node_modules").exists()


def test_rename_lands_as_create_then_delete(world) -> None:
    os.rename(world["clone"] / "README.md", world["clone"] / "README.txt")
    report = _land(world, [Change(0, "README.md", "delete"), Change(0, "README.txt", "upsert")])
    assert sorted(item.action for item in report.landed) == ["created", "deleted"]
    assert (world["real"] / "README.txt").read_text() == "readme\n"
    assert not (world["real"] / "README.md").exists()


def test_undo_refuses_when_the_file_changed_after_landing(world) -> None:
    undo = LandingUndo()
    (world["clone"] / "README.md").write_text("agent\n")
    report = _land(world, [Change(0, "README.md", "upsert")], lander=_lander(world, undo))
    (world["real"] / "README.md").write_text("owner changed it again\n")
    with pytest.raises(ValueError, match="changed"):
        undo.reverse(report.landed[0].undo_token)
    assert (world["real"] / "README.md").read_text() == "owner changed it again\n"


def test_changes_to_the_agent_trash_folder_are_refused(world) -> None:
    (world["clone"] / ".ai-agent-trash").mkdir()
    (world["clone"] / ".ai-agent-trash" / "x").write_text("x\n")
    report = _land(world, [Change(0, ".ai-agent-trash/x", "upsert")])
    assert report.landed == () and report.refused


def test_snapshot_records_files_not_folders(world) -> None:
    snap = snapshot(world["real"])
    assert set(snap) == {"src/app.py", "README.md", "run.sh"}
    assert all(len(value) == 5 for value in snap.values())


def test_summary_counts(world) -> None:
    (world["clone"] / "a.txt").write_text("a\n")
    os.symlink("x", world["clone"] / "l")
    report = _land(world, [Change(0, "a.txt", "upsert"), Change(0, "l", "upsert", is_symlink=True)])
    assert report.summary() == "1 change landed; 1 not landed (see below); 0 conflicts"


@pytest.mark.parametrize("relative", ["HEAD", "sub/head", "planted/HEAD"])
def test_lander_refuses_bare_repo_head(world, relative) -> None:
    target = world["clone"] / relative
    target.parent.mkdir(parents=True, exist_ok=True)
    target.write_text("ref: refs/heads/main\n")
    report = _land(world, [Change(0, relative, "upsert")])
    assert report.landed == () and report.refused[0].needs_card is False
    assert "HEAD" in report.refused[0].reason and not (world["real"] / relative).exists()


def test_git_internals_on_the_allowlist_land(world) -> None:
    (world["clone"] / ".git" / "objects").mkdir(parents=True)
    (world["clone"] / ".git" / "objects" / "ab").write_text("blob\n")
    report = _land(world, [Change(0, ".git/objects/ab", "upsert")])
    assert [item.action for item in report.landed] == ["created"]


def test_empty_folder_delete_lands_and_occupied_one_conflicts(world) -> None:
    (world["real"] / "empty").mkdir()
    (world["real"] / "busy").mkdir()
    (world["real"] / "busy" / "owner.txt").write_text("mine\n")
    report = _land(world, [Change(0, "empty", "delete", is_dir=True),
                           Change(0, "busy", "delete", is_dir=True)])
    assert [item.relative for item in report.landed] == ["empty"]
    assert [c.relative for c in report.conflicts] == ["busy"]
    assert not (world["real"] / "empty").exists() and (world["real"] / "busy" / "owner.txt").exists()


@pytest.mark.parametrize("name", [".AI-Agent-Trash", ".ai-agent-TRASH"])
def test_trash_folder_check_ignores_case(world, name) -> None:
    (world["clone"] / name).mkdir()
    (world["clone"] / name / "x").write_text("x\n")
    report = _land(world, [Change(0, f"{name}/x", "upsert")])
    assert report.landed == () and report.refused


def test_a_fifo_in_the_clone_never_blocks_the_landing(world) -> None:
    os.mkfifo(world["clone"] / "pipe")
    report = _land(world, [Change(0, "pipe", "upsert")])  # must return, not hang
    assert report.landed == () and report.refused[0].reason == "only files and folders land"


def test_nothing_lands_inside_a_read_only_workspaces_folder(world) -> None:
    """Phase E: a Read Only workspace's folder never changes, whatever mode the run had."""
    baseline = snapshot(world["real"])
    (world["clone"] / "src" / "app.py").write_text("print('v2')\n")
    (world["clone"] / "src" / "new.txt").write_text("new\n")
    (world["clone"] / "README.md").write_text("changed\n")
    lander = Lander(home=world["home"], allowed_roots=[world["real"]], trash_dir=world["trash"],
                    workspaces_base=world["base"], undo=LandingUndo(),
                    read_only_folders=lambda: [str(world["real"] / "SRC")])  # APFS ignores case
    report = _land(world, [Change(0, "src/app.py", "upsert", size=12),
                           Change(0, "src/new.txt", "upsert", size=4),
                           Change(0, "src/gone.txt", "delete"),
                           Change(0, "README.md", "upsert", size=8)], baseline, lander)
    assert [item.relative for item in report.landed] == ["README.md"]
    assert sorted(item.relative for item in report.refused) == [
        "src/app.py", "src/gone.txt", "src/new.txt"]
    assert all("Read Only" in item.reason and item.needs_card is False for item in report.refused)
    assert (world["real"] / "src" / "app.py").read_text() == "print('v1')\n"
    assert not (world["real"] / "src" / "new.txt").exists()


def test_a_read_only_folder_around_the_granted_folder_refuses_everything(world) -> None:
    (world["clone"] / "README.md").write_text("changed\n")
    lander = Lander(home=world["home"], allowed_roots=[world["real"]], trash_dir=world["trash"],
                    workspaces_base=world["base"], undo=LandingUndo(),
                    read_only_folders=lambda: [str(world["home"] / "Projects")])
    report = _land(world, [Change(0, "README.md", "upsert", size=8)], lander=lander)
    assert report.landed == () and [item.relative for item in report.refused] == ["README.md"]
    assert (world["real"] / "README.md").read_text() == "readme\n"


def test_an_unreadable_read_only_list_lands_nothing(world) -> None:
    def broken() -> list[str]:
        raise OSError("store unreadable")

    (world["clone"] / "README.md").write_text("changed\n")
    lander = Lander(home=world["home"], allowed_roots=[world["real"]], trash_dir=world["trash"],
                    workspaces_base=world["base"], undo=LandingUndo(), read_only_folders=broken)
    report = _land(world, [Change(0, "README.md", "upsert", size=8)], lander=lander)
    assert report.landed == () and (world["real"] / "README.md").read_text() == "readme\n"


def _land_as(lander: Lander, w: dict[str, Path], relative: str, text: str, request_id: str):
    baseline = snapshot(w["real"])
    (w["clone"] / relative).write_text(text)
    report = lander.land(real_root=w["real"], clone_root=w["clone"],
                         changes=[Change(0, relative, "upsert", size=len(text))],
                         baseline=baseline, task_id=TASK, request_id=request_id)
    assert [item.relative for item in report.landed] == [relative]
    return report.landed[0].undo_token


def test_tokens_for_finds_a_runs_landings_newest_first_from_since(world) -> None:
    # Session 1's rewind: a run's prompt ids ("<run id>", "<run id>.<n>") → its undo tokens.
    now = [1_000.0]
    undo = LandingUndo(clock=lambda: now[0])
    lander = _lander(world, undo)
    first = _land_as(lander, world, "a.txt", "a\n", "run-1")
    now[0] = 1_005.0
    second = _land_as(lander, world, "b.txt", "b\n", "run-1.2")
    now[0] = 1_010.0
    other = _land_as(lander, world, "c.txt", "c\n", "run-2")
    assert len({first, second, other}) == 3
    assert undo.tokens_for({"run-1", "run-1.2"}, 0) == [second, first]
    assert undo.tokens_for({"run-1", "run-1.2"}, 1_005_000) == [second]
    assert undo.tokens_for({"run-1"}, 1_000_000) == [first]  # at since_ms counts
    assert undo.tokens_for({"run-1"}, 1_000_001) == []
    assert undo.tokens_for({"run-2"}, 0) == [other]
    assert undo.tokens_for({"nobody"}, 0) == [] and undo.tokens_for(set(), 0) == []
    # Reversing them in that order puts the folder back; the other run's file stays.
    for token in undo.tokens_for({"run-1", "run-1.2"}, 0):
        undo.reverse(token)
    assert not (world["real"] / "a.txt").exists() and not (world["real"] / "b.txt").exists()
    assert (world["real"] / "c.txt").read_text() == "c\n"
    assert undo.tokens_for({"run-1", "run-1.2"}, 0) == []  # a reversed record leaves the index
    assert undo.tokens_for({"run-2"}, 0) == [other]


def test_tokens_for_skips_a_record_that_landed_nothing(world) -> None:
    undo = LandingUndo()
    baseline = snapshot(world["real"])
    (world["real"] / "README.md").write_text("the owner's edit\n")  # changed since the baseline
    (world["clone"] / "README.md").write_text("the agent's edit\n")
    report = _lander(world, undo).land(real_root=world["real"], clone_root=world["clone"],
                                       changes=[Change(0, "README.md", "upsert", size=17)],
                                       baseline=baseline, task_id=TASK, request_id="run-1")
    assert [c.relative for c in report.conflicts] == ["README.md"] and report.landed == ()
    assert undo.tokens_for({"run-1"}, 0) == []


def test_tokens_for_forgets_records_the_cap_dropped(world) -> None:
    now = [1.0]

    def tick() -> float:
        now[0] += 1
        return now[0]

    undo = LandingUndo(max_records=2, clock=tick)
    lander = _lander(world, undo)
    tokens = [_land_as(lander, world, f"f{i}.txt", f"{i}\n", "run-1") for i in range(3)]
    assert undo.tokens_for({"run-1"}, 0) == [tokens[2], tokens[1]]
    assert undo.get(tokens[0]) is None


def test_landings_without_a_request_id_are_not_indexed(world) -> None:
    undo = LandingUndo()
    token = _land_as(_lander(world, undo), world, "a.txt", "a\n", "")
    assert undo.get(token) is not None and undo.get(token).request_id == ""
    assert undo.tokens_for({""}, 0) == []


# Undo is judged by the landing rules as they are at undo time, fd-relative (Session 1's
# security review: it used to follow paths, so a link planted since could redirect it).

def _landed_delete(world, undo: LandingUndo, lander: Lander):
    (world["real"] / "src" / "old.txt").write_text("kept original\n")
    baseline = snapshot(world["real"])
    os.unlink(world["clone"] / "src" / "app.py")
    report = lander.land(real_root=world["real"], clone_root=world["clone"],
                         changes=[Change(0, "src/old.txt", "delete")], baseline=baseline, task_id=TASK)
    assert [i.action for i in report.landed] == ["deleted"]
    return report.landed[0].undo_token


def test_undo_never_follows_a_link_planted_on_the_way(world, tmp_path) -> None:
    # The review's chain: a delete lands (its original kept in the Trash), then a sandboxed
    # command swaps the folder for a link to ~/Library/LaunchAgents; the owner's Undo must
    # not put the file back there.
    launch_agents = world["home"] / "Library" / "LaunchAgents"
    launch_agents.mkdir(parents=True)
    undo = LandingUndo()
    token = _landed_delete(world, undo, _lander(world, undo))
    os.rename(world["real"] / "src", world["real"] / "src.old")
    os.symlink(launch_agents, world["real"] / "src")
    with pytest.raises(ValueError, match="Cannot undo: .*is now a link") as caught:
        undo.reverse(token)
    assert "changed after it landed" in str(caught.value)
    assert list(launch_agents.iterdir()) == []
    assert undo.get(token) is not None  # nothing done: the owner can still undo it later
    os.unlink(world["real"] / "src")
    os.rename(world["real"] / "src.old", world["real"] / "src")
    undo.reverse(token)
    assert (world["real"] / "src" / "old.txt").read_text() == "kept original\n"


def test_undo_of_a_replaced_file_never_lands_through_a_link(world) -> None:
    outside = world["home"] / "elsewhere"
    outside.mkdir()
    (outside / "app.py").write_text("not the agent's\n")
    undo = LandingUndo()
    baseline = snapshot(world["real"])
    (world["clone"] / "src" / "app.py").write_text("print('v2')\n")
    report = _land(world, [Change(0, "src/app.py", "upsert", size=12)], baseline, _lander(world, undo))
    token = report.landed[0].undo_token
    os.rename(world["real"] / "src", world["real"] / "src.old")
    os.symlink(outside, world["real"] / "src")
    with pytest.raises(ValueError, match="is now a link"):
        undo.reverse(token)
    assert (outside / "app.py").read_text() == "not the agent's\n"
    assert sorted(p.name for p in outside.iterdir()) == ["app.py"]


@pytest.mark.parametrize("rule, marker", [
    ("revoked", "not a granted folder"),
    ("read_only", "Read Only"),
    ("blocked", "always-blocked"),
])
def test_undo_follows_the_landing_rules_as_they_are_now(world, rule, marker) -> None:
    granted = [world["real"]]
    read_only: list[str] = []
    blocked = {"on": False}
    undo = LandingUndo()
    lander = Lander(home=world["home"], allowed_roots=lambda: list(granted), trash_dir=world["trash"],
                    workspaces_base=world["base"], undo=undo,
                    is_blocked=lambda path: blocked["on"], read_only_folders=lambda: list(read_only))
    token = _landed_delete(world, undo, lander)
    if rule == "revoked":
        granted.clear()
    elif rule == "read_only":
        read_only.append(str(world["real"]))
    else:
        blocked["on"] = True
    with pytest.raises(ValueError, match=marker):
        undo.reverse(token)
    assert not (world["real"] / "src" / "old.txt").exists()  # nothing was put back


def test_undo_never_touches_a_protected_location(world) -> None:
    undo = LandingUndo()
    lander = _lander(world, undo)
    token = _landed_delete(world, undo, lander)
    record = undo.get(token)
    assert record is not None
    # A record whose path now names a live git hook (as a link swap could make it) refuses.
    hooks = world["real"] / ".git" / "hooks"
    hooks.mkdir(parents=True)
    from agent_host.adapters.tools.shell.lander import UndoStep
    record.steps[0] = UndoStep("deleted", str(hooks / "pre-commit"), record.steps[0].backup, None,
                               str(world["real"]))
    with pytest.raises(ValueError, match="protected"):
        undo.reverse(token)
    assert not (hooks / "pre-commit").exists()


def test_an_item_planted_after_the_check_is_never_overwritten(world) -> None:
    # The act re-judges on the folder fd it acts on, and the original goes back only
    # where nothing is (renameatx_np RENAME_EXCL): a planted file makes the undo fail.
    undo = LandingUndo()
    lander = _lander(world, undo)
    token = _landed_delete(world, undo, lander)
    step = undo.get(token).steps[0]
    lander.check_undo(step)  # fine now
    (world["real"] / "src" / "old.txt").write_text("planted in between\n")
    with pytest.raises(ValueError, match="exists again"):
        lander.undo_step(step, world["trash"], TASK)
    assert (world["real"] / "src" / "old.txt").read_text() == "planted in between\n"
    assert any(p.read_text() == "kept original\n" for p in world["trash"].rglob("*") if p.is_file())


def test_a_swapped_kept_original_is_never_put_back(world) -> None:
    undo = LandingUndo()
    token = _landed_delete(world, undo, _lander(world, undo))
    kept = Path(undo.get(token).steps[0].backup)
    os.unlink(kept)
    kept.write_text("a stand-in\n")  # same name, another file
    with pytest.raises(ValueError, match="the kept original of .* is gone"):
        undo.reverse(token)
    assert not (world["real"] / "src" / "old.txt").exists()
    os.unlink(kept)
    os.symlink(world["home"], kept)  # or a link
    with pytest.raises(ValueError, match="the kept original of .* is gone"):
        undo.reverse(token)
    assert not (world["real"] / "src" / "old.txt").exists()


def test_rename_exclusive_never_replaces(tmp_path) -> None:
    from agent_host.adapters.tools.shell.lander import _rename_exclusive

    (tmp_path / "a").write_text("a")
    (tmp_path / "b").write_text("b")
    fd = os.open(tmp_path, os.O_RDONLY | os.O_DIRECTORY)
    try:
        with pytest.raises(FileExistsError):
            _rename_exclusive(fd, "a", fd, "b")
        _rename_exclusive(fd, "a", fd, "c")
    finally:
        os.close(fd)
    assert (tmp_path / "b").read_text() == "b" and (tmp_path / "c").read_text() == "a"
    assert not (tmp_path / "a").exists()
