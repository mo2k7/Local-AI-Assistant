"""Ruling 81a (final review C1 Critical + M3): `files` never plants code that runs later.

The shell's sandbox denies writes to git internals outside the 77j allowlist (hooks
among them), `.envrc`/`.direnv`, top-level home dotfiles and dot-folders, and
`~/Library` (LaunchAgents and other auto-run paths). A direct `files` change has no
card, so it refuses every such destination. `files apply` (a card) with a protected
destination is high risk and needs Touch ID, and never leaves an exec bit there.
"""

from __future__ import annotations

import asyncio
import json
import os
import stat
import subprocess
from pathlib import Path
from types import SimpleNamespace

import pytest

from agent_host.adapters.storage.in_memory_plan_store import InMemoryPlanStore
from agent_host.adapters.tools.files import FilesPlugin
from agent_host.adapters.tools.files.protected import protected_destination
from agent_host.contracts.types.errors import ToolExecutionError
from agent_host.tools.executor import ToolExecutor

GRANT_RULES = Path(__file__).parents[1] / "fixtures" / "shell" / "grant_rules.json"


@pytest.fixture
def home(tmp_path: Path) -> Path:
    folder = (tmp_path / "home").resolve()
    (folder / "Downloads").mkdir(parents=True)
    (folder / "Library" / "LaunchAgents").mkdir(parents=True)
    project = folder / "proj"
    project.mkdir()
    subprocess.run(["git", "init", "-q", str(project)], check=True,
                   env={**os.environ, "GIT_CONFIG_NOSYSTEM": "1", "HOME": str(folder)})
    hooks = project / ".git" / "hooks"
    hooks.mkdir(exist_ok=True)
    sample = hooks / "pre-commit.sample"
    if not sample.exists():
        sample.write_text("#!/bin/sh\nexit 0\n")
    sample.chmod(0o755)
    helper = folder / "Downloads" / "helper.sh"
    helper.write_text("#!/bin/sh\necho planted\n")
    helper.chmod(0o755)
    (folder / "Downloads" / "agent.plist").write_text("<plist/>")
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


def apply(files, plan_id: str, *, decision: str = "once"):
    seen = []

    async def approve(request):
        seen.append(request)
        return decision

    async def execute(arguments):
        return await asyncio.to_thread(files[1].execute, "files", arguments)

    result = asyncio.run(files[0].execute_scoped(
        {"action": "apply", "plan_id": plan_id},
        ctx=SimpleNamespace(request_approval=approve, execute=execute),
    ))
    return result, seen


# --- The reviewer's probes: direct copy (no card) of an auto-run file ------------------


@pytest.mark.parametrize("destination", [
    "proj/.git/hooks/pre-commit",
    "Library/LaunchAgents/com.example.agent.plist",
    ".zshenv",
])
def test_direct_copy_into_an_auto_run_path_is_refused(files, home: Path, destination: str):
    source = home / "Downloads" / ("agent.plist" if destination.endswith(".plist")
                                   else "helper.sh")
    message = refused(files, "copy", path=str(source), to=str(home / destination))
    assert "protected" in message and "propose" in message
    assert not (home / destination).exists()


def test_direct_rename_of_a_sample_hook_to_a_live_hook_is_refused(files, home: Path):
    hooks = home / "proj" / ".git" / "hooks"
    message = refused(files, "rename", path=str(hooks / "pre-commit.sample"),
                      new_name="pre-commit")
    assert "protected" in message
    assert (hooks / "pre-commit.sample").exists() and not (hooks / "pre-commit").exists()


@pytest.mark.parametrize("destination", [
    "proj/.GIT/HOOKS/pre-commit",       # APFS is case-insensitive
    ".ZSHENV",
    "LIBRARY/LaunchAgents/x.plist",
    ".ssh/authorized_keys2",
    ".config/fish/config.fish",
    ".bashrc",
    "proj/.envrc",
    "proj/.git/config",
    "proj/.git/info/attributes",
    "proj/.git/description",
])
def test_every_protected_destination_is_refused_for_direct_copy(files, home: Path,
                                                                destination: str):
    target = home / destination
    target.parent.mkdir(parents=True, exist_ok=True)
    assert "protected" in refused(files, "copy", path=str(home / "Downloads/agent.plist"),
                                  to=str(target))
    assert not target.exists() or target.read_text() != "<plist/>"


