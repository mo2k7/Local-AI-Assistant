"""Pure helpers behind the ``shell`` tool (S4a): command parts, sudo argv, repo
creation write paths, the session base PATH and program resolution (Ruling 58).

All hermetic: temp folders only, no subprocess except an injected runner.
"""

from __future__ import annotations

import os
import stat
from pathlib import Path

import pytest

from agent_host.adapters.tools.shell.command_parts import (
    opens_app,
    program_candidates,
    repo_creation_writes,
    simple_commands,
    sudo_argv,
)
from agent_host.adapters.tools.shell.program_paths import (
    build_base_path,
    developer_bin_dir,
    is_writable,
    programs_from_writable_dirs,
)


def _exe(path: Path) -> Path:
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text("#!/bin/sh\n")
    path.chmod(path.stat().st_mode | stat.S_IXUSR)
    return path


@pytest.fixture
def home(tmp_path: Path) -> Path:
    home = tmp_path / "home"
    (home / "proj").mkdir(parents=True)
    return home.resolve()


# ---------------------------------------------------------------------------
# simple commands
# ---------------------------------------------------------------------------


def test_simple_commands_split_on_operators_and_drop_assignments():
    assert simple_commands("FOO=1 ls -la; git status && echo hi | wc -l") == [
        ["ls", "-la"], ["git", "status"], ["echo", "hi"], ["wc", "-l"],
    ]


def test_simple_commands_unparseable_is_none():
    assert simple_commands("echo 'unterminated") is None


def test_program_candidates_include_wrapped_programs():
    cmds = simple_commands("nohup mytool -x a; env FOO=1 other; xargs grep foo; ls")
    assert cmds is not None
    names = program_candidates(cmds)
    assert "mytool" in names and "other" in names and "grep" in names and "ls" in names
    assert "nohup" not in names  # builtins/wrappers resolved by the shell itself don't matter


def test_opens_app_detects_open_anywhere():
    assert opens_app(simple_commands("cd x && open README.md") or [])
    assert opens_app(simple_commands("/usr/bin/open -a Safari") or [])
    assert not opens_app(simple_commands("echo open") or [])


# ---------------------------------------------------------------------------
# sudo (Ruling 47)
# ---------------------------------------------------------------------------


def test_sudo_argv_simple_command():
    argv, error = sudo_argv("sudo ls -la /var/root")
    assert error is None
    assert argv == ("sudo", "-k", "ls", "-la", "/var/root")


def test_sudo_argv_quotes_are_kept_as_single_words():
    argv, error = sudo_argv("sudo touch '/Library/My File'")
    assert error is None and argv == ("sudo", "-k", "touch", "/Library/My File")


def test_sudo_argv_drops_redundant_k_and_double_dash():
    assert sudo_argv("sudo -k ls")[0] == ("sudo", "-k", "ls")
    assert sudo_argv("sudo -- ls")[0] == ("sudo", "-k", "ls")


@pytest.mark.parametrize(
    "command",
    [
        "sudo ls; rm -rf ~",
        "sudo ls && whoami",
        "sudo ls || true",
        "sudo ls | sh",
        "sudo ls > /tmp/x",
        "sudo cat < /etc/x",
        "sudo echo $(whoami)",
        "sudo echo `id`",
        "sudo echo $HOME",
        "sudo rm /tmp/*.log",
        "sudo ls /tmp/?",
        "sudo ls /tmp/[ab]",
        "sudo ls ~/x",
        "sudo ls {a,b}",
        "sudo ls\nrm -rf /",
        "sudo ls &",
        "sudo ls # comment",
        "sudo echo a\\ b",
        "sudo !!",
        "sudo (ls)",
    ],
)
def test_compound_or_expanding_sudo_is_refused(command):
    argv, error = sudo_argv(command)
    assert argv is None
    assert error and "split" in error.lower()


@pytest.mark.parametrize("command", ["sudo -u root ls", "sudo -E ls", "sudo --user=x ls"])
def test_sudo_options_refused(command):
    argv, error = sudo_argv(command)
    assert argv is None and error and "option" in error.lower()


