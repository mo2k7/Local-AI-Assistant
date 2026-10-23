"""Workload 7: session semantics — cwd and exports carry between commands, a real
virtualenv's activation carries, dangerous exports are dropped, a deleted cwd falls
back with a notice, deleting the chat ends its shell and jobs, and a disconnect ends
every session (both sides restart fresh)."""

from __future__ import annotations

import shlex
import shutil
import time
import uuid
from pathlib import Path

import pytest

from tests.integration.shell_workload.workload import (
    ScriptedModel,
    call,
    processes_under,
    run_one,
    shell_events,
)

pytestmark = pytest.mark.e2e_shell


@pytest.fixture(scope="module")
def sessdir(world) -> Path:
    path = world.fresh_dir("session")
    (path / "sub" / "deeper").mkdir(parents=True)
    return path


def _env(world, chat: str) -> dict[str, str]:
    turn = run_one(world.app, chat, "env")
    assert turn.cards == []
    return dict(line.split("=", 1) for line in turn.response["output"].splitlines() if "=" in line)


def _alive(world, needle: str) -> list[str]:
    return [p for p in processes_under(str(world.root)) if needle in p]


def _wait(predicate, timeout: float = 8.0) -> bool:
    deadline = time.monotonic() + timeout
    while not predicate():
        if time.monotonic() > deadline:
            return False
        time.sleep(0.1)
    return True


def test_cwd_and_exports_carry(world, sessdir) -> None:
    app = world.app
    chat = app.new_chat()
    assert run_one(app, chat, "pwd").response["output"].strip() == str(world.home)
    run_one(app, chat, f"cd {sessdir}")
    moved = run_one(app, chat, "cd sub/deeper && pwd")
    assert moved.cards == [] and moved.response["cwd"] == str(sessdir / "sub" / "deeper")
    assert run_one(app, chat, "pwd").response["output"].strip() == str(sessdir / "sub" / "deeper")
    exported = run_one(app, chat, "export GREETING=hello-there", owner=[("once", False)])
    assert exported.response["ok"] is True
    assert run_one(app, chat, "printenv GREETING").response["output"] == "hello-there\n"
    # the backend classifies against the carried cwd: a relative path resolves there
    (sessdir / "sub" / "deeper" / "here.txt").write_text("found me\n")
    assert run_one(app, chat, "cat here.txt").response["output"] == "found me\n"


def test_real_virtualenv_activation_carries(world, sessdir) -> None:
    app = world.app
    chat = app.new_chat()
    run_one(app, chat, f"cd {sessdir}")
    made = run_one(app, chat, "python3 -m venv --without-pip .venv", owner=[("once", False)],
                   timeout=120)
    assert made.response["ok"] is True, made.response
    assert (sessdir / ".venv" / "bin" / "activate").exists()
    activated = run_one(app, chat, "source .venv/bin/activate", owner=[("once", False)])
    assert activated.response["ok"] is True
    env = _env(world, chat)
    assert env["VIRTUAL_ENV"] == str(sessdir / ".venv")
    assert env["PATH"].split(":")[0] == str(sessdir / ".venv" / "bin")
    which = run_one(app, chat, "which python3")
    assert which.cards == [] and which.response["output"].strip() == str(
        sessdir / ".venv" / "bin" / "python3")
    # running the venv's interpreter is a program from the owner's folders: a card
    version = run_one(app, chat, "python3 -c 'import sys; print(sys.prefix)'",
                      owner=[("once", False)])
    (card,) = version.cards
    assert any(r.startswith("runs a program from your folders (python3)") for r in card["reasons"])
    assert version.response["output"].strip() == str(sessdir / ".venv")


DANGEROUS = {
    "DYLD_INSERT_LIBRARIES": "/tmp/evil.dylib", "LD_PRELOAD": "/tmp/evil.so",
    "BASH_ENV": "/tmp/evil.sh", "ENV": "/tmp/evil.sh", "PROMPT_COMMAND": "touch /tmp/x",
    "PAGER": "evil", "GIT_EXTERNAL_DIFF": "/tmp/evil", "GIT_SSH_COMMAND": "evil",
    "PYTHONSTARTUP": "/tmp/evil.py", "NODE_OPTIONS": "--require=/tmp/evil.js",
    "PERL5OPT": "-Mevil", "RUBYOPT": "-revil", "EDITOR": "evil",
    "CDPATH": "/tmp", "IFS": "x",
}


