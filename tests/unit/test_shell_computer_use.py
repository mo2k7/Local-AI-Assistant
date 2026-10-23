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
    # A local clone source must be inside the allowed folders, and (Ruling 78f extension)
    # a working copy with a real .git, named as `<dir>/.git`.
    (project / "src").mkdir()
    assert isinstance(narrow(f"git clone src {outside}/e", home, project), str)
    (project / "src" / ".git").mkdir()
    rights = narrow(f"git clone src {outside}/e", home, project)
    assert isinstance(rights, ComputerShellRights) and not rights.network
    assert rights.git_argv == ("git", "clone", str(project / "src" / ".git"), str(outside / "e"))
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
        "rsync -avze 'ssh -o ProxyCommand=id' a b": RSYNC_EXEC_REASON,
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
                    "tar xIf a.tar", "rsync -avze 'sh -c id' a b"):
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


# --- Ruling 77g ----------------------------------------------------------------------------


@pytest.fixture
def repo_roots(tmp_path: Path) -> tuple[Path, Path, Path]:
    tmp = tmp_path.resolve()
    home = tmp / "home"
    repo = home / "proj"
    (repo / ".git").mkdir(parents=True)
    (repo / ".git" / "config").write_text("[core]\n\tbare = false\n")
    return home, repo, tmp / "outside"


def test_config_writes_only_as_one_allowlisted_git_argv_run(repo_roots) -> None:
    home, repo, _ = repo_roots
    config = str(repo / ".git" / "config")

    def cu(command: str) -> ComputerShellRights | str:
        return assess_for_computer_use(command, cwd=str(repo), allowed_roots=[home], home=home)

    rights = cu("git config user.name X")
    assert isinstance(rights, ComputerShellRights)
    assert rights.extra_write_paths == (config,) and rights.git_argv == ("git", "config",
                                                                       "user.name", "X")
    rights = cu("git remote add o https://example.com/r.git")
    assert isinstance(rights, ComputerShellRights) and rights.git_argv[:3] == ("git", "remote", "add")
    for command in ("git config core.editor vim && sh ./x.sh", "git config core.fsmonitor x",
                    "git config core.hooksPath /tmp/h", "git config alias.x '!sh'",
                    "git config filter.a.clean x", "git config diff.x.textconv y",
                    "git config credential.helper x", "git config include.path x",
                    "git config url.x.insteadOf y",
                    "git remote add o ext::sh", "git remote set-url o fd::3",
                    "git config remote.o.url ext::sh"):
        assert isinstance(cu(command), str), command
    # A global write gets no grant at all (~/.gitconfig stays protected).
    rights = cu("git config --global user.name X")
    assert isinstance(rights, str) or (not rights.extra_write_paths and not rights.git_argv)


def test_chat_keeps_the_config_grant_only_for_the_argv_run(repo_roots) -> None:
    from agent_host.adapters.tools.shell.command_parts import (
        GitConfigRun,
        git_config_key_safe,
        git_config_run,
    )

    _, repo, _ = repo_roots
    config = str(repo / ".git" / "config")
    assert isinstance(git_config_run("git branch --set-upstream-to=o/main", [config]), GitConfigRun)
    assert isinstance(git_config_run("git config user.email a@b; id", [config]), str)
    for key, safe in (("user.name", True), ("branch.main.remote", True), ("remote.o.url", True),
                      ("color.ui", True), ("core.editor", False), ("core.pager", False),
                      ("sequence.editor", False), ("merge.x.driver", False),
                      ("http.proxy", False), ("gpg.program", False)):
        assert git_config_key_safe(key) is safe, key


def test_env_exports_through_other_builtins_are_refused_in_cu(roots) -> None:
    from agent_host.adapters.tools.shell.computer_use import ENV_REFUSAL

    home, project, _ = roots
    for command in ("declare -x TAR_OPTIONS=--to-command=sh; tar -xf a.tar",
                    "typeset -x A=1; ls", "readonly -x A=1; ls", "local -x A=1",
                    "export -n A", "env -S 'A=1 ls'", "env -u PATH ls"):
        assert narrow(command, home, project) == ENV_REFUSAL, command


def test_rsync_is_an_allowlist_and_ssh_exec_options_are_dynamic(roots) -> None:
    from agent_host.adapters.tools.shell.computer_use import OPTION_PROGRAM_REFUSAL

    home, project, _ = roots
    for command in ("rsync --daemon --config=x.conf", "rsync -M--foo a b", "rsync --frob a b",
                    "scp -S ./evil.sh a host:b", "scp -o ProxyCommand=id a host:b",
                    "scp -oProxyCommand=id a host:b", "scp -F cfg a host:b",
                    "ssh -o LocalCommand=id -o PermitLocalCommand=yes host true",
                    "sftp -J jump host", "ssh -F cfg host true"):
        assert narrow(command, home, project) == OPTION_PROGRAM_REFUSAL, command
    rights = narrow("rsync -av --delete src/ backup", home, project)
    assert isinstance(rights, ComputerShellRights)


