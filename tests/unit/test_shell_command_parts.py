"""Pure helpers behind the ``shell`` tool (S4a): command parts, sudo argv, repo
creation write paths, the session base PATH and program resolution (Ruling 58).

All hermetic: temp folders only, no subprocess except an injected runner.
"""

from __future__ import annotations

import os
import shlex
import shutil
import stat
import subprocess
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


# ---------------------------------------------------------------------------
# Ruling 60b: every git command that can write .git/config
# ---------------------------------------------------------------------------


@pytest.fixture
def repo(home) -> Path:
    proj = _repo(home / "proj")
    heads = proj / ".git" / "refs" / "heads"
    heads.mkdir(parents=True)
    (heads / "main").write_text("0" * 40 + "\n")
    (proj / ".git" / "refs" / "tags").mkdir()
    remotes = proj / ".git" / "refs" / "remotes" / "origin"
    remotes.mkdir(parents=True)
    for name in ("x", "topic", "main", "feature-only-on-remote"):
        (remotes / name).write_text("0" * 40 + "\n")
    (proj / ".git" / "refs" / "tags" / "v1").write_text("0" * 40 + "\n")
    (proj / ".git" / "packed-refs").write_text(
        "# pack-refs with: peeled\n" + "1" * 40 + " refs/heads/packed\n")
    (proj / "README.md").write_text("hi")
    return proj


@pytest.mark.parametrize("command", [
    # git branch: rename / copy / delete / tracking / description / creation
    "git branch -m old new", "git branch -M new", "git branch -c a b", "git branch -C a b",
    "git branch -d topic", "git branch -D topic", "git branch --delete topic",
    "git branch --move a b", "git branch --copy a b", "git branch -vD topic",
    "git branch --track topic origin/topic", "git branch -t topic origin/topic",
    "git branch -u origin/main", "git branch --set-upstream-to=origin/main",
    "git branch --unset-upstream", "git branch --edit-description",
    # creation that configures tracking (Ruling 60c)
    "git branch topic origin/topic", "git branch topic refs/remotes/origin/x",
    "git branch topic remotes/origin/x", "git branch topic @{upstream}",
    "git branch --track=direct topic main",
    "git checkout -B topic origin/x", "git checkout -b topic origin/x",
    "git checkout --track origin/x", "git checkout -t origin/x",
    "git checkout feature-only-on-remote",
    "git switch -c topic origin/x", "git switch -C topic -t main",
    "git switch --create topic --track main",
    "git switch --track origin/x", "git switch feature-only-on-remote",
    # push / pull / fetch with upstream
    "git push -u origin topic", "git push --set-upstream origin topic",
    "git pull --set-upstream origin main", "git fetch --set-upstream origin main",
    # remote edits
    "git remote add o https://x", "git remote rename o p", "git remote remove o",
    "git remote rm o", "git remote set-url o https://y", "git remote set-branches o main",
    # maintenance (gc and unregister don't touch the repo config: verified with real git)
    "git maintenance register", "git maintenance start",
])
def test_ruling_60b_config_writers(repo, home, command):
    w = _writes(command, repo, home)
    assert str(repo / ".git" / "config") in w.paths, command
    assert w.configures


@pytest.mark.parametrize("command", [
    "git branch", "git branch -a", "git branch -vv", "git branch --list 'feat*'",
    "git branch -r", "git branch --contains HEAD", "git branch --merged main",
    "git branch --show-current",
    # plain creation writes refs only (Ruling 60c)
    "git branch topic", "git branch topic main", "git branch topic v1",
    "git branch --no-track topic origin/x", "git branch topic HEAD~1",
    "git checkout -b topic", "git checkout -B topic main",
    "git checkout -b topic --no-track origin/x", "git checkout --no-track feature-only-on-remote",
    "git switch -c topic", "git switch -C topic", "git switch --create topic main",
    "git switch -c topic --no-track origin/x",
    "git checkout README.md", "git checkout -- README.md", "git checkout main",
    "git checkout packed", "git checkout v1", "git checkout HEAD~1", "git checkout abc1234",
    "git checkout --detach origin/x", "git checkout --no-guess feature-only-on-remote",
    "git checkout -", "git switch main", "git switch --detach origin/x", "git switch -",
    "git switch --no-guess feature-only-on-remote",
    "git push origin topic", "git pull", "git fetch origin",
    "git remote", "git remote -v", "git remote show o", "git remote prune o",
    "git remote set-head o -a", "git remote get-url o",
    "git tag v2", "git maintenance run", "git maintenance unregister", "git gc", "git gc --auto",
])
def test_ruling_60b_non_writers(repo, home, command):
    assert _writes(command, repo, home).paths == (), command


