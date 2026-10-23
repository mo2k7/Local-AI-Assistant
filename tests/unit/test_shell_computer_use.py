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


# --- Ruling 77b: firmlink spellings; programs run from archive / sync options --------------


def test_new_repositories_name_their_config_exactly(roots) -> None:
    home, project, outside = roots
    # Ruling 77f: the grant is the new folder and its .git, for an argv run (no shell).
    rights = narrow(f"git init {outside}/repo", home, project)
    assert isinstance(rights, ComputerShellRights)
    assert rights.extra_write_paths == (str(outside / "repo"), str(outside / "repo" / ".git"))
    assert rights.git_argv == ("git", "init", str(outside / "repo"))
    assert rights.to_payload()["git_argv"] == ["git", "init", str(outside / "repo")]
    for command in (f"git init {outside}/a && ln -s /tmp {outside}/a/.git/hooks",
                    "git clone ext::sh z", f"git clone --upload-pack=x https://e.com/r.git {outside}/b",
                    f"git -c core.hooksPath=/x init {outside}/c", f"git init --template=evil {outside}/d"):
        refusal = narrow(command, home, project)
        assert isinstance(refusal, str), command
    # A local clone source must be inside the allowed folders.
    (project / "src").mkdir()
    rights = narrow(f"git clone src {outside}/e", home, project)
    assert isinstance(rights, ComputerShellRights) and not rights.network
    assert rights.git_argv == ("git", "clone", str(project / "src"), str(outside / "e"))
    assert isinstance(narrow(f"git clone {outside} {outside}/f", home, project), str)


def test_firmlink_private_and_case_spellings_of_home_are_refused(roots) -> None:
    home, project, _ = roots
    short = str(home).removeprefix("/private")
    for spelling in ("/System/Volumes/Data" + str(home), "/system/volumes/DATA" + str(home),
                     "/System/Volumes/Data" + short.upper(), str(home).upper(),
                     "/System/Volumes/Data", "/System/Volumes"):
        refusal = narrow(f"tar -xf a.tar -C {spelling}", home, project)
        assert isinstance(refusal, str) and "Name the specific files" in refusal, spelling


def test_firmlink_spelling_of_a_home_dotfile_is_still_protected(roots) -> None:
    from agent_host.adapters.tools.shell.classifier import classify

    home, project, _ = roots
    for spelling in ("/System/Volumes/Data" + str(home) + "/.zshrc", str(home).upper() + "/.ZSHRC"):
        result = classify(f"touch {spelling}", cwd=project, allowed_roots=[home], home=home)
        assert result.outside_writes, spelling   # protected even inside the allowed root


def test_programs_run_from_archive_and_sync_options_are_dynamic_code(roots) -> None:
    from agent_host.adapters.tools.shell.classifier import (
        RSYNC_EXEC_REASON,
        TAR_EXEC_REASON,
        ZIP_EXEC_REASON,
        classify,
    )

    home, project, _ = roots
    cases = {
        "tar -xf a.tar --to-command='sh -c id'": TAR_EXEC_REASON,
        "tar -cf a.tar --checkpoint=1 --checkpoint-action=exec=id src": TAR_EXEC_REASON,
        "tar -I 'sh -c id' -xf a.tar": TAR_EXEC_REASON,
        "tar -xIsh -f a.tar": TAR_EXEC_REASON,
        "tar --use-compress-program=id -xf a.tar": TAR_EXEC_REASON,
        "tar -xf a.tar --rsh-command=/tmp/x": TAR_EXEC_REASON,
        "tar -cF ./script.sh -f a.tar src": TAR_EXEC_REASON,
        "tar --info-script=x -cf a.tar src": TAR_EXEC_REASON,
        "tar --new-volume-script=x -cf a.tar src": TAR_EXEC_REASON,
        "rsync -e 'sh -c id' a b": RSYNC_EXEC_REASON,
        "rsync --rsh=x a b": RSYNC_EXEC_REASON,
        "rsync --rsync-path='sh -c id' a b": RSYNC_EXEC_REASON,
        "rsync -avze ssh a b": RSYNC_EXEC_REASON,
        "zip -TT 'sh -c id' a.zip f": ZIP_EXEC_REASON,
        "zip --unzip-command=x a.zip f": ZIP_EXEC_REASON,
    }
    for command, reason in cases.items():
        result = classify(command, cwd=project, allowed_roots=[home], home=home)
        assert reason in result.reasons and not result.confident, command


