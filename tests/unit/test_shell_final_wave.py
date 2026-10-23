"""Final fix wave, lane S (shell): Rulings 76, 78, 81d/81f, 82 and M1-M6.

The cross-language rules are pinned by tests/fixtures/shell/grant_rules.json; the app's
twins are in ui/Tests/AIAgentUITests/ShellTests/GrantRulesFixtureTests.swift and
ShellFinalWaveTests.swift.
"""

from __future__ import annotations

import json
import subprocess
from pathlib import Path

import pytest

from agent_host.adapters.tools.shell.computer_use import assess_for_computer_use
from agent_host.contracts.types.computer_shell import ComputerShellRights
from tests.unit.test_shell_tool import Harness, h  # noqa: F401  (the plugin harness fixture)

FIXTURES = Path(__file__).resolve().parents[1] / "fixtures" / "shell"
ROOT = "/Users/fixture-home/proj"


def _rules() -> dict:
    return json.loads((FIXTURES / "grant_rules.json").read_text())


def _fill(text: str) -> str:
    return text.replace("{root}", ROOT).replace("{home}", "/Users/fixture-home")


def _git(*args: str, cwd: Path) -> str:
    return subprocess.run(["git", *args], cwd=cwd, check=True, capture_output=True,
                          text=True, env={"PATH": "/usr/bin:/bin", "HOME": str(cwd),
                                          "GIT_CONFIG_NOSYSTEM": "1"}).stdout


# --- Ruling 78f (+ extension): recorded remotes are network URLs only -------------------


def test_remote_rules_match_the_shared_fixture() -> None:
    from agent_host.adapters.tools.shell.command_parts import git_remote_problem

    cases = _rules()["git_remote_argv"]
    remotes = frozenset(cases["configured_remotes"])
    for argv in cases["accepted"]:
        assert git_remote_problem([_fill(a) for a in argv], remotes=remotes) is None, argv
    for argv in cases["refused"]:
        assert git_remote_problem([_fill(a) for a in argv], remotes=remotes) is not None, argv


def test_configured_remotes_parse_matches_the_shared_fixture() -> None:
    from agent_host.adapters.tools.shell.command_parts import configured_remotes

    for case in _rules()["git_config_remotes"]["cases"]:
        assert configured_remotes(case["config"]) == frozenset(case["remotes"]), case["config"]


def test_configured_remotes_of_an_oversized_or_missing_config_is_empty(tmp_path) -> None:
    from agent_host.adapters.tools.shell.command_parts import (
        CONFIG_PARSE_LIMIT,
        configured_remotes_of,
    )

    config = tmp_path / "config"
    assert configured_remotes_of(str(config)) == frozenset()
    body = '[remote "origin"]\n\turl = https://e.com/r\n'
    config.write_text(body)
    assert configured_remotes_of(str(config)) == frozenset({"origin"})
    config.write_text(body + "#" * CONFIG_PARSE_LIMIT)
    assert configured_remotes_of(str(config)) == frozenset()


@pytest.fixture
def repo(tmp_path: Path) -> tuple[Path, Path]:
    home = tmp_path.resolve() / "home"
    repo = home / "proj"
    repo.mkdir(parents=True)
    _git("init", "-q", "-b", "main", cwd=repo)
    _git("remote", "add", "origin", "https://example.com/r.git", cwd=repo)
    return home, repo


def _cu(command: str, home: Path, cwd: Path) -> ComputerShellRights | str:
    return assess_for_computer_use(command, cwd=str(cwd), allowed_roots=[home], home=home)


def test_local_and_unknown_remotes_get_no_config_grant(repo) -> None:
    home, repo = repo
    (repo / "bare").mkdir()
    for command in ("git push -u bare main", "git fetch --set-upstream bare main",
                    "git pull --set-upstream bare main", "git config branch.main.remote bare",
                    f"git remote add local {repo}/bare", f"git remote add local file://{repo}/bare",
                    f"git remote set-url origin {repo}/bare",
                    f"git config remote.origin.pushurl {repo}/bare",
                    f"git push -u {repo}/bare main", "git push -u Origin main"):
        assert isinstance(_cu(command, home, repo), str), command
    for command in ("git push -u origin main", "git config branch.main.remote origin",
                    "git remote add up https://example.com/u.git",
                    "git push -u git@github.com:o/r.git main"):
        rights = _cu(command, home, repo)
        assert isinstance(rights, ComputerShellRights) and rights.git_argv, command