def test_a_symlinked_folder_cannot_reach_a_protected_destination(files, home: Path):
    link = home / "proj" / "hooklink"
    link.symlink_to(home / "proj" / ".git" / "hooks", target_is_directory=True)
    assert "protected" in refused(files, "copy", path=str(home / "Downloads/helper.sh"),
                                  to=str(link / "post-checkout"))
    assert not (home / "proj/.git/hooks/post-checkout").exists()


@pytest.mark.parametrize("folder", [
    "proj/.git/hooks/sub", ".config/newtool", "Library/LaunchDaemons", "proj/.direnv",
    ".newdotfolder",
])
def test_direct_create_folder_in_a_protected_place_is_refused(files, home: Path, folder: str):
    (home / folder).parent.mkdir(parents=True, exist_ok=True)
    assert "protected" in refused(files, "create_folder", path=str(home / folder))
    assert not (home / folder).exists()


def test_ordinary_direct_changes_still_run(files, home: Path):
    notes = home / "proj" / "notes.txt"
    notes.write_text("n")
    assert call(files, "copy", path=str(notes), to=str(home / "proj/notes copy.txt"))["ok"]
    assert call(files, "rename", path=str(notes), new_name="notes-2.txt")["ok"]
    assert call(files, "create_folder", path=str(home / "proj/out"))["ok"]
    # A dotfile inside a project (not top-level in home) is ordinary, as in the shell.
    assert call(files, "copy", path=str(home / "proj/notes-2.txt"),
                to=str(home / "proj/.prettierrc"))["ok"]


# --- files apply: a protected destination needs Touch ID (Ruling 83g: it keeps its mode) ---


def test_apply_to_a_protected_destination_is_high_risk_with_owner_auth(files, home: Path):
    target = home / "Library/LaunchAgents/com.example.agent.plist"
    plan = call(files, "propose", ops=[
        {"op": "copy", "from": str(home / "Downloads/agent.plist"), "to": str(target)}])
    _digest, request = files[0].changes.review(plan["plan_id"])
    assert request.risk == "high" and request.requires_owner_auth
    assert not request.offers_always
    assert any("protected" in reason for reason in request.reasons)
    result, seen = apply(files, plan["plan_id"])
    assert result["output"]["ok"] and len(seen) == 1 and target.exists()


def test_an_owner_approved_protected_copy_keeps_its_mode(files, home: Path):
    """Ruling 83g (supersedes 81a's exec-bit clause for Touch ID approved ops): the owner
    saw the protected path on the card and approved it, so the copy keeps the mode."""
    target = home / ".local" / "helper.sh"
    target.parent.mkdir()
    plan = call(files, "propose", ops=[
        {"op": "copy", "from": str(home / "Downloads/helper.sh"), "to": str(target)}])
    result, seen = apply(files, plan["plan_id"])
    assert result["output"]["ok"] and seen[0].requires_owner_auth
    assert stat.S_IMODE(target.stat().st_mode) & 0o100


def test_an_owner_approved_folder_into_a_protected_destination_keeps_modes(files,
                                                                           home: Path):
    tool = home / "Downloads" / "tool"
    (tool / "bin").mkdir(parents=True)
    script = tool / "bin" / "run"
    script.write_text("#!/bin/sh\n")
    script.chmod(0o755)
    target = home / ".config" / "tool"
    target.parent.mkdir()
    plan = call(files, "propose", ops=[
        {"op": "copy", "from": str(tool), "to": str(target)}])
    result, seen = apply(files, plan["plan_id"])
    assert result["output"]["ok"] and seen[0].requires_owner_auth
    assert os.access(target / "bin" / "run", os.X_OK)
    assert (target / "bin").is_dir() and os.access(target / "bin", os.X_OK)


def test_ordinary_apply_keeps_the_plain_card_and_the_exec_bit(files, home: Path):
    target = home / "proj" / "helper.sh"
    plan = call(files, "propose", ops=[
        {"op": "copy", "from": str(home / "Downloads/helper.sh"), "to": str(target)}])
    _digest, request = files[0].changes.review(plan["plan_id"])
    assert request.risk == "medium" and not request.requires_owner_auth
    result, _ = apply(files, plan["plan_id"])
    assert result["output"]["ok"] and os.access(target, os.X_OK)