def test_autosetupmerge_always_makes_plain_creation_track(repo, home):
    (repo / ".git" / "config").write_text("[branch]\n\tautoSetupMerge = always\n")
    assert _writes("git branch topic", repo, home).paths == (str(repo / ".git" / "config"),)
    assert _writes("git branch --no-track topic", repo, home).paths == ()


def test_autosetupmerge_in_the_owners_global_config(repo, home):
    (home / ".gitconfig").write_text("[branch]\n  autosetupmerge = always\n")
    assert _writes("git switch -c topic", repo, home).configures
    (repo / ".git" / "config").write_text("[branch]\n\tautoSetupMerge = false\n")
    assert not _writes("git switch -c topic", repo, home).configures  # the repo wins


# ---------------------------------------------------------------------------
# Cross-check against real git: does the command rewrite .git/config?
# ---------------------------------------------------------------------------

_GIT = shutil.which("git")

_SUB = ["git submodule add -q ../subsrc sm", "git commit -qm sm"]

# (setup commands run first, the command under test, needs the config path?)
_REAL_GIT_CASES: list[tuple[list[str], str, bool]] = [
    ([], "git branch topic", False),
    ([], "git branch topic main", False),
    ([], "git branch --no-track topic origin/main", False),
    ([], "git branch topic origin/main", True),
    ([], "git branch -t topic main", True),
    (["git branch topic"], "git branch -m topic topic2", True),  # no config section
    (["git branch topic"], "git branch -c topic topic2", True),
    (["git branch topic"], "git branch -d topic", True),
    (["git branch topic"], "git branch -D topic", True),
    (["git branch topic origin/main"], "git branch -d topic", True),
    ([], "git branch -u origin/main main", True),
    (["git branch -u origin/main main"], "git branch --unset-upstream main", True),
    ([], "git checkout -q -b topic", False),
    ([], "git checkout -q -b topic origin/main", True),
    ([], "git checkout -q -b topic --no-track origin/main", False),
    ([], "git checkout -q feature", True),  # guessed from origin/feature
    ([], "git checkout -q main", False),
    ([], "git switch -q -c topic", False),
    ([], "git switch -q -c topic origin/main", True),
    ([], "git switch -q feature", True),
    ([], "git push -q -u origin main", True),
    ([], "git push -q origin main", False),
    ([], "git fetch -q --set-upstream origin main", True),
    ([], "git fetch -q origin", False),
    ([], "git remote add other ../up.git", True),
    ([], "git remote set-url origin ../up.git", True),
    ([], "git config user.name Me", True),
    ([], "git config core.bare", False),
    ([], "git gc -q", False),
    ([], "git maintenance register", True),
    # Ruling 67 (N1): the guess needs a remote branch of that name
    ([], "git checkout -q origin/feature", False),  # detached
    (["rm f.txt"], "git checkout f.txt", False),  # restores a deleted file
    (["rm -r d"], "git checkout d", False),
    # N2: more config writers
    (_SUB, "git submodule sync", True),
    (_SUB, "git submodule deinit -f sm", True),
    (_SUB, "git submodule set-url sm ../subsrc", True),
    (_SUB, "git submodule set-branch -b main sm", False),
    ([], "git config -f .git/config x.y z", True),
    ([], "git config --file=.git/config x.y z", True),
    ([], "git config -f other.cfg x.y z", False),
    ([], "git -C d config -f ../.git/config x.y z", True),
    ([], "git fetch -q --filter=blob:none origin", True),
    ([], "git fetch -q --refetch origin", False),
    ([], "git sparse-checkout init", True),
    ([], "git sparse-checkout set d", True),
    (["git sparse-checkout set d"], "git sparse-checkout reapply", False),
    (["git sparse-checkout set d"], "git sparse-checkout disable", False),
    ([], "git -c branch.autoSetupMerge=always branch topic main", True),
    ([], "git -c branch.autoSetupMerge=false branch topic origin/main", False),
    ([], "git -c user.name=x branch topic main", False),
    # N3: --track=inherit and autoSetupMerge modes
    ([], "git branch --track=inherit topic main", False),  # main has no upstream
    (["git branch -u origin/main main"], "git branch --track=inherit topic main", True),
    ([], "git branch --track=inherit topic origin/main", False),
    ([], "git checkout -q -b x --track=inherit main", False),
    (["git config branch.autoSetupMerge false"], "git branch topic origin/main", False),
    (["git config branch.autoSetupMerge simple"], "git branch topic origin/main", False),
    (["git config branch.autoSetupMerge simple"], "git branch feature origin/feature", True),
    (["git config branch.autoSetupMerge inherit"], "git branch topic main", False),
    (["git config branch.autoSetupMerge inherit", "git branch -u origin/main main"],
     "git branch topic main", True),
    (["git config branch.autoSetupMerge always"], "git branch topic", True),
]