@pytest.mark.parametrize("command", ["sudo", "sudo -k", "nohup sudo ls", "env sudo ls",
                                     "sudo FOO=1 ls"])
def test_sudo_must_lead_and_name_a_program(command):
    argv, error = sudo_argv(command)
    assert argv is None and error


# ---------------------------------------------------------------------------
# repo creation (Rulings 48 / 57)
# ---------------------------------------------------------------------------


def _writes(command: str, cwd: Path, home: Path):
    cmds = simple_commands(command)
    assert cmds is not None
    return repo_creation_writes(cmds, cwd=cwd, home=home)


def test_git_init_writes_dot_git_in_cwd_or_dir(home):
    proj = home / "proj"
    assert _writes("git init", proj, home).paths == (str(proj / ".git"),)
    assert _writes("git init -b main newrepo", proj, home).paths == (
        str(proj / "newrepo" / ".git"),
    )
    assert _writes("git -C sub init", proj, home).paths == (str(proj / "sub" / ".git"),)


def test_git_init_after_literal_cd(home):
    proj = home / "proj"
    w = _writes("mkdir app && cd app && git init", proj, home)
    assert w.paths == (str(proj / "app" / ".git"),)
    assert w.undetermined is None


def test_git_init_after_unknown_cd_is_undetermined(home):
    w = _writes('cd "$X" && git init', home / "proj", home)
    assert w.undetermined


def test_git_clone_destination(home):
    proj = home / "proj"
    assert _writes("git clone https://example.com/org/tool.git", proj, home).paths == (
        str(proj / "tool" / ".git"),
    )
    assert _writes("git clone --depth 1 git@host:org/tool.git dest", proj, home).paths == (
        str(proj / "dest" / ".git"),
    )
    assert _writes("git clone --bare https://e.com/r.git", proj, home).paths == ()


def test_git_worktree_add_needs_worktree_and_admin_dirs(home):
    proj = home / "proj"
    (proj / ".git").mkdir()
    w = _writes("git worktree add -b feat ../wt", proj, home)
    assert set(w.paths) == {str(home / "wt" / ".git"), str(proj / ".git" / "worktrees"),
                            str(proj / ".git" / "config")}  # config: Ruling 60


def test_git_submodule_add_and_update_init(home):
    proj = home / "proj"
    (proj / ".git").mkdir()
    (proj / ".gitmodules").write_text('[submodule "lib"]\n\tpath = libs/lib\n\turl = x\n')
    add = _writes("git submodule add https://e.com/x/lib.git vendor/lib", proj, home)
    assert set(add.paths) == {
        str(proj / "vendor" / "lib" / ".git"),
        str(proj / ".git" / "modules"),
        str(proj / ".git" / "config"),
    }
    upd = _writes("git submodule update --init --recursive", proj, home)
    assert set(upd.paths) == {
        str(proj / "libs" / "lib" / ".git"),
        str(proj / ".git" / "modules"),
        str(proj / ".git" / "config"),
    }
    assert _writes("git submodule update", proj, home).paths == ()


def test_custom_git_dir_is_undetermined(home):
    assert _writes("git --git-dir=/tmp/x init", home / "proj", home).undetermined


def test_non_creating_git_and_mentions_are_ignored(home):
    proj = home / "proj"
    assert _writes("git status", proj, home).paths == ()
    assert _writes("echo git init", proj, home).paths == ()


# ---------------------------------------------------------------------------
# base PATH (Ruling 46) and programs (Ruling 58)
# ---------------------------------------------------------------------------


def test_is_writable_roots_minus_protected_home_and_temp(home, tmp_path):
    roots = [home]
    assert is_writable(home / "proj" / "bin", roots, home)
    assert not is_writable(home / ".local" / "bin", roots, home)  # sandbox-denied dot entry
    assert not is_writable(home / "Library" / "x", roots, home)
    assert not is_writable(Path("/usr/bin"), roots, home)
    assert is_writable(Path("/tmp/evil"), roots, home)  # shared temp is writable too


