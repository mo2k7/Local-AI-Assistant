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


# --- files apply: a protected destination needs Touch ID, and never gets an exec bit ---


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


def test_apply_never_leaves_an_exec_bit_on_a_protected_destination(files, home: Path):
    target = home / ".local" / "helper.sh"
    target.parent.mkdir()
    plan = call(files, "propose", ops=[
        {"op": "copy", "from": str(home / "Downloads/helper.sh"), "to": str(target)}])
    result, _ = apply(files, plan["plan_id"])
    assert result["output"]["ok"]
    assert stat.S_IMODE(target.stat().st_mode) & 0o111 == 0
    # The source keeps its own mode.
    assert stat.S_IMODE((home / "Downloads/helper.sh").stat().st_mode) & 0o100


def test_apply_folder_into_a_protected_destination_strips_every_exec_bit(files, home: Path):
    tool = home / "Downloads" / "tool"
    (tool / "bin").mkdir(parents=True)
    script = tool / "bin" / "run"
    script.write_text("#!/bin/sh\n")
    script.chmod(0o755)
    target = home / ".config" / "tool"
    target.parent.mkdir()
    plan = call(files, "propose", ops=[
        {"op": "copy", "from": str(tool), "to": str(target)}])
    result, _ = apply(files, plan["plan_id"])
    assert result["output"]["ok"]
    assert stat.S_IMODE((target / "bin" / "run").stat().st_mode) & 0o111 == 0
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