def test_more_refused_roots_and_repository_destinations(roots) -> None:
    home, project, outside = roots
    for path in ("/opt/homebrew", "/usr/local", "/usr", "/opt", "/var", "/etc", "/bin", "/sbin",
                 "/Library", "/cores", "/private/var"):
        result = narrow(f"tar -xf a.tar -C {path}", home, project)
        assert isinstance(result, str), path
    for command in ("git init ~", f"git init {home.parent}", "git clone https://e.com/r.git /usr/local",
                    f"git clone https://e.com/r.git {home}/Library/x"):
        assert isinstance(narrow(command, home, project), str), command
    (outside / "existing").mkdir()
    assert isinstance(narrow(f"git clone https://e.com/r.git {outside}/existing", home, project), str)



def test_backend_applies_the_shared_grant_rules() -> None:
    # Ruling 77g (M5): the same fixture drives the app's tests (GrantRulesFixtureTests.swift),
    # so the backend never issues a grant the app refuses, and vice versa.
    import json

    from agent_host.adapters.tools.shell.command_parts import git_config_key_safe

    rules = json.loads((Path(__file__).resolve().parents[1] / "fixtures" / "shell" /
                        "grant_rules.json").read_text())
    # broad_folders: test_backend_applies_the_shared_refused_grant_paths (Ruling 77j).
    for key in rules["git_config_keys"]["safe"]:
        assert git_config_key_safe(key), key
    for key in rules["git_config_keys"]["unsafe"]:
        assert not git_config_key_safe(key), key



def _rules() -> dict:
    import json

    return json.loads((Path(__file__).resolve().parents[1] / "fixtures" / "shell" /
                       "grant_rules.json").read_text())


def test_backend_config_argv_tables_match_the_shared_fixture() -> None:
    # Ruling 77h: the same cases run against the app (GrantRulesFixtureTests.swift).
    from agent_host.adapters.tools.shell.command_parts import git_config_argv_problem

    cases = _rules()["git_config_argv"]
    for argv in cases["accepted"]:
        assert git_config_argv_problem(argv) is None, argv
    for argv in cases["refused"]:
        assert git_config_argv_problem(argv) is not None, argv


def test_fuzzed_config_argv_never_grants_an_option_outside_the_table() -> None:
    import random

    from agent_host.adapters.tools.shell.command_parts import (
        GIT_CONFIG_TABLES,
        git_config_argv_problem,
    )

    rng = random.Random(77)
    hostile = ["--upload-pack", "--upload-pack=x", "--receive-pack=x", "--exec=x", "-c", "--config",
               "--template=x", "--recurse-submodules", "--upload-archive", "-u", "--file=x", "-f",
               "--global", "foreach", "update", "-x", "--", "-ufoo", "--unknown", "ext::x"]
    for _ in range(4000):
        sub = rng.choice(sorted(GIT_CONFIG_TABLES))
        table = GIT_CONFIG_TABLES[sub]
        pool = sorted(table.flags | table.valued) + [f"{o}=v" for o in sorted(table.valued |
                                                                             table.eq_only)]
        pool += hostile + ["user.name", "origin", "main", "x", "https://e.com/r.git"]
        pool += sorted(table.verbs or [])
        argv = ["git", sub] + [rng.choice(pool) for _ in range(rng.randint(0, 6))]
        if git_config_argv_problem(argv) is not None:
            continue
        i = 2
        while i < len(argv):
            word = argv[i]
            name = word.split("=", 1)[0]
            if word.startswith("-"):
                assert word in table.flags or name in table.valued or name in table.eq_only, argv
                if word in table.valued:
                    i += 1
            i += 1
        assert not any("::" in a for a in argv), argv