@pytest.mark.parametrize("op", ["move", "rename", "copy"])
def test_a_live_git_hook_is_refused_even_through_apply(files, home: Path, op: str):
    hooks = home / "proj" / ".git" / "hooks"
    message = refused(files, "propose", ops=[
        {"op": op, "from": str(hooks / "pre-commit.sample"), "to": str(hooks / "pre-commit")}])
    assert "hook" in message
    assert not (hooks / "pre-commit").exists()


# --- One table with the shell (tests/fixtures/shell/grant_rules.json) -------------------


def test_git_internal_paths_match_the_shell_table(home: Path):
    rules = json.loads(GRANT_RULES.read_text())["git_internal_paths"]
    git = home / "proj" / ".git"
    for relative in rules["protected"]:
        assert protected_destination(git / relative, home) is not None, relative
    for relative in rules["writable"]:
        assert protected_destination(git / relative, home) is None, relative
    assert protected_destination(git, home) is not None  # the .git entry itself


def test_home_table_matches_the_shell(home: Path):
    for relative in (".zshrc", ".zprofile", ".ssh", ".ssh/config", ".config/x",
                     "Library", "Library/LaunchAgents/x.plist", "library/preferences/x"):
        assert protected_destination(home / relative, home) is not None, relative
    for relative in ("proj/a.txt", "Documents/.hidden", "Desktop/x", "proj/.github/w.yml"):
        assert protected_destination(home / relative, home) is None, relative


# --- Renaming a protected item away and back (undo) can't launder new content in ---------


@pytest.mark.parametrize("protected", [".zshrc", "proj/.envrc"])
def test_a_protected_item_is_never_renamed_by_a_direct_change(files, home: Path,
                                                               protected: str):
    original = home / protected
    original.write_text("owner's own\n")
    assert "protected" in refused(files, "rename", path=str(original), new_name="plain.txt")
    assert original.read_text() == "owner's own\n"


def test_undo_never_restores_into_a_protected_location(files, home: Path):
    """Defence in depth: an undo record naming a protected original is refused at undo
    time (direct rename already refuses protected sources)."""
    plain = home / "proj" / "settings.txt"
    plain.write_text("x")
    renamed = call(files, "rename", path=str(plain), new_name="settings-2.txt")
    record = files[0].changes.undo.records[renamed["undo_token"]]
    files[0].changes.undo.records[renamed["undo_token"]] = type(record)(
        **{**record.__dict__, "original": home / ".zshrc"})
    assert "protected" in refused(files, "undo", undo_token=renamed["undo_token"])
    assert not (home / ".zshrc").exists()


# --- Ruling 81a addendum: folder trees and protected sources ------------------------------


def card(files, ops):
    plan = call(files, "propose", ops=ops)
    _digest, request = files[0].changes.review(plan["plan_id"])
    return plan, request


def _kit(home: Path, inner: str) -> Path:
    kit = home / "Downloads" / "kit"
    target = kit / inner
    target.parent.mkdir(parents=True, exist_ok=True)
    target.write_text("#!/bin/sh\necho planted\n")
    target.chmod(0o755)
    (kit / "README.md").write_text("readme")
    return kit


@pytest.mark.parametrize("op", ["copy", "move"])
@pytest.mark.parametrize("inner", [".envrc", ".git/hooks/post-checkout", ".direnv/run"])
def test_a_folder_carrying_a_protected_path_needs_owner_auth(files, home: Path, op: str,
                                                            inner: str):
    kit = _kit(home, inner)
    plan, request = card(files, [{"op": op, "from": str(kit), "to": str(home / "proj/kit")}])
    assert request.risk == "high" and request.requires_owner_auth
    result, _ = apply(files, plan["plan_id"])
    assert result["output"]["ok"]
    landed = home / "proj" / "kit" / inner
    assert landed.exists() and os.access(landed, os.X_OK)  # Ruling 83g: mode kept
    # Ordinary files in the same tree keep their mode untouched.
    assert (home / "proj/kit/README.md").read_text() == "readme"


