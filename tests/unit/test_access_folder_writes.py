"""Workspaces with several folders, slice B: a project's host shell writes only inside its
own editable folders. The real access store, the real classifier and the real shell plugin;
the app is the fake that answers `shell.run` (its sandbox is proven in Swift:
`ShellWriteRootsSandboxTests`). Reads are not narrowed on the host until the VM shell
replaces it (Phase J), so `allowed_roots` stays every granted folder."""

from __future__ import annotations

import contextlib
import os
import time
from pathlib import Path
from typing import Any

import pytest

from agent_host.adapters.access.store import AccessStateStore
from agent_host.adapters.tools.shell.allow_store import ExactCommandAllowStore
from agent_host.adapters.tools.shell.plugin import (
    EDIT_OUTSIDE_TEXT, NO_EDITABLE_FOLDER_TEXT, OTHER_WORKSPACE_TEXT, READ_ONLY_FOLDER_TEXT,
    WRITE_ROOTS_UNAVAILABLE, ShellPlugin,
)
from agent_host.adapters.tools.shell.session_client import ShellJob, ShellSessionClient
from agent_host.contracts.ports.access import bind_workspace, reset_workspace
from agent_host.contracts.types.agent_environment import AccessMode
from agent_host.contracts.types.domain import ExecutionMode
from agent_host.contracts.types.result import Success
from agent_host.contracts.types.tool_context import ShellToolContext
from tests.unit.test_shell_edit_landing import ADDR, EditApp

CAPS = frozenset({"shell", "shell.install_protection.v1", "shell.write_roots.v1"})


@pytest.fixture()
def w(tmp_path: Path) -> dict[str, Any]:
    home = (tmp_path / "home").resolve()
    site, ref, other = home / "site", home / "ref", home / "work" / "other"
    for folder in (site, ref, other):
        folder.mkdir(parents=True)
        (folder / "notes.txt").write_text("hello\n")
    granted = [str(site), str(ref), str(other)]
    client = ShellSessionClient(home=str(home), base_path="/usr/bin:/bin",
                                hard_denied_writes=[str(tmp_path / "backend")],
                                allowed_roots=granted, done_grace_s=1.0, stop_wait_s=0.2, poll_s=0.01)
    store = AccessStateStore(tmp_path / "access" / "modes.bin", b"k" * 32)
    # "site": a working folder and a reference folder kept Read Only; "other": another project.
    store.set("site", AccessMode.EDIT, None)
    store.add_folder("site", str(site))
    store.add_folder("site", str(ref), read_only=True)
    store.set("other", AccessMode.EDIT, None)
    store.add_folder("other", str(other))
    plugin = ShellPlugin()
    plugin.configure(client=client, allowed_roots=granted, home=home, access=store,
                     allow_store=ExactCommandAllowStore(tmp_path / "allow.bin", b"k" * 32),
                     audit=lambda event, data: None)
    client.session("chat-1", ADDR).cwd = str(site)
    return {"plugin": plugin, "client": client, "app": EditApp(client, home), "store": store,
            "home": home, "site": site, "ref": ref, "other": other, "granted": granted}


async def _run(w: dict[str, Any], command: str, workspace: str, *, caps: frozenset[str] = CAPS,
               action: dict[str, Any] | None = None) -> tuple[dict[str, Any], list[Any]]:
    cards: list[Any] = []

    async def approve(request: Any) -> str:
        cards.append(request)
        return "once"

    ctx = ShellToolContext(
        request_id="req-1", session_id="chat-1", client_address=ADDR,
        execution_mode=ExecutionMode.DIRECT, request_approval=approve,
        send_event=w["app"].send_event, send_control=w["app"].send_control,
        client_connected=lambda: True, client_capabilities=caps,
        timeout_exempt=contextlib.nullcontext)
    token = bind_workspace(workspace)
    try:
        result = await w["plugin"].execute(action or {"action": "run", "command": command}, ctx=ctx)
    finally:
        reset_workspace(token)
    assert isinstance(result, Success)
    return result.value, cards


@pytest.mark.asyncio
async def test_a_projects_run_writes_only_in_its_editable_folders(w) -> None:
    result, cards = await _run(w, "ls", "site")
    assert result["ok"] is True and cards == []
    payload = w["app"].runs[-1]
    # The sandbox writes only in the working folder: never the Read Only reference folder,
    # never another project's folder. Reads (and the cwd) keep every granted folder (J).
    assert payload["write_roots"] == [str(w["site"])]
    assert payload["allowed_roots"] == w["granted"]
    # Slice C: the VM run sees the project's folders only, its Read Only one included.
    assert payload["visible_roots"] == sorted([str(w["site"]), str(w["ref"])])


@pytest.mark.asyncio
@pytest.mark.parametrize("mode", [AccessMode.EDIT, AccessMode.FULL])
@pytest.mark.parametrize("command", [
    "cp notes.txt {other}/planted.txt",
    "mkdir {other}/planted",
    "git init {other}/planted",
    "rm -rf {work}",  # holds the other project's folder
])
async def test_a_projects_shell_cant_write_into_another_projects_folder(w, mode, command) -> None:
    # Security test (with slice B): in Edit the write used to be an inside write (a card-free
    # VM edit), and in Full an outside write runs without a card; both are refused now.
    w["store"].set("site", mode, None)
    text = command.format(other=w["other"], work=w["other"].parent)
    result, cards = await _run(w, text, "site")
    assert result["ok"] is False and result["refused"] == OTHER_WORKSPACE_TEXT
    assert cards == [] and w["app"].runs == []
    assert sorted(os.listdir(w["other"])) == ["notes.txt"]