def test_build_base_path_order_and_filtering(home, tmp_path):
    dev = tmp_path / "Xcode" / "usr" / "bin"
    dev.mkdir(parents=True)
    brew = tmp_path / "opt" / "bin"
    brew.mkdir(parents=True)
    owner = os.pathsep.join([
        str(home / "proj" / "bin"),   # writable root → dropped
        str(brew),                    # kept
        "relative/bin",               # relative → dropped
        str(tmp_path / "missing"),    # missing → dropped
        "/usr/bin",                   # duplicate of the essentials → dropped
        str(home / ".cargo" / "bin"),  # protected (not writable), but missing → dropped
    ])
    (home / "proj" / "bin").mkdir()
    # temp_dirs=(): pytest folders live under the shared temp dir, which counts as writable.
    path = build_base_path(owner, developer_bin=str(dev), roots=[home], home=home,
                           temp_dirs=())
    assert path.split(":") == [str(dev), "/usr/bin", "/bin", "/usr/sbin", "/sbin", str(brew)]


def test_build_base_path_skips_absent_developer_dir(home):
    path = build_base_path("", developer_bin=None, roots=[home], home=home)
    assert path == "/usr/bin:/bin:/usr/sbin:/sbin"


def test_developer_bin_dir_uses_xcode_select_and_skips_absent(tmp_path):
    dev = tmp_path / "Developer"
    (dev / "usr" / "bin").mkdir(parents=True)

    class Done:
        returncode = 0
        stdout = str(dev) + "\n"

    assert developer_bin_dir(runner=lambda *a, **k: Done()) == str(dev / "usr" / "bin")

    class Missing:
        returncode = 0
        stdout = str(tmp_path / "nope") + "\n"

    assert developer_bin_dir(runner=lambda *a, **k: Missing()) is None

    def boom(*a, **k):
        raise OSError("no xcode-select")

    assert developer_bin_dir(runner=boom) is None


def test_program_resolving_into_writable_root_is_flagged(home):
    proj_bin = home / "proj" / "bin"
    _exe(proj_bin / "ls")
    path = f"{proj_bin}:/usr/bin:/bin"
    names, unknown = programs_from_writable_dirs(["ls"], path=path, cwd=home, roots=[home],
                                                 home=home)
    assert names == ["ls"] and not unknown


def test_program_resolving_to_system_dir_is_fine(home):
    proj_bin = home / "proj" / "bin"
    _exe(proj_bin / "mytool")
    names, unknown = programs_from_writable_dirs(
        ["ls"], path=f"/bin:{proj_bin}", cwd=home, roots=[home], home=home
    )
    assert names == [] and not unknown


def test_builtins_never_resolve_through_path(home):
    proj_bin = home / "proj" / "bin"
    _exe(proj_bin / "echo")
    _exe(proj_bin / "cd")
    names, _ = programs_from_writable_dirs(["echo", "cd", "pwd"], path=str(proj_bin),
                                           cwd=home, roots=[home], home=home)
    assert names == []


def test_relative_path_entry_is_conservative(home):
    names, _ = programs_from_writable_dirs(["ls"], path="bin:/bin", cwd=home, roots=[home],
                                           home=home)
    assert names == ["ls"]


def test_program_by_path_inside_root_is_flagged(home):
    _exe(home / "proj" / "tool")
    names, _ = programs_from_writable_dirs(["./tool"], path="/bin", cwd=home / "proj",
                                           roots=[home], home=home)
    assert names == ["./tool"]


def test_unknown_path_is_conservative(home):
    names, unknown = programs_from_writable_dirs(["ls"], path=None, cwd=home, roots=[home],
                                                 home=home)
    assert unknown is True and names == []
    _, no_programs = programs_from_writable_dirs(["cd"], path=None, cwd=home, roots=[home],
                                                 home=home)
    assert no_programs is False  # only builtins: nothing to resolve