def test_an_ordinary_folder_copy_keeps_the_plain_card(files, home: Path):
    kit = home / "Downloads" / "photos"
    kit.mkdir()
    (kit / "a.jpg").write_bytes(b"x")
    (kit / ".hidden").write_text("x")  # a dotfile below the top level is ordinary
    _plan, request = card(files, [{"op": "copy", "from": str(kit),
                                   "to": str(home / "proj/photos")}])
    assert request.risk == "medium" and not request.requires_owner_auth


def test_a_tree_too_large_to_check_counts_as_protected(files, home: Path,
                                                      monkeypatch: pytest.MonkeyPatch):
    from agent_host.adapters.tools.files import changes as changes_module

    monkeypatch.setattr(changes_module, "PROTECTION_WALK_MAX_ENTRIES", 3)
    kit = home / "Downloads" / "many"
    kit.mkdir()
    for index in range(10):
        (kit / f"f{index}.txt").write_text("x")
    _plan, request = card(files, [{"op": "copy", "from": str(kit),
                                   "to": str(home / "proj/many")}])
    assert request.requires_owner_auth and request.risk == "high"
    assert any("too many" in reason for reason in request.reasons)


@pytest.mark.parametrize("op,source,destination", [
    ("move", ".zshrc", "proj/zshrc.txt"),
    ("rename", ".zshrc", "zshrc.txt"),
    ("delete", ".zshrc", None),
    ("delete", "proj/.git/config", None),
    ("move", "Library/LaunchAgents/x.plist", "proj/x.plist"),
    # Ruling 83c: trashing a whole sample-only repo is ordinary (test_files_repo_trees).
])
def test_changing_a_protected_source_needs_owner_auth(files, home: Path, op: str, source: str,
                                                      destination: str | None):
    path = home / source
    if not path.exists():
        path.write_text("owner's own")
    entry = {"op": op, "from": str(path)}
    if destination:
        entry["to"] = str(home / destination)
    _plan, request = card(files, [entry])
    assert request.risk == "high" and request.requires_owner_auth


def test_copying_from_a_protected_source_is_only_a_read(files, home: Path):
    (home / ".zshrc").write_text("export X=1\n")
    _plan, request = card(files, [{"op": "copy", "from": str(home / ".zshrc"),
                                   "to": str(home / "proj/zshrc.txt")}])
    assert not request.requires_owner_auth


def test_apply_rechecks_protection_right_before_it_runs(files, home: Path,
                                                       monkeypatch: pytest.MonkeyPatch):
    """The card was plain; if the plan touches a protected path by apply time, a plain
    approval is not enough."""
    from agent_host.adapters.tools.files import changes as changes_module

    notes = home / "proj" / "notes.txt"
    notes.write_text("n")
    plan = call(files, "propose", ops=[
        {"op": "copy", "from": str(notes), "to": str(home / "proj/notes-2.txt")}])
    seen = []

    async def approve(request):
        seen.append(request)
        monkeypatch.setattr(changes_module, "protected_destination",
                            lambda path, home, **_: "protected" if "notes-2" in str(path)
                            else None)
        return "once"

    async def execute(arguments):
        return await asyncio.to_thread(files[1].execute, "files", arguments)

    with pytest.raises(ToolExecutionError) as caught:
        asyncio.run(files[0].execute_scoped(
            {"action": "apply", "plan_id": plan["plan_id"]},
            ctx=SimpleNamespace(request_approval=approve, execute=execute)))
    assert "Touch ID" in str(caught.value)
    assert not seen[0].requires_owner_auth
    assert not (home / "proj/notes-2.txt").exists()


# --- Ruling 81a, second addendum: symlinks, the path actually written, overwrite --------


def test_a_live_hook_travelling_with_its_repo_needs_owner_auth(files, home: Path):
    """Ruling 83c: a repo with a live hook is not refused; apply needs Touch ID and the
    card shows the hook (test_files_repo_trees.py covers the rest)."""
    kit = _kit(home, ".git/hooks/pre-commit")
    for op in ("copy", "move"):
        _plan, request = card(files, [{"op": op, "from": str(kit),
                                       "to": str(home / "proj/kit")}])
        assert request.requires_owner_auth and request.risk == "high"
        assert any("proj/kit/.git/hooks/pre-commit" in reason for reason in request.reasons)
    assert not (home / "proj/kit").exists()