def test_chat_plan_gives_no_grant_for_a_local_remote(repo) -> None:
    from agent_host.adapters.tools.shell.command_parts import git_config_run

    home, repo = repo
    config = str(repo / ".git" / "config")
    assert isinstance(git_config_run("git push -u bare main", [config]), str)
    run = git_config_run("git push -u origin main", [config])
    assert not isinstance(run, str) and run.argv == ("git", "push", "-u", "origin", "main")


def test_local_clone_only_from_a_dot_git_backed_repo(tmp_path) -> None:
    from agent_host.adapters.tools.shell.command_parts import GitCreation, git_creation

    home = tmp_path.resolve() / "home"
    proj = home / "proj"
    proj.mkdir(parents=True)
    _git("init", "-q", "--bare", "src", cwd=proj)              # a bare repo not named *.git
    work = proj / "work"
    work.mkdir()
    _git("init", "-q", cwd=work)
    for source in ("src", f"{proj}/src", f"file://{proj}/src"):
        result = git_creation(f"git clone {source} cl", cwd=proj, roots=[home], home=home)
        assert isinstance(result, str), source
    for source in ("work", f"{proj}/work", f"{proj}/work/.git", f"file://{proj}/work"):
        result = git_creation(f"git clone {source} cl", cwd=proj, roots=[home], home=home)
        assert isinstance(result, GitCreation), (source, result)
        # The source is recorded as `<dir>/.git`, so a later push never falls back to
        # `<dir>` read as a bare repository (git's suffix search).
        assert result.argv[-2] == f"{proj}/work/.git", result.argv
    https = git_creation("git clone https://e.com/r.git cl", cwd=proj, roots=[home], home=home)
    assert isinstance(https, GitCreation) and https.network


# --- Ruling 82a: one command-text rule, refused by the backend before any card ------------


def test_command_text_rule_matches_the_shared_fixture() -> None:
    from agent_host.adapters.tools.shell.command_text import (
        command_text_problem,
        normalise_newlines,
        sudo_element_problem,
    )

    cases = _rules()["command_text"]
    for text in cases["accepted"]:
        assert command_text_problem(normalise_newlines(text)) is None, repr(text)
    for text in cases["refused"]:
        assert command_text_problem(normalise_newlines(text)) is not None, repr(text)
    for raw, expected in cases["normalised"]:
        assert normalise_newlines(raw) == expected
        assert command_text_problem(expected) is None
    for element in cases["sudo_elements"]["accepted"]:
        assert sudo_element_problem(element) is None, repr(element)
    for element in cases["sudo_elements"]["refused"]:
        assert sudo_element_problem(element) is not None, repr(element)


def test_command_text_refusal_names_the_character() -> None:
    from agent_host.adapters.tools.shell.command_text import command_text_problem

    assert "U+202E" in (command_text_problem("echo ‮") or "")
    assert "carriage return" in (command_text_problem("echo a\rb") or "")


@pytest.mark.asyncio
async def test_backend_refuses_invisible_controls_before_any_card(h: Harness) -> None:  # noqa: F811
    for command in ("echo \u202ehi", "echo a\rb", "echo \u0085", "sudo ls \u200e"):
        result = await h.run(command)
        assert result["ok"] is False and "refused" in result, command
    assert h.approver.requests == [] and h.app.runs == []
    decisions = [d["decision"] for e, d in h.audit if d.get("phase") == "decision"]
    assert decisions == ["refused"] * 4


@pytest.mark.asyncio
async def test_emoji_and_crlf_commands_reach_the_card_and_the_app(h: Harness) -> None:  # noqa: F811
    await h.run("git commit -m 'feat: \u2728 add \u2764\ufe0f'")
    assert h.approver.requests[0].detail == "git commit -m 'feat: \u2728 add \u2764\ufe0f'"
    assert h.app.runs[0]["command"] == "git commit -m 'feat: \u2728 add \u2764\ufe0f'"
    result = await h.run("echo 'dev \U0001F468\u200d\U0001F4BB'\r\necho done\r\n")
    assert result["ok"] is True
    assert h.app.runs[-1]["command"] == "echo 'dev \U0001F468\u200d\U0001F4BB'\necho done"