def test_ssh_option_keys_are_an_allowlist(roots) -> None:
    from agent_host.adapters.tools.shell.classifier import SSH_EXEC_REASON, classify
    from agent_host.adapters.tools.shell.computer_use import OPTION_PROGRAM_REFUSAL

    home, project, _ = roots
    for command in ("ssh -o PKCS11Provider=/x.dylib host true", "ssh -o 'Include x' host true",
                    "ssh -o ProxyJump=j host true", "ssh -o IdentityAgent=/s host true",
                    "ssh -o ControlPath=/s host true", "ssh -o ControlMaster=yes host true",
                    "ssh -o UserKnownHostsFile=/x host true", "ssh -o SecurityKeyProvider=x h t",
                    "ssh -o 'KnownHostsCommand id' host true", "ssh -oLocalCommand=id host true",
                    "ssh -o	ProxyCommand=id host true", "ssh -I lib.dylib host true",
                    "scp -o ProxyCommand=id a h:b", "sftp -o ProxyCommand=id h",
                    "rsync -e 'ssh -o IdentityAgent=x' a h:b"):
        result = classify(command, cwd=project, allowed_roots=[home], home=home)
        assert not result.confident, command
        assert narrow(command, home, project) == OPTION_PROGRAM_REFUSAL, command
    for command in ("ssh -o Port=2222 -o BatchMode=yes host true",
                    "ssh -o 'ConnectTimeout 5' -p 22 host true", "scp -o User=me a host:b"):
        result = classify(command, cwd=project, allowed_roots=[home], home=home)
        assert SSH_EXEC_REASON not in result.reasons, command


def test_ssh_family_short_options_are_per_program_allowlists() -> None:
    # Ruling 77i: every letter a-z / A-Z for each program; unknown letters are dynamic code.
    import string

    from agent_host.adapters.tools.shell.classifier import SSH_FAMILY_OPTIONS, _ssh_family_dynamic

    expected = {"ssh": ("46aCgkKnNqsTtvVxy", "bBcDilLmopQRW"),
                "scp": ("346BCOpqrRTv", "cilPo"), "sftp": ("46ACNpqrv", "BcilPRo")}
    for program, (flags, valued) in expected.items():
        assert SSH_FAMILY_OPTIONS[program] == (frozenset(flags), frozenset(valued)), program
        for letter in string.ascii_letters + "0123456789":
            value = "Port=22" if letter == "o" else "v"
            dynamic = _ssh_family_dynamic(program, [f"-{letter}", value, "host:x"])
            assert dynamic == (letter not in flags + valued), (program, letter)
        assert _ssh_family_dynamic(program, ["--anything", "host"])
        assert _ssh_family_dynamic(program, ["-o", "ProxyCommand id", "host"])


def test_review_examples_for_scp_sftp_and_rsync_remote_shells(roots) -> None:
    from agent_host.adapters.tools.shell.computer_use import OPTION_PROGRAM_REFUSAL

    home, project, _ = roots
    for command in ("scp -D /tmp/sftp-server a host:b", "sftp -D /tmp/x host", "sftp -b batch.txt host",
                    "sftp -s /tmp/sub host", "ssh -E log host true", "ssh -O exit host",
                    "rsync -e 'sh -c id' a host:b", "rsync -e '/tmp/ssh' a host:b",
                    "rsync -e 'ssh -o ProxyCommand=id' a host:b", "rsync --rsh='ssh -F cfg' a host:b",
                    "rsync -e 'ssh host id' a host:b"):
        assert narrow(command, home, project) == OPTION_PROGRAM_REFUSAL, command
    for command in ("rsync -e ssh -av src/ host:dst", "rsync -e 'ssh -p 2222' a host:b",
                    "rsync --rsh='ssh -o Port=2222' a host:b", "scp -P 2222 -q a host:b",
                    "sftp -P 2222 host"):
        assert isinstance(narrow(command, home, project), ComputerShellRights), command



def test_rsync_remote_shell_is_only_ssh_with_allowlisted_options(roots) -> None:
    # Ruling 77i addendum.
    from agent_host.adapters.tools.shell.classifier import _rsync_remote_shell_dynamic

    link_dir = Path(roots[0]).parent / "links"
    link_dir.mkdir()
    (link_dir / "ssh").symlink_to("/usr/bin/ssh")              # a symlink is never followed
    for shell in ("ssh -- -oProxyCommand=x", "ssh -p 22 --", "ssh host", "ssh -p 22 host id",
                  "ssh -p", "/tmp/ssh -p 22", "./ssh", "ssh -o", "ssh -oProxyCommand=x",
                  "ssh -o 'Include x'", "ssh -F cfg", "sh -c id", "",
                  "'ssh' -p 22", '"ssh" -p 22', "ssh -p\\ 22", "ssh\t-p 22", "ssh -p 22\n",
                  "ssh  -p 22", " ssh", "ssh ", f"{link_dir}/ssh -p 22", "ssh -o Port=22\\"):
        assert _rsync_remote_shell_dynamic(["-e", shell, "a", "h:b"]), shell
        assert _rsync_remote_shell_dynamic([f"--rsh={shell}", "a", "h:b"]), shell
    for shell in ("ssh", "ssh -p 22", "ssh -p22 -q", "ssh -o Port=2222 -o BatchMode=yes",
                  "ssh -oPort=2222", "/usr/bin/ssh -p 22"):
        assert not _rsync_remote_shell_dynamic(["-e", shell, "a", "h:b"]), shell