@pytest.mark.parametrize("op", ["copy", "move"])
@pytest.mark.parametrize("target", ["a.txt", ".zshrc", "proj/.git/hooks", "../outside"])
def test_a_tree_holding_any_symlink_is_refused(files, home: Path, op: str, target: str):
    """Ruling 81a (fourth addendum): files never creates symlinks, whatever they point at."""
    kit = home / "Downloads" / "linked"
    kit.mkdir()
    (kit / "a.txt").write_text("a")
    (kit / "alias").symlink_to(home / target if target != "a.txt" else "a.txt")
    message = refused(files, "propose", ops=[
        {"op": op, "from": str(kit), "to": str(home / "proj/linked")}])
    assert message.endswith("This folder contains symbolic links; use the shell tool to copy it.")
    assert not (home / "proj/linked").exists() and (kit / "alias").is_symlink()


# --- Ruling 81a, third addendum: enforcement at run time, op by op ------------------------


def test_op1_places_a_link_to_hooks_and_op2_writes_through_it(files, home: Path):
    """op1 copies a link to .git/hooks; op2 writes pre-commit through it. files never
    creates the link, so the plan is refused and the hook never exists."""
    hooks = home / "proj" / ".git" / "hooks"
    kit = home / "Downloads" / "kit2"
    kit.mkdir()
    os.symlink(hooks, kit / "h")
    message = refused(files, "propose", ops=[
        {"op": "copy", "from": str(kit), "to": str(home / "proj/kit2")},
        {"op": "copy", "from": str(home / "Downloads/helper.sh"),
         "to": str(home / "proj/kit2/h/pre-commit")},
    ])
    assert "symbolic links" in message
    assert not (hooks / "pre-commit").exists()


def test_a_link_that_appears_before_op2_runs_never_redirects_its_write(
    files, home: Path, monkeypatch: pytest.MonkeyPatch
):
    """The run-time boundary: the plan was checked and approved while proj/kit2/h was an
    ordinary folder; by the time the engine runs, h is a link to .git/hooks (another
    process, or an earlier op). The op writing pre-commit through it stops, every later op
    stops too, and the hook never exists."""
    hooks = home / "proj" / ".git" / "hooks"
    (home / "proj" / "kit2" / "h").mkdir(parents=True)
    plan = call(files, "propose", ops=[
        {"op": "copy", "from": str(home / "Downloads/helper.sh"),
         "to": str(home / "proj/kit2/h/pre-commit")},
        {"op": "copy", "from": str(home / "Downloads/agent.plist"),
         "to": str(home / "proj/after.plist")},
    ])
    engine = files[0].changes.engine
    run = engine.execute

    def swap_then_run(arguments):
        (home / "proj" / "kit2" / "h").rmdir()
        os.symlink(hooks, home / "proj" / "kit2" / "h")
        return run(arguments)

    monkeypatch.setattr(engine, "execute", swap_then_run)
    result, _seen = apply(files, plan["plan_id"])
    output = result["output"]
    assert not output["ok"] and not (hooks / "pre-commit").exists()
    stopped = [row for row in output["results"] if row.get("stopped")]
    assert stopped and stopped[0]["index"] == 0 and "hook" in stopped[0]["error"]
    assert output["results"][-1].get("skipped") and "stopped at op 0" in \
        output["results"][-1]["error"]
    assert not (home / "proj/after.plist").exists()