def _git_env(tmp: Path) -> dict[str, str]:
    env = {k: v for k, v in os.environ.items() if not k.startswith("GIT_")}
    env.update(HOME=str(tmp), GIT_CONFIG_NOSYSTEM="1", GIT_CONFIG_GLOBAL=str(tmp / "global"),
               GIT_AUTHOR_NAME="t", GIT_AUTHOR_EMAIL="t@t", GIT_COMMITTER_NAME="t",
               GIT_COMMITTER_EMAIL="t@t", GIT_TERMINAL_PROMPT="0")
    return env


def _real_repo(tmp: Path) -> tuple[Path, dict[str, str]]:
    """A repo with a local bare `origin` that has main and feature (no network)."""
    tmp.mkdir(parents=True, exist_ok=True)
    env = _git_env(tmp)

    def git(*args: str, cwd: Path) -> None:
        subprocess.run([_GIT, *args], cwd=cwd, env=env, check=True, capture_output=True)

    (tmp / "global").write_text('[protocol "file"]\n\tallow = always\n')
    git("init", "-q", "--bare", "-b", "main", "up.git", cwd=tmp)
    git("init", "-q", "-b", "main", "subsrc", cwd=tmp)
    git("commit", "-q", "--allow-empty", "-m", "s", cwd=tmp / "subsrc")
    repo = tmp / "r"
    git("init", "-q", "-b", "main", str(repo), cwd=tmp)
    (repo / "f.txt").write_text("x\n")
    (repo / "d").mkdir()
    (repo / "d" / "g.txt").write_text("y\n")
    git("add", ".", cwd=repo)
    git("commit", "-q", "-m", "init", cwd=repo)
    git("remote", "add", "origin", "../up.git", cwd=repo)
    git("push", "-q", "origin", "main", "main:feature", cwd=repo)
    git("fetch", "-q", "origin", cwd=repo)
    return repo, env


@pytest.mark.skipif(_GIT is None, reason="git not installed")
@pytest.mark.parametrize("setup, command, expected", _REAL_GIT_CASES,
                         ids=[c for _, c, _ in _REAL_GIT_CASES])
def test_rules_match_real_git(tmp_path, setup, command, expected):
    """Ruling 60c: the rules are checked against what git actually does: a rewrite of
    .git/config (new inode or mtime), which the sandbox would deny."""
    repo, env = _real_repo(tmp_path)
    for step in setup:
        subprocess.run(step, shell=True, cwd=repo, env=env, check=True, capture_output=True)
    cmds = simple_commands(command)
    assert cmds is not None
    # The rules judge the repo as it is before the command runs.
    predicted = repo_creation_writes(cmds, cwd=repo, home=tmp_path)
    config_path = os.path.realpath(repo / ".git" / "config")
    config = repo / ".git" / "config"
    before = os.stat(config)
    os.utime(config, ns=(before.st_atime_ns, before.st_mtime_ns - 5_000_000_000))
    before = os.stat(config)
    done = subprocess.run(shlex.split(command), cwd=repo, env=env, capture_output=True)
    assert done.returncode == 0, done.stderr
    after = os.stat(config)
    rewritten = (after.st_ino, after.st_mtime_ns) != (before.st_ino, before.st_mtime_ns)
    assert rewritten is expected, f"git: {command} rewrote config={rewritten}"
    assert (config_path in predicted.paths) is expected, f"rules: {command} → {predicted.paths}"


# ---------------------------------------------------------------------------
# Ruling 67 (N1-N4) on the fake repo
# ---------------------------------------------------------------------------


@pytest.mark.parametrize("command", [
    "git checkout origin/x",            # detached HEAD on a remote-tracking branch
    "git checkout deleted-file.py",     # restoring a deleted file: no such remote branch
    "git switch nowhere",               # no remote has it: git fails on its own
])
def test_guess_needs_a_remote_branch_of_that_name(repo, home, command):
    assert _writes(command, repo, home).paths == ()


