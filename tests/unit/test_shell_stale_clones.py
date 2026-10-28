"""A workspace clone may only be reused against the baseline that knows it.

The registry takes a fresh baseline of the real folder whenever it has none for a workspace
(its first edit run, after the backend restarted, or after the workspace fell out of its
16-workspace memory). A clone the app kept from before was made against an older state of
the folder: reusing it, the agent edits stale files, and the landing (comparing the real
folder with the fresh baseline) sees no conflict and overwrites the owner's newer files. So
every fresh baseline is marked `fresh` on the wire, and the app clones that folder anew."""

from __future__ import annotations

import shutil
from pathlib import Path

import pytest

from agent_host.adapters.tools.shell.lander import Lander, LandingUndo
from agent_host.adapters.tools.shell.workspaces import WorkspaceRegistry

TASK = "task-" + "d" * 32


@pytest.fixture()
def env(tmp_path: Path) -> dict:
    home = tmp_path / "home"
    real = home / "proj"
    base = home / "Library" / "Caches" / "com.aiagent.AIAgentApp" / "workspaces"
    trash = home / ".Trash"
    for path in (real, base, trash):
        path.mkdir(parents=True)
    (real / "a.txt").write_text("owner v1\n")
    lander = Lander(home=home, allowed_roots=[real], trash_dir=trash, workspaces_base=base,
                    undo=LandingUndo())
    return {"real": real, "base": base, "lander": lander}


def test_a_fresh_baseline_is_marked_for_the_app_to_clone_anew(env) -> None:
    root = str(env["real"])
    registry = WorkspaceRegistry(lander=env["lander"])
    assert registry.prepare(TASK, [root]) == [{"root": root, "paths": [], "fresh": True}]
    assert registry.prepare(TASK, [root]) == []  # the same baseline: the clone may be reused
    (env["real"] / "a.txt").write_text("owner v2\n")
    assert registry.prepare(TASK, [root]) == [{"root": root, "paths": ["a.txt"]}]


def test_a_workspace_that_fell_out_of_memory_is_fresh_again(env) -> None:
    # Regression: the 16-workspace memory dropped a live task's baseline; its next edit run
    # took a fresh one while the app reused the task's older clone.
    root = str(env["real"])
    registry = WorkspaceRegistry(lander=env["lander"], max_workspaces=1)
    registry.prepare(TASK, [root])
    registry.prepare("task-other", [root])  # evicts TASK
    assert registry.prepare(TASK, [root]) == [{"root": root, "paths": [], "fresh": True}]


def test_after_a_backend_restart_a_reused_clone_never_overwrites_newer_files(env) -> None:
    # The owner's data-loss path, end to end through the real registry and lander: a clone
    # made at v1, the owner moves the real file to v2, the backend restarts (a new registry),
    # the agent's edit of the stale clone must not land over v2.
    root, real = str(env["real"]), env["real"]
    first = WorkspaceRegistry(lander=env["lander"])
    first.prepare(TASK, [root])
    clone = env["base"] / TASK / "0"
    clone.parent.mkdir(parents=True)
    shutil.copytree(real, clone)                     # the app's clone, at v1
    (real / "a.txt").write_text("owner v2\n")        # the owner keeps working
    restarted = WorkspaceRegistry(lander=env["lander"])  # the backend restarted
    refresh = restarted.prepare(TASK, [root])
    assert {"root": root, "paths": [], "fresh": True} in refresh  # the app must clone anew