# ---------------------------------------------------------------------------
# Fix round 1: Ruling 60 (git config writers) and M4 (open only as the program)
# ---------------------------------------------------------------------------


def _repo(path: Path) -> Path:
    (path / ".git").mkdir(parents=True)
    return path


@pytest.mark.parametrize("command", [
    "git remote add origin https://example.com/x.git",
    "git remote set-url origin https://example.com/y.git",
    "git remote rename origin upstream",
    "git remote remove origin",
    "git remote rm origin",
    "git config user.name Me",
    "git config --local core.autocrlf false",
    "git config --unset user.name",
    "git config set user.name Me",
    "git branch -u origin/main",
    "git branch --set-upstream-to=origin/main",
    "git branch --unset-upstream",
    "git submodule init",
])
def test_git_config_writers_need_the_repo_config(home, command):
    proj = _repo(home / "proj")
    w = _writes(command, proj, home)
    assert w.paths == (str(proj / ".git" / "config"),)
    assert w.configures and not w.creates


@pytest.mark.parametrize("command", [
    "git config user.name",
    "git config --get user.name",
    "git config --list",
    "git config get user.name",
    "git config --global user.name Me",
    "git config -f other.cfg a.b c",
    "git remote -v",
    "git remote show origin",
    "git branch -vv",
])
def test_git_config_reads_and_other_files_need_nothing(home, command):
    proj = _repo(home / "proj")
    assert _writes(command, proj, home).paths == ()


def test_git_config_found_by_walking_up_from_a_subfolder(home):
    proj = _repo(home / "proj")
    (proj / "src" / "deep").mkdir(parents=True)
    w = _writes("git remote add o x", proj / "src" / "deep", home)
    assert w.paths == (str(proj / ".git" / "config"),)


def test_git_config_follows_a_gitfile(home):
    """A submodule checkout: `.git` is a file pointing into the superproject."""
    top = _repo(home / "proj")
    modules = top / ".git" / "modules" / "lib"
    modules.mkdir(parents=True)
    sub = top / "lib"
    sub.mkdir()
    (sub / ".git").write_text("gitdir: ../.git/modules/lib\n")
    w = _writes("git config user.name Me", sub, home)
    assert w.paths == (str(modules / "config"),)


def test_git_config_in_a_linked_worktree_uses_the_common_dir(home):
    main = _repo(home / "proj")
    admin = main / ".git" / "worktrees" / "wt"
    admin.mkdir(parents=True)
    (admin / "commondir").write_text("../..\n")
    wt = home / "wt"
    wt.mkdir()
    (wt / ".git").write_text(f"gitdir: {admin}\n")
    w = _writes("git remote add o x", wt, home)
    assert w.paths == (str(main / ".git" / "config"),)
    add = _writes("git worktree add ../wt2", wt, home)
    assert str(main / ".git" / "worktrees") in add.paths
    assert str(main / ".git" / "config") in add.paths


def test_git_config_writer_outside_a_repo_needs_nothing(home):
    assert _writes("git remote add o x", home / "proj", home).paths == ()


def test_git_config_writer_with_unknown_cwd_is_undetermined(home):
    _repo(home / "proj")
    assert _writes('cd "$X" && git remote add o x', home / "proj", home).undetermined


def test_git_worktree_add_also_writes_config(home):
    proj = _repo(home / "proj")
    w = _writes("git worktree add ../wt", proj, home)
    assert str(proj / ".git" / "config") in w.paths and w.creates


@pytest.mark.parametrize("command, expected", [
    ("env -u open ls", False),        # -u takes a value: `open` is an env var name
    ("env FOO=1 open x", True),
    ("nohup open README.md", True),
    ("timeout 5 open x", True),
    ("nice -n 5 open x", True),
    ("echo open", False),
    ("command -v open", False),
    ("open -a Safari", True),
])
def test_opens_app_only_when_open_is_the_program(command, expected):
    assert opens_app(simple_commands(command) or []) is expected