def test_guess_from_packed_remote_refs(repo, home):
    (repo / ".git" / "packed-refs").write_text(
        "# pack-refs\n" + "2" * 40 + " refs/remotes/upstream/packed-only\n")
    assert _writes("git checkout packed-only", repo, home).configures


@pytest.mark.parametrize("command, kinds", [
    ("git submodule sync", {"config"}), ("git submodule deinit -f sm", {"config"}),
    ("git submodule set-url sm x", {"config"}), ("git submodule set-branch -b main sm", set()),
    ("git config -f .git/config a.b c", {"config"}), ("git config --file .git/config a.b c",
                                                     {"config"}),
    ("git config -f other.cfg a.b c", set()), ("git config -f .git/config a.b", set()),
    ("git fetch --filter=blob:none origin", {"config"}), ("git fetch --refetch origin", set()),
    ("git sparse-checkout init", {"config", "info"}), ("git sparse-checkout set d",
                                                       {"config", "info"}),
    ("git sparse-checkout add e", {"info"}), ("git sparse-checkout reapply", set()),
    ("git sparse-checkout disable", set()),
    ("git -c branch.autoSetupMerge=always branch t main", {"config"}),
    ("git -c branch.autosetupmerge=false branch t origin/x", set()),
    ("git -c user.name=x branch t main", set()),
])
def test_ruling_67_missed_writers(repo, home, command, kinds):
    expected = {str(repo / ".git" / kind) for kind in kinds}
    assert set(_writes(command, repo, home).paths) == expected


def test_track_inherit_needs_an_upstream_to_copy(repo, home):
    assert _writes("git branch --track=inherit t main", repo, home).paths == ()
    (repo / ".git" / "config").write_text(
        '[branch "main"]\n\tremote = origin\n\tmerge = refs/heads/main\n')
    assert _writes("git branch --track=inherit t main", repo, home).configures
    assert not _writes("git branch --track=inherit t origin/x", repo, home).configures


@pytest.mark.parametrize("mode, command, expected", [
    ("false", "git branch t origin/x", False),
    ("simple", "git branch t origin/x", False),
    ("simple", "git branch x origin/x", True),
    ("inherit", "git branch t main", False),
    ("always", "git branch t main", True),
    ("true", "git branch t origin/x", True),
])
def test_autosetupmerge_modes(repo, home, mode, command, expected):
    (repo / ".git" / "config").write_text(f"[branch]\n\tautoSetupMerge = {mode}\n")
    assert _writes(command, repo, home).configures is expected


def test_sparse_checkout_in_a_linked_worktree_uses_its_own_info(home):
    main = _repo(home / "proj")
    admin = main / ".git" / "worktrees" / "wt"
    admin.mkdir(parents=True)
    (admin / "commondir").write_text("../..\n")
    wt = home / "wt"
    wt.mkdir()
    (wt / ".git").write_text(f"gitdir: {admin}\n")
    w = _writes("git sparse-checkout set d", wt, home)
    assert set(w.paths) == {str(main / ".git" / "config"), str(admin / "info")}


def test_unknown_cwd_is_undetermined_without_paths(repo, home):
    """N4: no refusal: the caller cards the command without the protected paths."""
    w = _writes('cd "$D" && git checkout main && git init', repo, home)
    assert w.paths == () and w.undetermined == "git checkout"
    later = _writes('cd "$D" && git status; cd /tmp && git status', repo, home)
    assert later.undetermined is None


def test_xcode_toolchain_precedes_shims_and_preserves_developer_utilities(home, tmp_path):
    developer = tmp_path / "Xcode.app" / "Contents" / "Developer"
    utilities = developer / "usr" / "bin"
    toolchain = developer / "Toolchains" / "XcodeDefault.xctoolchain" / "usr" / "bin"
    utilities.mkdir(parents=True)
    toolchain.mkdir(parents=True)
    path = build_base_path("", developer_bin=str(utilities), roots=[home], home=home,
                          temp_dirs=())
    assert path.split(":")[:3] == [str(toolchain), str(utilities), "/usr/bin"]


def test_xcode_toolchain_is_excluded_when_writable(home, tmp_path):
    developer = home / "Xcode.app" / "Contents" / "Developer"
    utilities = developer / "usr" / "bin"
    toolchain = developer / "Toolchains" / "XcodeDefault.xctoolchain" / "usr" / "bin"
    utilities.mkdir(parents=True)
    toolchain.mkdir(parents=True)
    path = build_base_path("", developer_bin=str(utilities), roots=[home], home=home,
                          temp_dirs=())
    assert path == "/usr/bin:/bin:/usr/sbin:/sbin"
