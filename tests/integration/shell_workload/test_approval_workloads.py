"""Workload 6: approvals end to end — the T0 card (tool_call pending → tool.confirm),
once / deny / always, the exact-command allow list, network, outside-folder writes,
sudo with and without Touch ID for sudo, and privileged-argv injection (at the backend,
and forged straight at the app)."""

from __future__ import annotations

import time
from pathlib import Path

import pytest

from agent_host.adapters.tools.shell.classifier import NETWORK_CARD_TEXT
from tests.integration.shell_workload.workload import call, run_one

pytestmark = pytest.mark.e2e_shell

DENIED = ("The owner denied running this command, so nothing ran. Don't retry it; adapt "
          "your plan or tell the owner what you couldn't do.")


@pytest.fixture(scope="module")
def apprdir(world) -> Path:
    return world.fresh_dir("approvals")


@pytest.fixture
def chat(world, apprdir) -> str:
    chat = world.app.new_chat()
    run_one(world.app, chat, f"cd {apprdir}")
    return chat


def _decisions(world, since: int) -> list[str]:
    return [e["data"]["decision"] for e in world.backend.audit_events()[since:]
            if e["data"].get("phase") == "decision"]


def test_once_deny_and_retry(world, apprdir, chat) -> None:
    app = world.app
    (apprdir / "notes.txt").write_text("n\n")
    (apprdir / "keep.txt").write_text("k\n")
    audit_start = len(world.backend.audit_events())
    once = run_one(app, chat, "rm notes.txt", owner=[("once", False)])
    (card,) = once.cards
    assert card["_tool"] == "shell" and card["title"] == "Run command"
    assert card["detail"] == "rm notes.txt" and card["reasons"] == ["deletes files"]
    assert (card["risk"], card["requires_owner_auth"], card["offers_always"]) == (
        "medium", False, True)
    assert once.response["ok"] is True and not (apprdir / "notes.txt").exists()

    # Denied: nothing runs, and the model is told not to retry. Ruling 76c: a retry of the
    # same command in the same prompt is auto-denied without a second card.
    from agent_host.adapters.tools.shell.plugin import STICKY_DENY_TEXT

    denied = app.turn(chat, [call(action="run", command="rm keep.txt"),
                             call(action="run", command="rm keep.txt")],
                      owner=[("deny", False)])
    assert [r["output"] for r in denied.responses] == [DENIED, STICKY_DENY_TEXT]
    assert len(denied.cards) == 1 and denied.runs == []
    assert (apprdir / "keep.txt").exists()
    assert _decisions(world, audit_start) == ["once", "deny", "sticky_deny"]
    world.record("approvals", "deny_is_sticky_within_a_turn", True)


def test_always_allow_exact_command_only(world, apprdir, chat) -> None:
    app = world.app
    first = run_one(app, chat, "touch built.flag", owner=[("always", False)])
    assert [c["offers_always"] for c in first.cards] == [True] and first.response["ok"]
    again = run_one(app, chat, "touch built.flag")
    assert again.cards == [] and again.response["ok"] is True  # exact re-run: card-less
    spaced = run_one(app, chat, "  touch built.flag  ")  # normalised: the same command
    assert spaced.cards == []
    variant = run_one(app, chat, "touch built.flog", owner=[("deny", False)])
    assert len(variant.cards) == 1 and variant.runs == []  # a 1-character variant is carded
    longer = run_one(app, chat, "touch built.flag; rm -rf .", owner=[("deny", False)])
    assert len(longer.cards) == 1 and longer.runs == []
    listed = app.result("shell.allow_list", {})["commands"]
    assert "touch built.flag" in listed
    # a background run of the allowed command is never covered by "always"
    bg = run_one(app, chat, "touch built.flag", background=True, owner=[("deny", False)])
    assert len(bg.cards) == 1 and bg.cards[0]["offers_always"] is False
    # revoking it in Settings brings the card back
    removed = app.result("shell.allow_remove", {"command": "touch built.flag"})
    assert "touch built.flag" not in removed["commands"]
    back = run_one(app, chat, "touch built.flag", owner=[("deny", False)])
    assert len(back.cards) == 1


def test_network_command(world, chat) -> None:
    """Per docs/shell-protocol.md §5 a network command is a medium card WITHOUT Touch ID
    (high + Touch ID is sudo, outside-folder and protected .git writes). The approved run
    gets allow_network; nothing listens on the port, so no traffic leaves the machine."""
    turn = run_one(world.app, chat, "curl -sS -m 2 http://127.0.0.1:9/", owner=[("once", False)])
    (card,) = turn.cards
    assert card["reasons"] == [NETWORK_CARD_TEXT + " (curl)"]
    assert (card["risk"], card["requires_owner_auth"]) == ("medium", False)
    assert turn.runs[0]["allow_network"] is True
    assert "Failed to connect to 127.0.0.1 port 9" in turn.response["output"]
    world.record("approvals", "network_card_tier", {
        "risk": card["risk"], "requires_owner_auth": card["requires_owner_auth"]})
    # without approval-for-network the sandbox blocks it (a read-only tool can't reach out)
    blocked = run_one(world.app, chat, "git ls-remote http://127.0.0.1:9/x.git",
                      owner=[("deny", False)])
    assert blocked.runs == []


