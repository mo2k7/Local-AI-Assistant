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


# --- Ruling 77: least privilege, and never a grant that covers home or the system ---------


def narrow(command: str, home: Path, cwd: Path) -> ComputerShellRights | str:
    """Only the project is allowed: home is outside, as for most owners."""
    return assess_for_computer_use(command, cwd=str(cwd), allowed_roots=[cwd], home=home)


def test_copy_into_an_existing_folder_names_each_destination_file(roots) -> None:
    home, project, outside = roots
    (project / "a.txt").write_text("a")
    (project / "b.txt").write_text("b")
    for command, expected in (
        ("cp a.txt ~/", [home / "a.txt"]),
        ("cp a.txt ~", [home / "a.txt"]),
        (f"cp a.txt b.txt {outside}", [outside / "a.txt", outside / "b.txt"]),
        (f"cp *.txt {outside}/", [outside / "a.txt", outside / "b.txt"]),
        (f"cp -t {outside} a.txt", [outside / "a.txt"]),
        (f"install -m 644 a.txt {outside}", [outside / "a.txt"]),
        (f"ln -s {project}/a.txt {outside}", [outside / "a.txt"]),
        (f"rsync -a a.txt {outside}/", [outside / "a.txt"]),
    ):
        rights = narrow(command, home, project)
        assert isinstance(rights, ComputerShellRights), (command, rights)
        assert sorted(rights.extra_write_paths) == sorted(map(str, expected)), command


def test_mv_into_an_existing_folder_names_the_destination_and_the_source(roots) -> None:
    home, project, outside = roots
    (outside / "r.txt").write_text("r")
    rights = narrow(f"mv {outside}/r.txt ~/", home, project)
    assert isinstance(rights, ComputerShellRights)
    assert set(rights.extra_write_paths) == {str(outside / "r.txt"), str(home / "r.txt")}


def test_grants_covering_home_or_the_system_are_refused(roots) -> None:
    home, project, _ = roots
    (project / "a.tar").write_text("")
    for command in ("tar -xf a.tar -C ~", "tar xf a.tar --directory=/", "unzip a.zip -d /Users",
                    "rsync -a src/ ~/", "touch ~", "cp -r src/ /Volumes",
                    "git clone https://example.com/r.git /Applications"):
        refusal = narrow(command, home, project)
        assert isinstance(refusal, str), (command, refusal)
        assert "Name the specific files" in refusal or "protected folder" in refusal, command


def test_extract_or_clone_into_a_protected_folder_is_refused(roots) -> None:
    home, project, _ = roots
    (home / ".oh-my-zsh").mkdir()
    for command in ("tar -xf a.tar -C ~/.oh-my-zsh", "unzip a.zip -d ~/.oh-my-zsh"):
        refusal = narrow(command, home, project)
        assert isinstance(refusal, str) and "protected folder" in refusal, command


def test_extract_or_clone_into_a_new_or_plain_folder_keeps_a_folder_grant(roots) -> None:
    home, project, outside = roots
    for command, path in ((f"tar -xzf a.tgz -C {outside}", outside),
                          (f"unzip a.zip -d {outside}/new", outside / "new"),
                          (f"git clone https://example.com/r.git {outside}/r", outside / "r")):
        rights = narrow(command, home, project)
        assert isinstance(rights, ComputerShellRights), (command, rights)
        assert str(path) in rights.extra_write_paths, command


def test_tilde_is_expanded_for_git_and_tar(roots) -> None:
    home, project, _ = roots
    rights = narrow("git init ~/newrepo", home, project)
    assert isinstance(rights, ComputerShellRights)
    assert str(home / "newrepo" / ".git") in rights.extra_write_paths
    assert not any("/~/" in p for p in rights.extra_write_paths)
    (home / "Downloads").mkdir()
    rights = narrow("tar -xf a.tar -C ~/Downloads", home, project)
    assert isinstance(rights, ComputerShellRights)
    assert rights.extra_write_paths == (str(home / "Downloads"),)