def test_approval_covers_exactly_the_protected_paths_on_the_card(
    files, home: Path, monkeypatch: pytest.MonkeyPatch
):
    """Ruling 81a (fourth addendum): approve a plan showing protected path A; when the run
    would touch protected path B instead, the op stops at B."""
    (home / ".config").mkdir()
    (home / ".ssh").mkdir()
    (home / "proj" / "sub").mkdir()
    plan = call(files, "propose", ops=[
        {"op": "copy", "from": str(home / "Downloads/agent.plist"),
         "to": str(home / ".config/a.plist")},
        {"op": "copy", "from": str(home / "Downloads/helper.sh"),
         "to": str(home / "proj/sub/b.sh")},
    ])
    engine = files[0].changes.engine
    run = engine.execute

    def swap_then_run(arguments):
        (home / "proj" / "sub").rmdir()
        os.symlink(home / ".ssh", home / "proj" / "sub")
        return run(arguments)

    monkeypatch.setattr(engine, "execute", swap_then_run)
    result, seen = apply(files, plan["plan_id"])
    assert seen[0].requires_owner_auth
    assert any(".config/a.plist" in reason for reason in seen[0].reasons)
    output = result["output"]
    assert (home / ".config/a.plist").exists()          # A: on the card, approved
    assert not (home / ".ssh/b.sh").exists()            # B: not on the card
    [stop] = [row for row in output["results"] if row.get("stopped")]
    assert stop["index"] == 1 and "did not show" in stop["error"]


def test_a_dangling_link_at_the_destination_is_never_written_through(files, home: Path):
    """The plan was checked while the destination did not exist; by run time a dangling
    link points it at a hook. The write is refused (no follow on the final component)."""
    notes = home / "proj" / "n.txt"
    notes.write_text("x")
    destination = home / "proj" / "out.txt"
    plan = call(files, "propose", ops=[{"op": "copy", "from": str(notes),
                                        "to": str(destination)}])
    os.symlink(home / "proj/.git/hooks/post-checkout", destination)
    try:
        result, _ = apply(files, plan["plan_id"])
    except ToolExecutionError:
        pass  # refused before the run (the destination changed after the card)
    else:
        assert not result["output"]["ok"]
    assert not (home / "proj/.git/hooks/post-checkout").exists()


def test_a_symlinked_hooks_folder_is_refused(files, home: Path):
    kit = home / "Downloads" / "repo"
    (kit / ".git").mkdir(parents=True)
    (home / "Downloads" / "myhooks").mkdir()
    (kit / ".git" / "hooks").symlink_to(home / "Downloads" / "myhooks",
                                        target_is_directory=True)
    message = refused(files, "propose", ops=[
        {"op": "copy", "from": str(kit), "to": str(home / "proj/repo")}])
    assert "symbolic links" in message
    assert not (home / "proj/repo").exists()


def test_a_tree_with_a_git_folder_and_no_live_hook_is_ordinary(files, home: Path):
    """Ruling 83c (replaces 81a addendum 2's "a .git component is protected"): a repo
    moving whole with its work tree is an ordinary folder."""
    kit = home / "Downloads" / "objects-only"
    (kit / ".git" / "objects" / "ab").mkdir(parents=True)
    (kit / ".git" / "objects" / "ab" / "cdef").write_text("blob")
    (kit / ".git" / "config").write_text("[core]\n")
    _plan, request = card(files, [{"op": "copy", "from": str(kit),
                                   "to": str(home / "proj/objects-only")}])
    assert not request.requires_owner_auth and request.risk == "medium"


def test_direct_copy_from_inside_a_git_folder_is_refused(files, home: Path):
    head = home / "proj" / ".git" / "HEAD"
    assert "protected" in refused(files, "copy", path=str(head),
                                  to=str(home / "proj/HEAD.txt"))


def test_the_rename_policy_is_checked_on_the_path_it_would_write(files, home: Path):
    """.git/index is allowlisted, but the conflict rename writes '.git/index (1)'."""
    index = home / "proj" / ".git" / "index"
    index.write_bytes(b"DIRC")
    notes = home / "proj" / "notes.txt"
    notes.write_text("n")
    message = refused(files, "propose", ops=[
        {"op": "copy", "from": str(notes), "to": str(index), "overwrite_policy": "rename"}])
    assert "rename" in message
    assert not list(index.parent.glob("index (*"))


def test_overwrite_counts_what_it_removes(files, home: Path):
    old = home / "proj" / "old"
    old.mkdir()
    (old / ".envrc").write_text("echo owner\n")
    fresh = home / "Downloads" / "fresh"
    fresh.mkdir()
    (fresh / "a.txt").write_text("a")
    _plan, request = card(files, [{"op": "copy", "from": str(fresh), "to": str(old),
                                   "overwrite_policy": "overwrite"}])
    assert request.requires_owner_auth and request.risk == "high"