# --- Ruling 77j: an ALLOWLIST inside .git; remote URLs; program folders; protected folders --


FIXTURE_HOME = "/Users/fixture-home"
FIXTURE_TMP = "/private/var/folders/zz/fixture/T"


def _fill(text: str, root: str = "/Users/fixture-home/proj") -> str:
    return (text.replace("{home}", FIXTURE_HOME).replace("{tmp}", FIXTURE_TMP)
            .replace("{root}", root))


def test_backend_applies_the_shared_git_internal_rules() -> None:
    # The app's twin (GrantRulesFixtureTests.swift) checks the same paths against the
    # profile's own regexes and real sandbox-exec.
    from agent_host.adapters.tools.shell.classifier import git_dir_write_allowed

    cases = _rules()["git_internal_paths"]
    for base in cases["bases"]:  # Ruling 78b: bare repositories named *.git too
        for rel in cases["writable"]:
            assert git_dir_write_allowed(base + rel), base + rel
        for rel in cases["protected"]:
            assert not git_dir_write_allowed(base + rel), base + rel
    # Only paths inside a git folder are judged; its entry itself is never writable.
    for path in cases["outside"]:
        assert git_dir_write_allowed(path), path
    for path in cases["entries"]:
        assert not git_dir_write_allowed(path), path


def test_backend_applies_the_shared_refused_grant_paths() -> None:
    from agent_host.adapters.tools.shell.classifier import is_broad_folder, refused_grant_root

    rules = _rules()
    paths = rules["refused_grant_paths"]
    path_dirs = [_fill(p) for p in paths["path"]]
    for path in paths["refused"]:
        assert refused_grant_root(_fill(path), FIXTURE_HOME, path_dirs=path_dirs,
                                  user_temp=FIXTURE_TMP), path
    for path in paths["allowed"]:
        assert refused_grant_root(_fill(path), FIXTURE_HOME, path_dirs=path_dirs,
                                  user_temp=FIXTURE_TMP) is None, path
    broad = rules["broad_folders"]
    for path in broad["refused"]:
        assert is_broad_folder(_fill(path), FIXTURE_HOME, path_dirs=path_dirs,
                               user_temp=FIXTURE_TMP), path
    for path in broad["allowed"]:
        assert not is_broad_folder(_fill(path), FIXTURE_HOME, path_dirs=path_dirs,
                                   user_temp=FIXTURE_TMP), path


def test_backend_applies_the_shared_remote_url_rules() -> None:
    from agent_host.adapters.tools.shell.command_parts import git_remote_problem

    root = "/Users/fixture-home/proj"
    cases = _rules()["git_remote_argv"]
    remotes = frozenset(cases["configured_remotes"])  # Ruling 78f extension
    for argv in cases["accepted"]:
        assert git_remote_problem([_fill(a, root) for a in argv], remotes=remotes) is None, argv
    for argv in cases["refused"]:
        assert git_remote_problem([_fill(a, root) for a in argv],
                                  remotes=remotes) is not None, argv


def test_review_chain_sparse_checkout_and_config_worktree_get_nothing(repo_roots) -> None:
    # J2: step 1 (git sparse-checkout) gets no config grant; step 2 (planting
    # .git/config.worktree) is refused in computer use: it is a protected .git file.
    from agent_host.adapters.tools.shell.command_parts import GIT_SPARSE_TEXT, git_config_run

    home, repo, _ = repo_roots
    config = str(repo / ".git" / "config")

    def cu(command: str) -> ComputerShellRights | str:
        return assess_for_computer_use(command, cwd=str(repo), allowed_roots=[home], home=home)

    for command in ("git sparse-checkout set x", "git sparse-checkout init --cone",
                    "git sparse-checkout add y"):
        refusal = cu(command)
        assert isinstance(refusal, str) and "sparse-checkout" in refusal, command
        assert git_config_run(command, [config]) == GIT_SPARSE_TEXT
    for command in ("cp ../notes.cfg .git/config.worktree",
                    "printf '[core]\\n\\tfsmonitor = x\\n' > .git/config.worktree",
                    "cp x .GIT/Config.Worktree", "cp x .git/config.lock", "cp x .git/hooks/pre-push",
                    "echo x > .git/info/exclude", "echo x > .git/objects/info/alternates",
                    "touch .git/foo", "mkdir -p .git/worktrees/w", "echo x > .git/commondir",
                    "mv .git .git2", "rm -rf .git"):
        refusal = cu(command)
        assert isinstance(refusal, str) and ".git" in refusal, (command, refusal)
    # Ordinary git data inside the allowed folder needs no right at all.
    for command in ("cp HEAD.bak .git/ORIG_HEAD", "touch .git/refs/heads/topic",
                    "echo x > notes.txt"):
        assert cu(command) == ComputerShellRights(), command
    # Outside the allowed folders even ordinary git data gets no grant.
    outside = repo.parent.parent / "outside"
    refusal = cu(f"touch {outside}/r/.git/refs/heads/x")
    assert isinstance(refusal, str) and ".git" in refusal