@pytest.mark.asyncio
async def test_the_other_project_still_writes_its_own_folder(w) -> None:
    w["store"].set("other", AccessMode.FULL, None)
    w["client"].session("chat-1", ADDR).cwd = str(w["other"])
    result, cards = await _run(w, "touch planted.txt", "other")
    assert "refused" not in result or result["refused"] is None
    assert w["app"].runs[-1]["write_roots"] == [str(w["other"])]


@pytest.mark.asyncio
async def test_the_read_only_reference_folder_is_read_but_never_written(w) -> None:
    w["client"].session("chat-1", ADDR).cwd = str(w["ref"])
    result, cards = await _run(w, "cat notes.txt", "site")
    assert result["ok"] is True and w["app"].runs[-1]["cwd"] == str(w["ref"])
    w["app"].runs.clear()
    result, cards = await _run(w, "touch new.txt", "site")
    assert result["refused"] == READ_ONLY_FOLDER_TEXT
    assert cards == [] and w["app"].runs == [] and not (w["ref"] / "new.txt").exists()


@pytest.mark.asyncio
async def test_a_write_outside_every_project_folder_is_refused_in_edit(w, tmp_path) -> None:
    outside = tmp_path / "loose"
    outside.mkdir()
    result, cards = await _run(w, f"cp notes.txt {outside}/x.txt", "site")
    assert result["refused"] == EDIT_OUTSIDE_TEXT and cards == [] and w["app"].runs == []


@pytest.mark.asyncio
async def test_a_project_without_folders_writes_nowhere(w) -> None:
    for folder in (w["site"], w["ref"]):
        w["store"].remove_folder("site", str(folder))
    await _run(w, "ls", "site")
    assert w["app"].runs[-1]["write_roots"] == []  # fail closed: nothing writable
    assert w["app"].runs[-1]["visible_roots"] == []  # and nothing visible in the VM
    w["app"].runs.clear()
    # A write the classifier resolves is an outside write; one it can't (sed's script) would
    # be a card-free VM edit, which has no folder to clone. Neither runs.
    result, cards = await _run(w, "cp notes.txt copy.txt", "site")
    assert result["refused"] == EDIT_OUTSIDE_TEXT
    result, cards = await _run(w, "sed -i s/hello/bye/ notes.txt", "site")
    assert result["refused"] == NO_EDITABLE_FOLDER_TEXT
    assert w["app"].runs == [] and cards == []
    assert sorted(os.listdir(w["site"])) == ["notes.txt"]
    assert (w["site"] / "notes.txt").read_text() == "hello\n"


@pytest.mark.asyncio
async def test_a_write_the_classifier_cant_see_is_left_to_the_narrowed_sandbox(w) -> None:
    # In Full, sed's in-place target isn't resolved, so no check here can see it: the run
    # goes to the app with write_roots of this project only and no outside-write grant, and
    # the sandbox denies the write (ShellWriteRootsSandboxTests runs that for real).
    w["store"].set("site", AccessMode.FULL, None)
    result, cards = await _run(w, f"sed -i s/hello/bye/ {w['other']}/notes.txt", "site")
    payload = w["app"].runs[-1]
    assert cards == [] and "vm" not in payload  # Full: the host engine, card-free
    assert payload["write_roots"] == [str(w["site"])] and payload["extra_write_paths"] == []


@pytest.mark.asyncio
@pytest.mark.parametrize("workspace", ["general", "never-set-up"])
async def test_general_and_a_workspace_never_set_up_keep_every_granted_folder(w, workspace) -> None:
    await _run(w, "ls", workspace)
    payload = w["app"].runs[-1]
    assert "write_roots" not in payload and payload["allowed_roots"] == w["granted"]
    assert "visible_roots" not in payload


@pytest.mark.asyncio
async def test_an_app_that_cant_narrow_the_sandbox_runs_nothing_for_a_project(w) -> None:
    old_app = frozenset({"shell", "shell.install_protection.v1"})
    result, cards = await _run(w, "ls", "site", caps=old_app)
    assert result["ok"] is False and result["output"] == WRITE_ROOTS_UNAVAILABLE
    assert w["app"].runs == [] and cards == []
    await _run(w, "ls", "general", caps=old_app)  # nothing to narrow: as before
    assert len(w["app"].runs) == 1


@pytest.mark.asyncio
async def test_every_run_of_a_project_chat_sends_the_same_roots(w, tmp_path) -> None:
    # The app restarts a chat's shell (killing its jobs) when the roots change, so a log
    # read must carry exactly what the commands did.
    await _run(w, "ls", "site")
    log = tmp_path / "job.log"
    log.write_text("started\n")
    status = log.stat()
    session = w["client"].session("chat-1", ADDR)
    session.jobs["job-1"] = ShellJob(command="sleep 100", started_at=time.time(), running=False,
                                     log_path=str(log), log_device=status.st_dev,
                                     log_inode=status.st_ino)
    await _run(w, "", "site", action={"action": "logs", "job_id": "job-1"})
    first, log_read = w["app"].runs[0], w["app"].runs[-1]
    assert log_read.get("log_read_job_id") == "job-1"
    assert (log_read["write_roots"], log_read["allowed_roots"]) == (
        first["write_roots"], first["allowed_roots"])


@pytest.mark.asyncio
async def test_a_store_that_cant_say_who_holds_a_folder_refuses(w) -> None:
    store = w["store"]

    def broken(path: str, *, besides: str | None = None) -> str | None:
        raise OSError("unreadable")

    store.holder_of = broken  # type: ignore[method-assign]
    w["store"].set("site", AccessMode.FULL, None)
    result, _ = await _run(w, f"cp notes.txt {w['other']}/planted.txt", "site")
    assert result["refused"] == OTHER_WORKSPACE_TEXT and w["app"].runs == []