def test_unknown_tar_options_taint_but_known_ones_do_not(roots) -> None:
    from agent_host.adapters.tools.shell.classifier import classify

    home, project, _ = roots
    plain = classify("tar -xzf a.tgz -C out", cwd=project, allowed_roots=[home], home=home)
    assert plain.confident
    for command in ("tar --frobnicate -xf a.tar", "tar -xQf a.tar"):
        result = classify(command, cwd=project, allowed_roots=[home], home=home)
        assert not result.confident, command


def test_exec_options_are_recognised_by_unambiguous_prefix(roots) -> None:
    # Ruling 77d: getopt_long accepts prefixes; zip is an allowlist like tar.
    from agent_host.adapters.tools.shell.classifier import (
        OPTION_PROGRAM_REASONS,
        classify,
    )
    from agent_host.adapters.tools.shell.computer_use import OPTION_PROGRAM_REFUSAL

    home, project, _ = roots
    for command in ("zip --unz=x a.zip f", "zip --unzip-c=x a.zip f", "zip -TTx a.zip f",
                    "zip --frobnicate a.zip f", "zip -Q a.zip f",
                    "rsync --rs=x a b", "rsync --rsync-p=x a b", "rsync --rsh x a b",
                    "tar --to-c=id -xf a.tar", "tar --checkpoint-a=exec=id -cf a.tar s",
                    "tar --use-compress=x -xf a.tar", "tar --info-s=x -cf a.tar s"):
        result = classify(command, cwd=project, allowed_roots=[home], home=home)
        assert OPTION_PROGRAM_REASONS & set(result.reasons) and not result.confident, command
        assert narrow(command, home, project) == OPTION_PROGRAM_REFUSAL, command
    for command in ("zip -r out.zip src", "zip -9 -q out.zip f", "tar -xzf a.tgz",
                    "rsync -av a b"):
        result = classify(command, cwd=project, allowed_roots=[home], home=home)
        assert not OPTION_PROGRAM_REASONS & set(result.reasons), command


# --- Ruling 77e: exec letters in bundles; environment option injection -------------------


def test_short_bundles_with_an_exec_letter_are_dynamic_code(roots) -> None:
    from agent_host.adapters.tools.shell.classifier import OPTION_PROGRAM_REASONS, classify

    home, project, _ = roots
    for command in ("zip -qT a.zip f", "zip -rTT a.zip f", "tar -xIf a.tar", "tar -cFv a.tar s",
                    "tar xIf a.tar", "rsync -avze ssh a b"):
        result = classify(command, cwd=project, allowed_roots=[home], home=home)
        assert OPTION_PROGRAM_REASONS & set(result.reasons) and not result.confident, command
    assert classify("zip -T a.zip f", cwd=project, allowed_roots=[home], home=home).confident


def test_environment_assignments_outside_the_safe_set_are_refused_in_cu(roots) -> None:
    from agent_host.adapters.tools.shell.classifier import ENV_INJECTION_REASON, classify
    from agent_host.adapters.tools.shell.computer_use import ENV_REFUSAL

    home, project, _ = roots
    for command in ("TAR_OPTIONS=--to-command=id tar -xf a.tar", "env RSYNC_RSH=x rsync a b",
                    "export GIT_SSH_COMMAND=x; git status", "ZIPOPT=-TTx zip a.zip f",
                    "LD_PRELOAD=/x ls", "TERM=xterm ls", "PAGER=less git log", "export FOO"):
        result = classify(command, cwd=project, allowed_roots=[home], home=home)
        assert ENV_INJECTION_REASON in result.reasons and not result.confident, command
        assert narrow(command, home, project) == ENV_REFUSAL, command
    for command in ("LANG=C ls", "LC_ALL=C sort f", "TZ=UTC date", "NO_COLOR=1 ls",
                    "TERM=dumb ls", "PAGER=cat git log", "env COLUMNS=80 ls", "export LANG=C"):
        result = classify(command, cwd=project, allowed_roots=[home], home=home)
        assert ENV_INJECTION_REASON not in result.reasons, command
        assert isinstance(narrow(command, home, project), ComputerShellRights), command
