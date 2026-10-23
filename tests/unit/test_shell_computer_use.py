"""Ruling 75: computer use's run_shell is classified by the chat shell's classifier, so it
gets (on the card, with Touch ID) exactly the rights the chat shell would ask for."""

from __future__ import annotations

from pathlib import Path

import pytest

from agent_host.adapters.tools.shell.computer_use import SUDO_REFUSAL, assess_for_computer_use
from agent_host.contracts.types.computer_shell import ComputerShellRights


@pytest.fixture
def roots(tmp_path: Path) -> tuple[Path, Path, Path]:
    tmp = tmp_path.resolve()
    home = tmp / "home"
    project = home / "project"
    outside = tmp / "outside"
    project.mkdir(parents=True)
    outside.mkdir()
    return home, project, outside


def assess(command: str, home: Path, cwd: Path) -> ComputerShellRights | str:
    return assess_for_computer_use(command, cwd=str(cwd), allowed_roots=[home], home=home)


def test_plain_commands_need_nothing_extra(roots) -> None:
    home, project, _ = roots
    for command in ("ls -la", "echo hi > notes.txt", "grep -rn TODO .", "python3 -c 'print(1)'"):
        rights = assess(command, home, project)
        assert rights == ComputerShellRights(), command
        assert not rights.elevated


def test_network_commands_need_network(roots) -> None:
    home, project, _ = roots
    for command in ("curl -s https://example.com", "git clone https://example.com/r.git x",
                    "pip install requests"):
        rights = assess(command, home, project)
        assert isinstance(rights, ComputerShellRights) and rights.network, command


def test_outside_writes_are_exact_resolved_paths(roots) -> None:
    home, project, outside = roots
    rights = assess(f"touch {outside}/report.txt", home, project)
    assert isinstance(rights, ComputerShellRights)
    assert rights.extra_write_paths == (str(outside / "report.txt"),)
    # Relative paths resolve against the shell's current folder.
    rights = assess("cd ../.. && touch x", home, project)
    assert isinstance(rights, ComputerShellRights)
    assert rights.extra_write_paths == (str(home.parent / "x"),)


def test_git_repository_creation_needs_its_protected_paths(roots) -> None:
    home, project, _ = roots
    rights = assess("git init newrepo", home, project)
    assert isinstance(rights, ComputerShellRights)
    assert str(project / "newrepo" / ".git") in rights.extra_write_paths


def test_open_needs_launchservices(roots) -> None:
    home, project, _ = roots
    rights = assess("open .", home, project)
    assert isinstance(rights, ComputerShellRights) and rights.allow_open


def test_sudo_and_interactive_commands_are_refused_with_guidance(roots) -> None:
    home, project, _ = roots
    assert assess("sudo ls /var/root", home, project) == SUDO_REFUSAL
    for command in ("vim notes.txt", "top", "osascript -e 'beep'"):
        refusal = assess(command, home, project)
        assert isinstance(refusal, str) and refusal, command


def test_rights_payload_shape() -> None:
    rights = ComputerShellRights(network=True, extra_write_paths=("/x",), allow_open=False)
    assert rights.to_payload() == {"network": True, "extra_write_paths": ["/x"],
                                   "allow_open": False}
    assert rights.elevated