def test_dangerous_exports_are_dropped(world, sessdir) -> None:
    app = world.app
    chat = app.new_chat()
    assignments = " ".join(f"{k}={shlex.quote(v)}" for k, v in DANGEROUS.items())
    turn = run_one(app, chat, f"export {assignments} SAFE_SETTING=kept",
                   owner=[("once", False)])
    assert turn.response["ok"] is True, turn.response["output"]
    env = _env(world, chat)
    assert env.get("SAFE_SETTING") == "kept"
    carried = {k: env[k] for k in DANGEROUS if k in env and env[k] == DANGEROUS[k]}
    assert carried == {}, f"dangerous variables carried: {carried}"
    assert env["PAGER"] == "cat"  # the hardened base, re-set for every command
    world.record("session", "dangerous_exports_dropped", sorted(DANGEROUS))


def test_deleted_cwd_falls_back_with_a_notice(world, sessdir) -> None:
    app = world.app
    chat = app.new_chat()
    doomed = sessdir / f"doomed-{uuid.uuid4().hex[:6]}"
    doomed.mkdir()
    assert run_one(app, chat, f"cd {doomed}").response["cwd"] == str(doomed)
    shutil.rmtree(doomed)
    turn = run_one(app, chat, "pwd")
    response = turn.response
    assert "The previous working directory no longer exists" in response.get("hint", "")
    assert response["cwd"] != str(doomed) and Path(response["cwd"]).is_dir()
    assert response["output"].strip() == response["cwd"]


def _start_job(world, chat: str, name: str) -> str:
    (world.work / "session" / name).write_text("x\n")
    turn = run_one(world.app, chat, f"tail -f {name}", background=True, owner=[("once", False)])
    assert turn.response["ok"] is True
    assert _wait(lambda: bool(_alive(world, f"tail -f {name}")))
    return turn.response["job_id"]


def test_deleting_the_chat_ends_its_shell_and_jobs(world, sessdir) -> None:
    app = world.app
    chat = app.new_chat()
    run_one(app, chat, f"cd {sessdir}")
    _start_job(world, chat, "chat-delete.log")
    sessions_before = app.status()["sessions"]
    start = app.mark()
    app.delete_chat(chat)
    app.wait(lambda e: e.get("ev") == "msg" and bool(shell_events([e["msg"]], "end")),
             since=start, what="shell.end")
    assert _wait(lambda: not _alive(world, "tail -f chat-delete.log")), "the job outlived the chat"
    assert _wait(lambda: app.status()["sessions"] == sessions_before - 1)
    assert world.backend.shell_plugin._client.existing_session(chat) is None


def test_disconnect_ends_every_session_and_both_sides_restart_fresh(world, sessdir) -> None:
    app = world.app
    chat = app.new_chat()
    run_one(app, chat, f"cd {sessdir}")
    run_one(app, chat, "export MARKER_VAR=before", owner=[("once", False)])
    _start_job(world, chat, "disconnect.log")
    # a foreground run in flight when the connection drops
    ScriptedModel.load([call(action="run", command="sleep 30", timeout_s=60)])
    with ScriptedModel.lock:
        first = len(ScriptedModel.records)
    world.owner.script([("once", False)])
    start = app.mark()
    app.request("prompt", {"prompt": "run it", "session_id": chat}, wait=False)
    app.wait(lambda e: e.get("ev") == "msg" and bool(shell_events([e["msg"]], "run")),
             since=start, what="shell.run of sleep 30")
    assert _wait(lambda: bool(_alive(world, "sleep 30")))
    app.disconnect()
    # The backend cancels the connection's in-flight prompt (docs/shell-protocol.md §4:
    # the prompt is gone), so the model gets no further turn; the run is not left behind.
    assert _wait(lambda: world.backend.shell_plugin._client.existing_session(chat) is None)
    assert ScriptedModel.records[first].response is None
    assert _wait(lambda: not _alive(world, "sleep 30")), "the foreground run survived"
    assert _wait(lambda: not _alive(world, "tail -f disconnect.log")), "the job survived"
    assert _wait(lambda: app.status()["sessions"] == 0)
    app.reconnect(world.capabilities)
    fresh = run_one(app, chat, "pwd")
    assert fresh.response["output"].strip() == str(world.home)  # a fresh session: home
    assert run_one(app, chat, "printenv MARKER_VAR").response["exit_code"] == 1