def test_chat_shows_protected_git_writes_but_grants_nothing(repo_roots) -> None:
    from agent_host.adapters.tools.shell.classifier import GIT_PROTECTED_REASON, classify

    home, repo, _ = repo_roots
    result = classify("cp notes.cfg .git/config.worktree", cwd=repo, allowed_roots=[home],
                      home=home)
    assert GIT_PROTECTED_REASON in result.reasons and result.outside_writes == ()
    plain = classify("touch .git/refs/heads/topic", cwd=repo, allowed_roots=[home], home=home)
    assert GIT_PROTECTED_REASON not in plain.reasons and plain.outside_writes == ()


def test_remote_urls_outside_the_allowlist_get_no_config_grant(repo_roots) -> None:
    home, repo, _ = repo_roots

    def cu(command: str) -> ComputerShellRights | str:
        return assess_for_computer_use(command, cwd=str(repo), allowed_roots=[home], home=home)

    for command in ("git remote add o foo://x", "git remote add o git://example.com/r.git",
                    "git remote set-url origin /opt/x.git", "git config remote.o.url foo://x",
                    "git push -u foo://x main", "git config branch.main.remote foo://x",
                    f"git remote add o {home}/other.git", "git push -u origin main"):
        refusal = cu(command)
        assert isinstance(refusal, str), command
    # Ruling 78f extension: a remote name only once the repository configures it.
    (repo / ".git" / "config").write_text(
        '[core]\n\tbare = false\n[remote "origin"]\n\turl = https://example.com/r.git\n')
    for command in ("git remote add o https://example.com/r.git",
                    "git remote add o git@github.com:o/r.git", "git push -u origin main"):
        rights = cu(command)
        assert isinstance(rights, ComputerShellRights) and rights.git_argv, command


def test_program_and_system_folders_get_no_grant_even_for_one_file(roots) -> None:
    home, project, _ = roots
    (project / "x").write_text("x")
    for command in ("cp x /usr/local/bin/x", "cp x /opt/homebrew/bin/git",
                    "tar -xf a.tar -C /opt/homebrew/bin", "cp x /Applications/A.app/Contents/x",
                    "cp x /Library/LaunchDaemons/x.plist", "cp x /private/etc/hosts",
                    "cp x /private/var/db/x", "touch /usr/local/share/x"):
        refusal = narrow(command, home, project)
        assert isinstance(refusal, str), (command, refusal)
    # A folder on the base PATH (here ~/bin) is refused too, file by file.
    (home / "bin").mkdir()
    rights = assess_for_computer_use("cp x ~/bin/tool", cwd=str(project), allowed_roots=[project],
                                     home=home, base_path=f"{home}/bin:/usr/bin:/bin")
    assert isinstance(rights, str), rights
    rights = assess_for_computer_use("cp x ~/notes.txt", cwd=str(project),
                                     allowed_roots=[project], home=home,
                                     base_path=f"{home}/bin:/usr/bin:/bin")
    assert isinstance(rights, ComputerShellRights)
    assert rights.extra_write_paths == (str(home / "notes.txt"),)


def test_protected_home_folders_are_never_granted_whole(roots) -> None:
    home, project, _ = roots
    (home / ".aws").mkdir()
    (home / ".zshrc").write_text("")
    for command in ("rm -rf ~/.aws", "touch ~/.aws", "chmod 700 ~/.aws", "mv ~/.aws ~/.aws2"):
        refusal = narrow(command, home, project)
        assert isinstance(refusal, str) and "protected folder" in refusal, (command, refusal)
    rights = narrow("echo 'export X=1' >> ~/.zshrc", home, project)
    assert isinstance(rights, ComputerShellRights)
    assert rights.extra_write_paths == (str(home / ".zshrc"),)
