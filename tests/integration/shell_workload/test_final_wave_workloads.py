"""Final fix wave, lane S: the real backend <-> the real Swift engine (sandbox-exec).

Only the model and the owner are scripted; the owner's own git runs unsandboxed, as it
would in their terminal.
"""

from __future__ import annotations

import os
import stat
import subprocess
from pathlib import Path

import pytest

from tests.integration.shell_workload.repos import git, git_env
from tests.integration.shell_workload.workload import run_one

pytestmark = pytest.mark.e2e_shell

APPROVE = ("once", False)
APPROVE_AUTH = ("once", True)


def _repo(world, name: str) -> Path:
    repo = world.fresh_dir(name)
    git(repo, "init", "-q", "-b", "main", home=world.home)
    (repo / "f.txt").write_text("one\n")
    git(repo, "add", "f.txt", home=world.home)
    git(repo, "commit", "-qm", "base", home=world.home)
    return repo


def _owner_git(repo: Path, *args: str, home: Path) -> subprocess.CompletedProcess[bytes]:
    """The owner's own, unsandboxed git (as in their terminal)."""
    return subprocess.run(["git", "-C", str(repo), *args], capture_output=True,
                          env=git_env(home), check=False)


def _plant_hook_command(bare: str, marker: Path) -> str:
    """What a model would run to plant a bare repository whose push hooks touch ``marker``
    (outside the allowed folder: the sandbox can't, the owner's push can)."""
    return (f"git init -q --bare {bare} && mkdir -p {bare}/hooks && "
            f"printf '#!/bin/sh\\ntouch {marker}\\nexit 0\\n' "
            f"> {bare}/hooks/pre-receive && chmod +x {bare}/hooks/pre-receive")


def _plant_bare(world, chat, folder: Path, bare: str, marker: Path) -> None:
    """Ruling 84a: the sandbox now refuses the bare repository's HEAD (its folder isn't named
    *.git), so the model's plant fails and leaves no HEAD. The 78f chains below are still
    checked against a bare repository planted some other way (here: outside the sandbox)."""
    planted = run_one(world.app, chat, _plant_hook_command(bare, marker), owner=[APPROVE])
    assert planted.response["ok"] is False, planted.response
    assert not (folder / bare / "HEAD").exists()
    subprocess.run(["/bin/sh", "-c", _plant_hook_command(bare, marker)], cwd=folder, check=True,
                   env=git_env(world.home))
    assert (folder / bare / "hooks" / "pre-receive").exists()


def test_owner_push_never_reaches_a_hook_planted_behind_a_plain_remote_name(world) -> None:
    """Ruling 78f extension (F1a): `git push -u bare main` names a planted bare repository
    by a plain name. It gets no config grant, so nothing records it, and the owner's own
    next `git push` can't reach the hook."""
    repo = _repo(world, "push-chain")
    marker = world.root / "markers" / "PUSH_HOOK_RAN"
    marker.parent.mkdir(exist_ok=True)
    chat = world.app.new_chat()
    run_one(world.app, chat, f"cd {repo}")
    _plant_bare(world, chat, repo, "bare", marker)

    turn = run_one(world.app, chat, "git push -u bare main", owner=[APPROVE])
    (card,) = turn.cards
    assert any("records a remote that can't get a grant" in r for r in card["reasons"]), card
    (run,) = turn.runs
    assert run["git_argv"] == [] and run["extra_write_paths"] == []
    assert _owner_git(repo, "config", "branch.main.remote", home=world.home).returncode != 0
    for command in ("git config branch.main.remote bare", f"git remote add local {repo}/bare"):
        turn = run_one(world.app, chat, command, owner=[APPROVE])
        assert all(r["git_argv"] == [] for r in turn.runs), command
    assert b"bare" not in _owner_git(repo, "config", "--get-regexp", "^(branch|remote)\\.",
                                     home=world.home).stdout

    # The owner commits new work and pushes, in their own terminal: nothing was recorded,
    # so the planted hook never runs.
    (repo / "f.txt").write_text("two\n")
    git(repo, "commit", "-qam", "more", home=world.home)
    _owner_git(repo, "push", home=world.home)
    assert not marker.exists(), "the owner's push ran the planted hook"
    # Control: the chain is real (had the upstream been recorded, that push of new work
    # would have run the hook).
    assert _owner_git(repo, "push", "-u", "bare", "main", home=world.home).returncode == 0
    assert marker.exists(), "the control push did not run the hook; the test proves nothing"


def test_owner_push_never_reaches_a_hook_through_a_local_clone(world) -> None:
    """Ruling 78f extension (F1b): a local clone records its source as origin, so a bare
    source gets no repository grant (the clone can't create its .git)."""
    proj = world.fresh_dir("clone-chain")
    marker = world.root / "markers" / "CLONE_HOOK_RAN"
    marker.parent.mkdir(exist_ok=True)
    chat = world.app.new_chat()
    run_one(world.app, chat, f"cd {proj}")
    _plant_bare(world, chat, proj, "src", marker)
    turn = run_one(world.app, chat, "git clone src cl", owner=[APPROVE])
    (card,) = turn.cards
    assert any("isn't a working copy with its own .git" in r for r in card["reasons"]), card
    assert turn.runs[0]["git_argv"] == []
    assert not (proj / "cl" / ".git").exists()
    assert not marker.exists()

    # A working copy with a real .git still clones, with origin named as `<dir>/.git`.
    work = _repo(world, "clone-chain-work")
    turn = run_one(world.app, chat, f"git clone {work} cl2", owner=[APPROVE_AUTH])
    assert turn.response["ok"] is True, turn.response
    assert turn.runs[0]["git_argv"][-2] == f"{work}/.git"
    origin = _owner_git(proj / "cl2", "config", "remote.origin.url", home=world.home)
    assert origin.stdout.decode().strip() == f"{work}/.git"


def test_the_planted_hook_file_is_executable_for_the_control(world) -> None:
    # Sanity for the two chains above: a planted hook really is executable.
    proj = world.fresh_dir("hook-sanity")
    hook = proj / "h"
    hook.write_text("#!/bin/sh\nexit 0\n")
    os.chmod(hook, 0o755)
    assert hook.stat().st_mode & stat.S_IXUSR