def test_outside_root_write_needs_touch_id(world, chat) -> None:
    target = world.home / "outside.txt"
    command = f"echo hi > {target}"
    without = run_one(world.app, chat, command, owner=[("once", False)])
    (card,) = without.cards
    assert (card["risk"], card["requires_owner_auth"], card["offers_always"]) == (
        "high", True, False)
    assert f"allows writes to: {target}" in card["reasons"]
    assert without.runs == [] and without.response["output"] == DENIED
    assert not target.exists()
    always = run_one(world.app, chat, command, owner=[("always", True)])
    assert always.runs == []  # "always" on a card that doesn't offer it is a denial
    with_auth = run_one(world.app, chat, command, owner=[("once", True)])
    assert with_auth.runs[0]["extra_write_paths"] == [str(target)]
    assert with_auth.response["ok"] is True and target.read_text() == "hi\n"
    # the grant was for that one run: the same write without a card hits the sandbox
    sneaky = run_one(world.app, chat, f"cp /dev/null {target}", owner=[("once", False)])
    assert sneaky.runs == [] or "Operation not permitted" in sneaky.response["output"]


def test_sudo_without_touch_id_for_sudo_is_refused_with_guidance(world, chat) -> None:
    turn = run_one(world.app, chat, "sudo ls /var/root")
    assert turn.cards == [] and turn.runs == []
    assert "Touch ID for sudo is not set up" in turn.response["output"]
    assert "pam_tid.so" in turn.response["output"]


INJECTIONS = [
    ("sudo ls; id", "one simple command"),
    ("sudo ls && id", "one simple command"),
    ("sudo ls | cat", "one simple command"),
    ("sudo $(echo ls)", "one simple command"),
    ("sudo `id`", "one simple command"),
    ("sudo ls\nid", "one simple command"),
    ("sudo ls 'a;b'", "one simple command"),
    ("sudo ls > /tmp/x", "one simple command"),
    ("sudo -u root ls", "sudo options aren't supported"),
    ("sudo -E ls", "sudo options aren't supported"),
    ("sudo FOO=1 ls", "name the program"),
    ("sudo -s", "interactive root shell"),
    ("sudo -i", "interactive root shell"),
    ("sudo -S ls", "Touch ID"),
    ("sudo -A ls", "Touch ID"),
]


@pytest.fixture
def sudo_capable(world):
    world.app.register([*world.capabilities, "shell.sudo_touch_id"])
    yield
    world.app.register(world.capabilities)


def test_sudo_with_touch_id_and_argv_injection(world, chat, sudo_capable) -> None:
    app = world.app
    for command, why in INJECTIONS:
        turn = run_one(app, chat, command)
        assert turn.cards == [] and turn.runs == [], command
        assert why in turn.response["output"], (command, turn.response["output"])
    # A well-formed sudo: a Touch ID card showing exactly what runs (with -k)
    denied = run_one(app, chat, "sudo ls -la /var/root", owner=[("once", False)])
    (card,) = denied.cards
    assert card["detail"] == "sudo -k ls -la /var/root"
    assert (card["risk"], card["requires_owner_auth"], card["offers_always"]) == (
        "high", True, False)
    assert denied.runs == []
    # Approved with Touch ID: the app execs the argv directly (here the harness's
    # /bin/echo stand-in for /usr/bin/sudo, so nothing runs as root), never via a shell.
    for i in range(5):
        ran = run_one(app, chat, f"sudo whoami run{i}", owner=[("once", True)])
        (run,) = ran.runs
        assert run["privileged"] is True and run["privileged_argv"] == [
            "sudo", "-k", "whoami", f"run{i}"]
        assert ran.response["output"] == f"-k -- whoami run{i}\n", ran.response


FORGED = [
    {"privileged": True, "privileged_argv": ["sudo", "ls"]},
    {"privileged": True, "privileged_argv": ["sudo", "-k", "ls;id"]},
    {"privileged": True, "privileged_argv": ["sudo", "-k", "ls", "$(id)"]},
    {"privileged": True, "privileged_argv": ["sudo", "-k", "-u", "root", "ls"]},
    {"privileged": True, "privileged_argv": ["sudo", "-k", "FOO=1", "ls"]},
    {"privileged": True, "privileged_argv": ["sudo", "-k", "ls\nid"]},
    {"privileged": True, "privileged_argv": ["/usr/bin/sudo", "-k", "ls"]},
    {"privileged": False, "privileged_argv": ["sudo", "-k", "ls"]},
    {"privileged": True, "privileged_argv": ["sudo", "-k", "ls"], "background": True},
    {"privileged": True, "privileged_argv": ["sudo", "-k", "ls"],
     "env_overrides": {"GIT_NO_LAZY_FETCH": "1"}},
    {"privileged": False, "privileged_argv": [], "env_overrides": {"BASH_ENV": "/tmp/x"}},
]


def test_forged_privileged_runs_are_refused_by_the_app(world, apprdir) -> None:
    """A compromised backend can't get past the app's own checks (ShellRunPayload)."""
    app = world.app
    base = {"session_id": "forged-session", "command": "ls", "timeout_s": 5,
            "background": False, "extra_write_paths": [], "allow_network": False,
            "allow_open": False, "base_path": "/usr/bin:/bin:/usr/sbin:/sbin",
            "allowed_roots": [str(world.work)], "home": str(world.home), "cwd": str(apprdir)}
    for i, extra in enumerate(FORGED):
        run_id = f"shell-forged-{i}"
        app.op({"op": "inject", "action": "run", "payload": {**base, **extra, "run_id": run_id}})
        deadline = time.monotonic() + 5
        drawer = app.drawer(run_id)
        while (not drawer["found"] or drawer["running"]) and time.monotonic() < deadline:
            time.sleep(0.05)
            drawer = app.drawer(run_id)
        assert drawer["summary"].startswith("Refused: The app refused this run"), (extra, drawer)
        assert drawer["output"] == ""
    app.op({"op": "inject", "action": "end", "payload": {"session_id": "forged-session"}})