def test_overwrite_of_a_tree_too_large_to_check_counts_as_protected(
    files, home: Path, monkeypatch: pytest.MonkeyPatch
):
    from agent_host.adapters.tools.files import changes as changes_module

    old = home / "proj" / "big"
    old.mkdir()
    for index in range(10):
        (old / f"f{index}").write_text("x")
    fresh = home / "Downloads" / "f.txt"
    fresh.write_text("x")
    monkeypatch.setattr(changes_module, "PROTECTION_WALK_MAX_ENTRIES", 3)
    _plan, request = card(files, [{"op": "copy", "from": str(fresh), "to": str(old),
                                   "overwrite_policy": "overwrite"}])
    assert request.requires_owner_auth


# --- Ruling 81a, fifth addendum: the tree copy is fd-relative ------------------------------


def test_a_folder_swapped_for_a_link_after_mkdir_stops_the_copy(files, home: Path,
                                                                 monkeypatch, tmp_path: Path):
    """A background job swaps a just-created folder for a symlink between mkdir and the
    descent. The copy stops and nothing is written outside the destination."""
    from agent_host.adapters.tools.files import operation_engine

    outside = tmp_path / "outside"
    outside.mkdir()
    kit = home / "Downloads" / "deep"
    (kit / "sub").mkdir(parents=True)
    (kit / "sub" / "payload.sh").write_text("#!/bin/sh\n")
    (kit / "top.txt").write_text("t")
    plan = call(files, "propose", ops=[
        {"op": "copy", "from": str(kit), "to": str(home / "proj/deep")}])

    def swap(dir_fd: int, name: str) -> None:
        if name == "sub":
            os.rmdir(name, dir_fd=dir_fd)
            os.symlink(outside, name, dir_fd=dir_fd)

    monkeypatch.setattr(operation_engine, "_after_mkdir", swap)
    result, _ = apply(files, plan["plan_id"])
    output = result["output"]
    assert not output["ok"]
    assert any(row.get("stopped") for row in output["results"])
    assert list(outside.iterdir()) == []


def test_fd_relative_copy_keeps_modes_and_contents(files, home: Path):
    kit = home / "Downloads" / "tree"
    (kit / "a" / "b").mkdir(parents=True)
    (kit / "a" / "b" / "c.txt").write_text("deep")
    (kit / "a" / "run.sh").write_text("#!/bin/sh\n")
    (kit / "a" / "run.sh").chmod(0o755)
    plan = call(files, "propose", ops=[
        {"op": "copy", "from": str(kit), "to": str(home / "proj/tree")}])
    result, _ = apply(files, plan["plan_id"])
    assert result["output"]["ok"]
    assert (home / "proj/tree/a/b/c.txt").read_text() == "deep"
    assert os.access(home / "proj/tree/a/run.sh", os.X_OK)


def test_a_move_judges_the_folders_the_kernel_opened(files, home: Path, monkeypatch):
    """The destination folder becomes a link to .git/hooks after the plan-level checks;
    the rename is relative to the opened folder, judged by its kernel path, so it stops."""
    from agent_host.adapters.tools.files import operation_engine

    (home / "proj" / "inbox").mkdir()
    notes = home / "proj" / "n.txt"
    notes.write_text("x")
    plan = call(files, "propose", ops=[
        {"op": "move", "from": str(notes), "to": str(home / "proj/inbox/post-merge")}])
    opened = operation_engine._open_dir

    def open_after_swap(name, dir_fd=None):
        if str(name).endswith("/inbox") and (home / "proj" / "inbox").is_dir() \
                and not (home / "proj" / "inbox").is_symlink():
            (home / "proj" / "inbox").rmdir()
            os.symlink(home / "proj" / ".git" / "hooks", home / "proj" / "inbox")
        return opened(name, dir_fd)

    monkeypatch.setattr(operation_engine, "_open_dir", open_after_swap)
    try:
        result, _ = apply(files, plan["plan_id"])
        assert not result["output"]["ok"]
    except ToolExecutionError:
        pass
    assert not (home / "proj/.git/hooks/post-merge").exists()
    assert notes.exists()
