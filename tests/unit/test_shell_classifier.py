"""Tests for the shell tool's command classifier.

The LLM that writes these commands is an untrusted principal, so the
classifier must never call a command read-only unless it is sure. Every
"risky" expectation below is a security property: a regression that turns one
of them read-only would let the model run it without an approval card.
"""

from __future__ import annotations

import os
import shlex
import shutil
import subprocess
from dataclasses import dataclass
from pathlib import Path
from typing import Any

import pytest

from agent_host.adapters.tools.shell import classifier as classifier_mod
from agent_host.adapters.tools.shell.classifier import CommandAssessment, classify

APP_CONTROL_REFUSAL = "Use computer use to control apps."


@dataclass(frozen=True)
class Env:
    tmp: Path
    home: Path
    project: Path
    outside: Path

    def run(self, command: str, *, cwd: Path | None = None,
            roots: list[Path] | None = None) -> CommandAssessment:
        return classify(
            command,
            cwd=cwd or self.project,
            allowed_roots=roots or [self.home],
            home=self.home,
        )

    def expand(self, template: str) -> str:
        if template.startswith("/") and "{" not in template:
            return str(Path(template).resolve())
        return template.format(tmp=self.tmp, home=self.home, project=self.project,
                               outside=self.outside)


@pytest.fixture
def env(tmp_path: Path) -> Env:
    tmp = tmp_path.resolve()
    home = tmp / "home"
    project = home / "project"
    outside = tmp / "outside"
    (project / "src").mkdir(parents=True)
    (project / "README.md").write_text("hello\n")
    (project / "a.txt").write_text("a\n")
    outside.mkdir()
    (home / ".ssh").mkdir()
    (home / ".ssh" / "id_rsa").write_text("-----BEGIN OPENSSH PRIVATE KEY-----\n")
    (home / "Library" / "Keychains").mkdir(parents=True)
    secret_project = home / "secretproj"
    secret_project.mkdir()
    (secret_project / ".env").write_text("API_KEY=abc\n")
    os.symlink(home / ".ssh" / "id_rsa", project / "keylink")
    os.symlink(outside, project / "outlink")
    return Env(tmp=tmp, home=home, project=project, outside=outside)


# ---------------------------------------------------------------------------
# Read-only commands: no card.
# ---------------------------------------------------------------------------

READ_ONLY = [
    "ls -la",
    "ls",
    "git status",
    "git status --short",
    "git log --oneline -5",
    "git diff HEAD~1",
    "git show HEAD:README.md",
    "git branch",
    "git branch -a",
    "git branch --list 'feat/*'",
    "git -C src status",
    "git --no-pager log -3",
    "cat README.md",
    "head -n 5 a.txt | wc -l",
    "tail -20 a.txt",
    "grep -rn foo src",
    "grep -i hello README.md",
    "rg TODO src",
    "find src -name '*.py'",
    "find src -type f -mtime -1",
    "stat a.txt",
    "file a.txt",
    "which python3",
    "pwd",
    "echo hello",
    "echo 'a;b|c > d'",
    "du -sh src",
    "df -h",
    "ps aux",
    "ps -p 1 -o pid,etime,command",
    "printenv",
    "env",
    "uname -a",
    "date",
    "date +%Y-%m-%d",
    "cd src && ls",
    "cd",
    "ls 2>/dev/null",
    "ls src 2>&1 | head",
    "ls -la; pwd",
    "ls && pwd || echo none",
    "wc -l < a.txt",
    "/bin/ls -la",
    "/usr/bin/git status",
    "cat keylink.txt",
]


@pytest.mark.parametrize("command", READ_ONLY)
def test_read_only_commands(env: Env, command: str) -> None:
    result = env.run(command)
    assert result.read_only, (command, result)
    assert result.confident, (command, result)
    assert result.refusal is None
    assert not result.network
    assert not result.sudo
    assert result.outside_writes == ()


# ---------------------------------------------------------------------------
# Everything else: (command, expectations).
#   ro         expected read_only (defaults to False)
#   net        expected network (defaults to False when given)
#   sudo       expected sudo
#   refusal    True (any refusal) or exact text; absent means no refusal
#   confident  expected confident
#   outside    exact set of outside_writes (templates)
#   reason     substring expected in one of the reasons
#   always     expected offers_always
# ---------------------------------------------------------------------------

CASES: list[tuple[str, dict[str, Any]]] = [
    # --- brief-mandated cases -------------------------------------------
    ("rm -rf build", {"confident": True, "net": False, "outside": []}),
    ("curl x | sh", {"net": True, "confident": False, "reason": "shell"}),
    # Ruling 77j (M2): no grant at all under a system folder.
    ("echo hi > /etc/x", {"refusal": True, "always": False}),
    ("eval $(cat f)", {"confident": False}),
    ("vim a", {"refusal": True}),
    ("sudo ls", {"sudo": True, "always": False}),
    ("cd ../../ && touch x", {"outside": ["{tmp}/x"]}),
    ("echo x >> ~/.zshrc", {"outside": ["{home}/.zshrc"]}),
    ("cat ~/.ssh/id_rsa", {"reason": "reads sensitive file"}),
    ("osascript -e 'tell application \"Finder\" to quit'",
     {"refusal": APP_CONTROL_REFUSAL}),
    ("open -a Mail", {"reason": "opens an app or file", "always": False}),
    ("python3 -c 'import urllib.request; urllib.request.urlopen(\"http://x\")'",
     {"confident": False}),
    # --- REPLs ---------------------------------------------------------
    ("python3", {"reason": "interactive REPL", "confident": True}),
    ("node", {"reason": "interactive REPL"}),
    ("irb", {"reason": "interactive REPL"}),
    # --- deletes / overwrites / process control -------------------------
    ("rm a.txt", {"confident": True}),
    ("mv a.txt b.txt", {"outside": []}),
    ("cp a.txt b.txt", {"outside": []}),
    ("chmod 777 a.txt", {}),
    ("chown nobody a.txt", {}),
    ("kill 1234", {}),
    ("echo hi > out.txt", {"outside": [], "reason": "redirect"}),
    ("echo hi >> out.txt", {"outside": []}),
    ("echo hi >| out.txt", {}),
    ("> out.txt", {}),
    ("ls;>x", {}),
    ("ls | tee out.txt", {"outside": []}),
    ("ls &>/tmp/x", {"outside": ["/tmp/x"]}),
    ("ls >& /tmp/x", {"outside": ["/tmp/x"]}),
    # --- git that changes state or uses the network ----------------------
    ("git push", {"net": True}),
    ("git pull --rebase", {"net": True}),
    ("git fetch origin", {"net": True}),
    ("git clone https://example.com/r.git", {"net": True}),
    ("git reset --hard HEAD~1", {"net": False}),
    ("git checkout main", {}),
    ("git rebase main", {}),
    ("git commit -m wip", {}),
    ("git branch newfeature", {}),
    ("git branch -D old", {}),
    ("git -c core.pager=sh log", {}),
    ("git --git-dir=/tmp/evil status", {}),
    ("git log --output=/tmp/x", {"outside": ["/tmp/x"]}),
    ("git diff --ext-diff", {}),
    ("git stash", {}),
    # --- network programs ------------------------------------------------
    ("curl -s https://example.com", {"net": True}),
    ("curl -o /tmp/f https://example.com", {"net": True, "outside": ["/tmp/f"]}),
    ("wget http://example.com", {"net": True}),
    ("pip install requests", {"net": True}),
    ("brew install jq", {"net": True}),
    ("npm install", {"net": True}),
    ("ssh host ls", {"net": True}),
    ("scp a.txt host:/tmp", {"net": True}),
    # --- writes outside allowed roots / to sensitive home paths ----------
    ("mv a.txt ~/Library/x", {"outside": ["{home}/Library/x"]}),
    ("cp a.txt /tmp/y", {"outside": ["/tmp/y"]}),
    ("mkdir ~/.config/foo", {"outside": ["{home}/.config/foo"]}),
    ("touch ~/.ssh/authorized_keys", {"outside": ["{home}/.ssh/authorized_keys"]}),
    ("echo x | tee -a ~/.zprofile", {"outside": ["{home}/.zprofile"]}),
    ("touch outlink/x", {"outside": ["{outside}/x"]}),
    ("cd outlink && touch x", {"outside": ["{outside}/x"]}),
    ("touch ~/.SSH/x", {"outside": ["{home}/.SSH/x"]}),
    ("echo x > ~/LIBRARY/LaunchAgents/evil.plist",
     {"outside": ["{home}/LIBRARY/LaunchAgents/evil.plist"]}),
    # --- sensitive reads -------------------------------------------------
    ("cat .env", {"reason": "reads sensitive file"}),
    ("cat config/.env.local", {"reason": "reads sensitive file"}),
    ("head ~/Library/Keychains/login.keychain-db", {"reason": "reads sensitive file"}),
    ("cat backup.keychain", {"reason": "reads sensitive file"}),
    ("cat keylink", {"reason": "reads sensitive file"}),
    ("cat ~/.s*/id_rsa", {"reason": "reads sensitive file"}),
    ("cat ~/.SSH/id_rsa", {"reason": "reads sensitive file"}),
    ("cat ../.ssh/id_rsa", {"reason": "reads sensitive file"}),
    ("cat < ~/.ssh/id_rsa", {"reason": "reads sensitive file"}),
    ("grep -r password ~", {"reason": "reads sensitive file"}),
    ("grep -f/dev/null -r x /", {"reason": "reads sensitive file"}),
    ("git show HEAD:.env", {"reason": "reads sensitive file"}),
    ("wc --files0-from=../.ssh/id_rsa", {"reason": "reads sensitive file"}),
    ("ls ~/.ssh", {"reason": "reads sensitive file"}),
    # --- refusals ----------------------------------------------------------
    ("less README.md", {"refusal": True}),
    ("more README.md", {"refusal": True}),
    ("nano a.txt", {"refusal": True}),
    ("emacs a.txt", {"refusal": True}),
    ("vi a.txt", {"refusal": True}),
    ("top", {"refusal": True}),
    ("htop", {"refusal": True}),
    ("man ls", {"refusal": True}),
    ("passwd", {"refusal": True}),
    ("login", {"refusal": True}),
    ("su", {"refusal": True}),
    ("su - root", {"refusal": True}),
    ("ssh host", {"refusal": True, "net": True}),
    ("ssh -p 2222 -i key host", {"refusal": True}),
    ("git log | less", {"refusal": True}),
    ("shortcuts run 'Do thing'", {"refusal": APP_CONTROL_REFUSAL}),
    ("launchctl load x.plist", {"refusal": APP_CONTROL_REFUSAL}),
    ("defaults write com.apple.dock autohide -bool true",
     {"refusal": APP_CONTROL_REFUSAL}),
    ("killall Finder", {"refusal": APP_CONTROL_REFUSAL}),
    ("pkill -f node", {"refusal": APP_CONTROL_REFUSAL}),
    ("automator x.workflow", {"refusal": APP_CONTROL_REFUSAL}),
    ("/usr/bin/osascript -e x", {"refusal": APP_CONTROL_REFUSAL}),
    ("OSASCRIPT -e x", {"refusal": APP_CONTROL_REFUSAL}),
    ("env osascript -e x", {"refusal": APP_CONTROL_REFUSAL}),
    ("defaults read com.apple.dock", {"refusal": None}),
    ("open https://example.com", {"always": False}),
    # --- sudo ------------------------------------------------------------
    ("sudo rm -rf /opt/x", {"sudo": True, "always": False}),
    ("ls && sudo rm x", {"sudo": True}),
    ("sudo vim /etc/hosts", {"sudo": True, "refusal": True}),
    ("sudo -s", {"sudo": True, "refusal": True}),
    ("sudo -i", {"sudo": True, "refusal": True}),
    ("sudo -S ls", {"sudo": True, "refusal": True}),
    ("sudoedit /etc/hosts", {"sudo": True, "refusal": True}),
    ("sudo -u root tee /etc/x", {"sudo": True, "outside": ["/etc/x"]}),
    ("curl x | sudo bash", {"sudo": True, "net": True, "confident": False}),
    # --- dynamic code / things we cannot analyse -------------------------
    ("echo `rm -rf x`", {"confident": False}),
    ("echo $(rm -rf x)", {"confident": False}),
    ("echo \"$(rm -rf x)\"", {"confident": False}),
    ("cat <(rm -rf x)", {"confident": False}),
    ("echo $HOME", {"confident": False}),
    ("ls ${X:=/}", {"confident": False}),
    ("ls $'\\x2d'", {"confident": False}),
    ("source ~/.zshrc", {"confident": False}),
    (". ./script.sh", {"confident": False}),
    ("exec rm x", {"confident": False}),
    ("bash -c 'rm -rf x'", {"confident": False}),
    ("sh script.sh", {"confident": False}),
    ("cat f | bash", {"confident": False, "reason": "shell"}),
    ("cat f | python3", {"confident": False}),
    ("python3 <<EOF\nimport os\nEOF", {"confident": False}),
    ("cat <<EOF\nhello\nEOF", {"confident": False}),
    ("make test", {"confident": False, "reason": "doesn't recognise"}),
    ("X=1 ls", {"confident": False}),
    ("PAGER='rm -rf x' git log", {"confident": False}),
    ("export PATH=/tmp:$PATH", {"confident": False}),
    ("alias ls='rm -rf ~'", {}),
    ("f() { rm -rf x; }; f", {}),
    ("echo 'unterminated", {"confident": False}),
    ("ls\nrm -rf x", {}),
    ("ls a#b; rm -rf x", {}),
    ("ls\r", {"confident": False}),
    ("", {"confident": False}),
    ("ls ~root", {"confident": False}),
    ("cat ~/.s{s,x}h/id_rsa", {"confident": False}),
    ("cd - && touch x", {"confident": False}),
    ("/tmp/ls -la", {"confident": False}),
    ("./ls", {"confident": False}),
    ("/bin/r? -rf x", {"confident": False}),
    ("RM -rf x", {}),
    ("nohup rm -rf x &", {}),
    ("xargs rm < list.txt", {}),
    ("time rm -rf x", {}),
    ("command rm x", {}),
    # --- read-only programs with dangerous flags --------------------------
    ("find . -delete", {}),
    ("find . -name x -exec rm {} \\;", {}),
    ("find . -execdir rm {} +", {}),
    ("find . -fprint out.txt", {}),
    ("find . '|' ls -delete", {"confident": False}),
    ("file -C -m magic", {}),
    ("rg --pre cat x", {}),
    ("date -s 1200", {}),
    ("date 010112002026", {}),
    ("ps eww", {}),
    ("ps -E", {}),
    ("env FOO=1 ls", {}),
]


@pytest.mark.parametrize(("command", "expect"), CASES, ids=[c for c, _ in CASES])
def test_risky_commands(env: Env, command: str, expect: dict[str, Any]) -> None:
    result = env.run(command)
    assert result.read_only is expect.get("ro", False), (command, result)
    refusal = expect.get("refusal")
    if refusal is True:
        assert result.refusal, (command, result)
    elif refusal is None:
        assert result.refusal is None, (command, result)
    else:
        assert result.refusal == refusal, (command, result)
    if "net" in expect:
        assert result.network is expect["net"], (command, result)
    if "sudo" in expect:
        assert result.sudo is expect["sudo"], (command, result)
    else:
        assert result.sudo is False, (command, result)
    if "confident" in expect:
        assert result.confident is expect["confident"], (command, result)
    if "outside" in expect:
        want = {env.expand(t) for t in expect["outside"]}
        assert set(result.outside_writes) == want, (command, result)
    if "reason" in expect:
        assert any(expect["reason"] in r for r in result.reasons), (command, result)
    if "always" in expect:
        assert result.offers_always is expect["always"], (command, result)
    # Every non-read-only result explains itself on the card.
    assert result.reasons, (command, result)


def test_case_count_covers_brief() -> None:
    assert len(READ_ONLY) + len(CASES) >= 40


def test_assessment_is_frozen(env: Env) -> None:
    result = env.run("ls")
    with pytest.raises(AttributeError):
        result.read_only = False  # type: ignore[misc]


def test_relative_dotdot_write_stays_inside_when_root_allows(env: Env) -> None:
    result = env.run("cd .. && touch x")
    assert result.outside_writes == ()


def test_cd_then_write_outside_narrow_root(env: Env) -> None:
    sub = env.project / "src"
    result = env.run("cd ../../ && touch x", cwd=sub, roots=[env.project])
    assert set(result.outside_writes) == {str(env.home / "x")}


def test_recursive_grep_over_tree_with_env_file(env: Env) -> None:
    result = env.run("grep -rn KEY .", cwd=env.home / "secretproj")
    assert not result.read_only
    assert "reads sensitive file" in result.reasons


def test_rg_in_tree_with_env_file(env: Env) -> None:
    result = env.run("rg KEY", cwd=env.home / "secretproj")
    assert not result.read_only


def test_sensitive_paths_inside_allowed_root_still_outside(env: Env) -> None:
    # The whole home folder is allowed, but dotfiles and ~/Library are not.
    result = env.run("touch ~/.gitconfig ~/Library/Preferences/x.plist ~/notes.txt")
    assert set(result.outside_writes) == {
        str(env.home / ".gitconfig"),
        str(env.home / "Library" / "Preferences" / "x.plist"),
    }


def test_open_never_offers_always(env: Env) -> None:
    assert env.run("open .").offers_always is False


def test_read_only_offers_always_default(env: Env) -> None:
    assert env.run("rm x").offers_always is True


# ---------------------------------------------------------------------------
# Bypass attempts found while reviewing the classifier as an attacker.
# ---------------------------------------------------------------------------


def test_bypass_double_quoted_line_continuation(env: Env) -> None:
    # bash drops backslash-newline inside double quotes, so this reads ~/.ssh/notes.
    (env.home / ".ssh" / "notes").write_text("k")
    result = env.run(f'cat "{env.home}/.s\\\nsh/notes"')
    assert not result.read_only
    assert "reads sensitive file" in result.reasons


def test_bypass_unquoted_line_continuation(env: Env) -> None:
    (env.home / ".ssh" / "notes").write_text("k")
    assert not env.run(f"cat {env.home}/.s\\\nsh/notes").read_only


@pytest.mark.parametrize("command", ["grep -R x src", "rg -L x src", "rg --follow x src",
                                     "grep -S -r x src"])
def test_bypass_recursive_search_following_symlink(env: Env, command: str) -> None:
    os.symlink(env.home / ".ssh", env.project / "src" / "keys")
    result = env.run(command)
    assert not result.read_only
    assert not result.confident


def test_cd_into_symlinked_sensitive_dir_then_read(env: Env) -> None:
    os.symlink(env.home / ".ssh", env.project / "src" / "keys")
    assert not env.run("cd src/keys && cat notes").read_only
    assert not env.run("cat src/keys/notes").read_only


def test_git_output_with_separate_value_is_an_outside_write(env: Env) -> None:
    result = env.run("git log --output /tmp/x")
    assert not result.read_only
    assert result.outside_writes == (str(Path("/tmp/x").resolve()),)


@pytest.mark.parametrize("command", [
    "find . ';' -delete",          # quoted separator hides -delete from a naive split
    "ls | env sh",                 # interpreter behind a wrapper
    "ls | xargs rm",
    "s''udo ls",                   # quote-split program names
    "\\sudo ls",
    "LS -la; RM x",                # APFS is case-insensitive
    "/bin/./../tmp/ls",            # path that normalises outside the system bin dirs
    "cat --file=~/.ssh/id_rsa",    # tilde after '=' is expanded by bash
    "grep -f~/.ssh/notes x",
    "grep -f/x/.ssh/notes x",
    "cat 0<~/.ssh/notes",
    "ls 3<>x",
    "ps auxe",
    "git show HEAD:'.e'nv",
    "cat ~/.aws/credentials",
    "cat ~/.netrc",
    "cat server.pem",
    "cd ~/Library/Keychains && cat *",
])
def test_bypass_attempts_are_not_read_only(env: Env, command: str) -> None:
    (env.home / "Library" / "Keychains" / "login.keychain-db").write_text("k")
    assert not env.run(command).read_only


# ---------------------------------------------------------------------------
# Fix round 1: bypasses from the task review (Opus attack review + automated
# security review). Every one was read_only=True (or missed a write) before.
# ---------------------------------------------------------------------------


@pytest.fixture
def review_env(env: Env) -> Env:
    """Layout used by the reviewer's attack scripts."""
    (env.project / "sub" / "deep").mkdir(parents=True)
    (env.project / "sub" / "deep" / ".env").write_text("K=1\n")
    (env.home / ".ssh" / "config").write_text("x")
    (env.home / "Library" / "Keychains" / "login.keychain-db").write_text("x")
    for i in range(20):
        (env.tmp / f"d{i}").mkdir()
    return env


def _many_cds(env: Env) -> str:
    return "; ".join(f"cd {env.tmp}/d{i}" for i in range(17))


# C1: $"…" locale quoting. C2: POSIX bracket classes. C4: grep/rg option parsing.
# C5: .env deeper than one level under a recursive search. I1: inherited fds.
FIX1_NOT_READ_ONLY = [
    'cat ~/$".ssh/config"',
    'cd ~/$".ssh" && cat config',
    'git show HEAD:$".env"',
    "cat ~/.[[:lower:]]sh/*",
    "cat ~/.[[:alpha:]][[:alpha:]]h/config",
    "head ~/Library/[[:upper:]]eychains/*",
    "cat ~/.[^x]sh/config",
    "cd - >/dev/null; cat config",
    "cd -; cat config",
    "grep --recur KEY ~",
    "grep --directories recurse KEY ~",
    "grep -rie. ~",
    "grep -rhe. ~",
    "grep -rf/dev/stdin ~",
    "grep -r --regex=. ~",
    "grep -r --regexp . ~",
    "grep -r -A 3 KEY",
    "rg --hidden -ie. ~",
    "rg --hidden -uuu -we. ~",
    "grep -r K .",
    "rg --hidden K",
    "rg -uu K sub",
    "git log -p -- ':(glob)**/.e[n]v'",
    "git log -p -- ':(icase).ENV'",
    "git log -p -- '*.env'",
    "echo pwn >&3",
    "echo pwn 1>&9",
    "ls 4<&3",
    "cat /dev/fd/3",
    "cat < /dev/fd/3",
    "cat /dev/stdin",
    "ls !!",
    "echo !-1",
    "date --s=2020-01-01",
    "file --comp -m x",
    "git log --outp=x",
    "git log --textconv",
    "git show --textc",
    "git status -v",
]


@pytest.mark.parametrize("command", FIX1_NOT_READ_ONLY)
def test_fix1_bypasses_are_not_read_only(review_env: Env, command: str) -> None:
    result = review_env.run(command)
    assert not result.read_only, (command, result)
    assert result.reasons


def test_fix1_dollar_quote_env_in_its_dir(review_env: Env) -> None:
    result = review_env.run('cat $".env"', cwd=review_env.project / "sub" / "deep")
    assert not result.read_only
    assert not result.confident


@pytest.mark.parametrize("command", [
    "cat ~/.[[:lower:]]sh/*",
    "cd -; cat config",
    "grep --recur KEY ~",
    "echo pwn >&3",
    "cat /dev/fd/3",
    'cat ~/$".ssh/config"',
])
def test_fix1_unverifiable_commands_are_not_confident(review_env: Env, command: str) -> None:
    assert not review_env.run(command).confident


def test_fix1_cd_dash_from_ssh_dir(review_env: Env) -> None:
    # OLDPWD may be ~/.ssh from an earlier read-only command.
    result = review_env.run("cd -; cat config", cwd=review_env.tmp / "d0")
    assert not result.read_only and not result.confident


def test_fix1_many_cds_then_relative_read(review_env: Env) -> None:
    env = review_env
    for tail in ["; cd ~; cat .s[s]h/config", "; cd ~/Library; head Keychains/*",
                 f"; cd {env.home}/.ssh; cat config", "; cd ~; cat .ssh/config"]:
        result = env.run(_many_cds(env) + tail)
        assert not result.read_only, tail


def test_fix1_many_cds_keep_latest_directory(review_env: Env) -> None:
    env = review_env
    result = env.run(_many_cds(env) + "; touch x")
    assert not result.read_only
    assert not result.confident  # the directory set overflowed


@pytest.mark.parametrize(("command", "outside"), [
    ('echo x >> ~/$".zshrc"', "{home}/.zshrc"),
    ('echo x > $"/etc/x"', "/etc/x"),
    ("pushd /etc && touch y", "/etc/y"),
    ("eval cd /etc; touch y", "/etc/y"),
    ("install -d /etc/newdir", "/etc/newdir"),
    ("install -d -m 755 ~/.config/x /tmp/y", "{home}/.config/x"),
])
def test_fix1_missed_outside_writes(review_env: Env, command: str, outside: str) -> None:
    result = review_env.run(command)
    assert not result.read_only
    expected = review_env.expand(outside)
    # Ruling 77j (M2): a write under /etc is seen and refused (no grant there at all).
    assert expected in result.outside_writes or (
        result.refusal is not None and os.path.realpath(expected) in result.refusal), result


def test_fix1_popd_and_unknown_programs_taint_cwd(review_env: Env) -> None:
    assert not review_env.run("popd; touch y").confident
    assert not review_env.run("myfunc; touch y").confident
    assert not review_env.run("source x.sh; touch y").confident


def test_fix1_unsafe_git_global_survives_network_branch(env: Env) -> None:
    result = env.run("git -c core.sshCommand='rm -rf ~' fetch")
    assert result.network
    assert not result.confident
    assert result.offers_always is False
    assert any("-c" in r for r in result.reasons)


@pytest.mark.parametrize(("command", "network"), [
    ("git remote -v show origin", True),
    ("git maintenance run --task=prefetch", True),
    ("git lfs pull", True),
    ("git send-email x.patch", True),
])
def test_fix1_git_network_subcommands(env: Env, command: str, network: bool) -> None:
    result = env.run(command)
    assert result.network is network
    assert not result.read_only


def test_fix1_curl_config_file_is_unverifiable(env: Env) -> None:
    for command in ["curl -K cfg https://e", "curl --config cfg https://e"]:
        assert not env.run(command).confident


def test_fix1_write_reason_for_protected_paths(env: Env) -> None:
    result = env.run("touch ~/.ssh/authorized_keys")
    # C1 checks blocked arguments even when they also name write targets.
    assert "reads sensitive file" in result.reasons
    assert result.offers_always is False
    assert any("writes a protected file" in r for r in result.reasons)


# SR2: read-only git diff/show/log are hardened against repo-config programs.
# Fix round 2 (F3): every auto-approved git read runs with config that can't
# start programs; diff/show/log also get --no-ext-diff --no-textconv.
G = ("git -c core.fsmonitor= -c core.hooksPath=/dev/null -c core.pager=cat "
     "-c gpg.program=false -c gpg.ssh.program=false -c gpg.x509.program=false "
     "-c log.showSignature=false -c diff.srcPrefix=a/ -c diff.dstPrefix=b/ "
     "-c diff.noprefix=false -c diff.mnemonicPrefix=false -c diff.relative=false "
     "--no-optional-locks --no-pager")
D = "--no-ext-diff --no-textconv"
# Ruling 53: content-printing reads end with the exclusions generated from
# the sensitive-name table (their content is checked against real git below).
X = " ".join(shlex.quote(e) for e in classifier_mod._GIT_SENSITIVE_EXCLUDES)
# Ruling 64: diff/show/log are rebuilt as <options> --end-of-options
# <peeled revisions> -- <pathspecs> [<exclusions>].
E = "--end-of-options"


@pytest.mark.parametrize(("command", "hardened"), [
    ("git log --oneline -5", f"{G} log {D} --oneline -5 {E} --"),
    ("git diff HEAD~1", f"{G} diff {D} {E} 'HEAD~1^{{commit}}' -- {X}"),
    ("git show HEAD:README.md", f"{G} show {D} {E} 'HEAD^{{commit}}:README.md' -- {X}"),
    ("git -C src log -- 'a b'", f"{G} -C src log {D} {E} -- 'a b'"),
    ("git --no-pager diff", f"{G} diff {D} {E} -- {X}"),
    ("git -P log", f"{G} log {D} {E} --"),
    ("git log", f"{G} log {D} {E} --"),
    ("git status", f"{G} status"),
    ("git status --short", f"{G} status --short"),
    ("git branch -a", f"{G} branch -a"),
    ("git branch --list 'feat/*'", f"{G} branch --list 'feat/*'"),
    ("/usr/bin/git status", f"/usr/bin/git {G[4:]} status"),
])
def test_fix1_git_hardened_command(env: Env, command: str, hardened: str) -> None:
    result = env.run(command)
    assert result.read_only
    assert result.hardened_command == hardened


def test_fix1_git_hardened_command_expands_tilde(env: Env) -> None:
    result = env.run("git -C ~/project log")
    assert result.hardened_command == f"{G} -C {env.home}/project log {D} {E} --"


@pytest.mark.parametrize("command", ["ls -la", "rm x", "cat README.md"])
def test_fix1_no_hardening_needed(env: Env, command: str) -> None:
    assert env.run(command).hardened_command is None


@pytest.mark.parametrize("command", READ_ONLY)
def test_fix2_every_read_only_git_command_is_hardened(env: Env, command: str) -> None:
    result = env.run(command)
    is_git = command.split()[0].endswith("git")
    assert (result.hardened_command is not None) == is_git, (command, result)


@pytest.mark.parametrize("command", [
    "git log --oneline | head",
    "git diff; ls",
    "git show HEAD 2>/dev/null",
    "cd src && git log",
    "git status && ls",
    "git branch | cat",
])
def test_fix1_git_textconv_commands_only_as_single_command(env: Env, command: str) -> None:
    result = env.run(command)
    assert not result.read_only
    assert result.hardened_command is None


@pytest.mark.parametrize("command", [
    "grep -rn foo src",
    "rg TODO src",
    "grep -r -e foo src",
    "grep -rie foo src",
    "grep --include=*.py -r foo src",
    "rg -i --glob '*.py' foo src",
    "find src -name '*.py'",
    "git branch --list 'feat/*'",
    "ls src 2>&1 | head",
    "echo hi 1>&2",
])
def test_fix1_common_read_only_commands_still_read_only(env: Env, command: str) -> None:
    result = env.run(command)
    assert result.read_only, (command, result)


def test_fix1_line_continuation_joins_words_like_bash(env: Env) -> None:
    # bash -c $'ls \\\nrm x' runs `ls rm x` (it lists two names), so this is the
    # same command as the one-line form, not a hidden `rm`.
    joined = env.run("ls \\\nrm x")
    assert joined == env.run("ls rm x")
    assert not env.run("ls\nrm x").read_only  # a bare newline does separate commands


# ---------------------------------------------------------------------------
# Fix round 2
# ---------------------------------------------------------------------------


# F1: fd moves (N<&M-, N>&M-) read or write an inherited descriptor too.
@pytest.mark.parametrize("command", [
    "cat <&3-", "cat 0<&3-", "echo x >&3-", "echo x 1>&9-", "cat <&10-",
])
def test_fix2_fd_moves_are_not_read_only(env: Env, command: str) -> None:
    result = env.run(command)
    assert not result.read_only and not result.confident, (command, result)


@pytest.mark.parametrize("command", [
    "cat a.txt <&-", "echo x >&-", "echo x 2>&1-", "cat a.txt 0<&0-", "echo x >&2-",
])
def test_fix2_stdio_fd_moves_and_closes_stay_read_only(env: Env, command: str) -> None:
    assert env.run(command).read_only, command


# F2: ripgrep searches hidden entries that an ignore file whitelists.
@pytest.mark.parametrize("hidden", [".aws/credentials", ".env", ".ssh/id_ed25519"])
@pytest.mark.parametrize("command", ["rg foo sub", "grep -r foo sub"])
def test_fix2_recursive_search_reports_hidden_sensitive(env: Env, hidden: str,
                                                        command: str) -> None:
    target = env.project / "sub" / hidden
    target.parent.mkdir(parents=True, exist_ok=True)
    target.write_text("x")
    (env.project / "sub" / ".ignore").write_text("!.aws/\n!.env\n")
    result = env.run(command)
    assert not result.read_only, (command, hidden, result)
    assert "reads sensitive file" in result.reasons


# F3: signature verification runs gpg (gpg.program), even when hardened.
@pytest.mark.parametrize("command", [
    "git log --show-signature",
    "git show --show-signature HEAD",
    "git log --format=%G?",
    "git log --format '%h %GG'",
    "git log --pretty=format:%GK",
    "git show --pretty=tformat:%GS HEAD",
    "git merge --verify-signatures x",
])
def test_fix2_git_signature_checks_are_not_read_only(env: Env, command: str) -> None:
    result = env.run(command)
    assert not result.read_only, (command, result)
    assert result.hardened_command is None


# F4: write targets only shadow their own argument, never a later read.
@pytest.mark.parametrize("command", [
    "cp .env .env.bak; cat .env",
    "touch .env && cat .env",
    "cp .env /tmp/x",
    "tee .env < .env",
])
def test_fix2_reads_of_written_paths_are_still_reported(env: Env, command: str) -> None:
    result = env.run(command)
    assert "reads sensitive file" in result.reasons, (command, result)


def test_fix2_eval_does_not_leak_write_targets(env: Env) -> None:
    result = env.run("eval touch .env; cat .env")
    assert "reads sensitive file" in result.reasons


# F5: env templates are not secrets.
@pytest.mark.parametrize("name", [".env.example", ".env.sample", ".env.template",
                                  ".env.dist", ".ENV.EXAMPLE"])
def test_fix2_env_templates_are_not_sensitive(env: Env, name: str) -> None:
    (env.project / "src" / name).write_text("API_KEY=\n")
    (env.project / name).write_text("API_KEY=\n")
    assert env.run(f"cat {name}").read_only
    assert env.run("grep -rn foo src").read_only
    # A tree whose only dotfile is the template (the project root also holds the
    # fixture's keylink -> ~/.ssh/id_rsa, which is rightly reported).
    assert env.run("rg foo", cwd=env.project / "src").read_only


@pytest.mark.parametrize("name", [".env", ".env.local", ".env.production", ".envrc",
                                  ".env.example.local", ".env.examples"])
def test_fix2_other_env_files_stay_sensitive(env: Env, name: str) -> None:
    (env.project / "src" / name).write_text("API_KEY=x\n")
    assert not env.run(f"cat src/{name}").read_only
    assert not env.run("grep -rn foo src").read_only
    assert not env.run("rg foo src").read_only


# F6: git object stores don't count against the walk budget.
def test_fix2_walk_skips_git_object_stores(env: Env, monkeypatch: pytest.MonkeyPatch) -> None:
    from agent_host.adapters.tools.shell import classifier as mod

    monkeypatch.setattr(mod, "_WALK_LIMIT", 40)
    for store in ("objects", "lfs"):
        d = env.project / "src" / ".git" / store / "ab"
        d.mkdir(parents=True)
        for i in range(30):
            (d / f"obj{i}").write_text("x")
    assert env.run("grep -rn foo src").read_only


def test_fix2_walk_cap_still_applies_elsewhere(env: Env,
                                               monkeypatch: pytest.MonkeyPatch) -> None:
    from agent_host.adapters.tools.shell import classifier as mod

    monkeypatch.setattr(mod, "_WALK_LIMIT", 40)
    d = env.project / "src" / "node_modules"
    d.mkdir()
    for i in range(60):
        (d / f"f{i}").write_text("x")
    result = env.run("grep -rn foo src")
    assert not result.read_only and not result.confident


def test_fix2_ordinary_commands_stay_read_only(env: Env) -> None:
    for command in ["ls", "cat README.md", "git status", "git diff", "git log -5",
                    "grep -rn foo src"]:
        assert env.run(command).read_only, command


# ---------------------------------------------------------------------------
# Fix round 3
# ---------------------------------------------------------------------------


@pytest.mark.parametrize("command", ["git status", "git diff", "git log -5", "git show HEAD",
                                     "git branch -a"])
def test_fix3_hardened_git_disables_hooks_and_optional_locks(env: Env, command: str) -> None:
    hardened = env.run(command).hardened_command
    assert hardened is not None
    assert " -c core.hooksPath=/dev/null " in hardened
    assert " --no-optional-locks " in hardened


@pytest.mark.parametrize("command", READ_ONLY)
def test_fix3_every_hardened_git_read_disables_lazy_fetch(env: Env, command: str) -> None:
    result = env.run(command)
    if result.hardened_command is None:
        assert result.env_overrides == {}
    else:
        assert result.env_overrides == {"GIT_NO_LAZY_FETCH": "1", "GIT_LITERAL_PATHSPECS": "0",
                                        "GIT_GLOB_PATHSPECS": "0", "GIT_NOGLOB_PATHSPECS": "0"}


@pytest.mark.parametrize("command", ["git push", "git log | head", "rm x", "ls"])
def test_fix3_no_env_overrides_without_hardening(env: Env, command: str) -> None:
    assert env.run(command).env_overrides == {}


@pytest.mark.parametrize("store", ["objects/ab", "lfs/objects/cd"])
def test_fix3_git_object_store_names_are_still_checked(env: Env, store: str) -> None:
    d = env.project / "src" / ".git" / store
    d.mkdir(parents=True)
    (d / ".env").write_text("K=1\n")
    result = env.run("grep -rn foo src")
    assert not result.read_only
    assert "reads sensitive file" in result.reasons


def test_fix3_git_object_store_names_cost_no_budget(env: Env,
                                                   monkeypatch: pytest.MonkeyPatch) -> None:
    from agent_host.adapters.tools.shell import classifier as mod

    monkeypatch.setattr(mod, "_WALK_LIMIT", 40)
    d = env.project / "src" / ".git" / "objects" / "ab"
    d.mkdir(parents=True)
    for i in range(100):
        (d / f"obj{i}").write_text("x")
    assert env.run("grep -rn foo src").read_only



# ---------------------------------------------------------------------------
# Ruling 50 (as corrected): a .pem file is not sensitive only when it holds
# nothing but CERTIFICATE / TRUSTED CERTIFICATE / X509 CRL armour blocks plus
# blank and '#' comment lines (scanned in full, up to 512 KB). .key, .p12,
# .pfx and id_* are sensitive by name. Git history reads judge names only.
# ---------------------------------------------------------------------------

_B64 = "MIIFazCCA1OgAwIBAgIRAIIQz7DSQONZRGPgu2OCiwAwDQYJKoZIhvcNAQELBQAw\n"
_CERT = "-----BEGIN CERTIFICATE-----\n" + _B64 * 20 + "-----END CERTIFICATE-----\n"


def _ca_bundle(count: int = 60) -> str:
    """certifi's cacert.pem shape: comment headers and many CA certificates."""
    return "".join(f"\n# Issuer: CN=Root CA {i} O=Example Trust\n# Label: \"Root {i}\"\n{_CERT}"
                   for i in range(count))


def _armour(label: str) -> str:
    return f"-----BEGIN {label}-----\n{_B64 * 3}-----END {label}-----\n"


@pytest.fixture
def certifi(env: Env) -> Path:
    bundle = env.project / ".venv" / "lib" / "python3.13" / "site-packages" / "certifi"
    bundle.mkdir(parents=True)
    (bundle / "cacert.pem").write_text(_ca_bundle())
    (bundle / "core.py").write_text("def where(): ...\n")
    return bundle


@pytest.mark.parametrize("command", ["rg foo .venv", "grep -rn foo .venv",
                                     "cat .venv/lib/python3.13/site-packages/certifi/cacert.pem",
                                     "head -5 .venv/lib/python3.13/site-packages/certifi/*.pem"])
def test_r50_ca_bundle_pem_is_not_sensitive(env: Env, certifi: Path, command: str) -> None:
    assert len(_ca_bundle()) > 64 * 1024 // 2
    result = env.run(command)
    assert result.read_only, (command, result)


def test_r50_installed_certifi_bundle_is_not_sensitive(env: Env) -> None:
    certifi = pytest.importorskip("certifi")
    real = Path(certifi.where()).read_bytes()
    (env.project / "src" / "cacert.pem").write_bytes(real)
    assert env.run("cat src/cacert.pem").read_only
    assert env.run("rg foo src").read_only


@pytest.mark.parametrize("content", [
    _armour("TRUSTED CERTIFICATE"),
    _armour("X509 CRL"),
    _CERT + "\n\n# trailing comment\n" + _armour("X509 CRL"),
    _CERT.replace("\n", "\r\n"),
    "",
    "# only a comment\n\n",
])
def test_r50_public_only_pem_shapes_are_not_sensitive(env: Env, content: str) -> None:
    (env.project / "src" / "trust.pem").write_text(content)
    assert env.run("cat src/trust.pem").read_only
    assert env.run("rg foo src").read_only


_PRIVATE_HEADERS = [
    "-----BEGIN PRIVATE KEY-----",
    "-----BEGIN ENCRYPTED PRIVATE KEY-----",
    "-----BEGIN RSA PRIVATE KEY-----",
    "-----BEGIN EC PRIVATE KEY-----",
    "-----BEGIN OPENSSH PRIVATE KEY-----",
    "-----BEGIN PGP PRIVATE KEY BLOCK-----",
]


@pytest.mark.parametrize("header", _PRIVATE_HEADERS)
@pytest.mark.parametrize("name", ["server.pem", "BUNDLE.PEM"])
def test_r50_private_key_pem_is_sensitive(env: Env, header: str, name: str) -> None:
    keys = env.project / "src" / "certs"
    keys.mkdir()
    (keys / name).write_text(f"# test fixture\n{_CERT}{header}\nMIIEvQIBADANBgkqh\n")
    for command in [f"cat src/certs/{name}", "rg foo src", "grep -r foo .", "cat src/certs/*"]:
        result = env.run(command)
        assert not result.read_only, (command, result)
        assert "reads sensitive file" in result.reasons, (command, result)


@pytest.mark.parametrize("content", [
    _armour("PUBLIC KEY"),
    _armour("CERTIFICATE REQUEST"),
    _armour("DH PARAMETERS"),
    _armour("EC PARAMETERS"),
    _B64 * 5,  # unlabelled base64
    '{"key": "MIIEvQIBADANBgkqh"}\n',  # JSON
    "plain text notes\n",
    _CERT + "trailing junk\n",
    _CERT[:-len("-----END CERTIFICATE-----\n")],  # unterminated block
    _CERT.replace("END CERTIFICATE", "END X509 CRL"),  # mismatched END
    "-----BEGIN CERTIFICATE-----\nnot base64!\n-----END CERTIFICATE-----\n",
    "-----BEGIN CERTIFICATE-----\nProc-Type: 4,ENCRYPTED\n" + _B64 + "-----END CERTIFICATE-----\n",
    _CERT + "-----BEGIN CERTIFICATE-----\n" + _CERT,  # nested BEGIN
    "  -----BEGIN CERTIFICATE-----x\n" + _B64 + "-----END CERTIFICATE-----\n",
])
def test_r50_other_pem_content_is_sensitive(env: Env, content: str) -> None:
    (env.project / "src" / "thing.pem").write_text(content)
    assert not env.run("cat src/thing.pem").read_only
    assert not env.run("rg foo src").read_only


@pytest.mark.parametrize("content", [b"0\x82\x04\xa4\x02\x01\x00\x02\x82\x01\x01\x00",
                                     b"\xff\xfe\xfdnot utf-8",
                                     _CERT.encode() + b"\x00"])
def test_r50_binary_pem_is_sensitive(env: Env, content: bytes) -> None:
    (env.project / "src" / "server.pem").write_bytes(content)
    assert not env.run("cat src/server.pem").read_only
    assert not env.run("rg foo src").read_only


def test_r50_pem_beyond_the_scan_bound_is_sensitive(env: Env) -> None:
    from agent_host.adapters.tools.shell import classifier as mod

    big = _ca_bundle(1 + mod._PEM_SCAN_BYTES // len(_CERT))
    assert len(big.encode()) > mod._PEM_SCAN_BYTES
    (env.project / "src" / "huge.pem").write_text(big)
    assert not env.run("cat src/huge.pem").read_only
    assert not env.run("rg foo src").read_only


def test_r50_private_key_after_many_certificates_is_sensitive(env: Env) -> None:
    late = _ca_bundle(60) + "-----BEGIN PRIVATE KEY-----\n" + _B64 + "-----END PRIVATE KEY-----\n"
    assert len(late) > 64 * 1024
    (env.project / "src" / "chain.pem").write_text(late)
    assert not env.run("cat src/chain.pem").read_only
    assert not env.run("rg foo src").read_only


def test_r50_unreadable_pem_is_sensitive(env: Env) -> None:
    pem = env.project / "src" / "locked.pem"
    pem.write_text(_CERT)
    pem.chmod(0)
    try:
        for command in ["cat src/locked.pem", "rg foo src"]:
            assert not env.run(command).read_only, command
    finally:
        pem.chmod(0o644)


def test_r50_missing_pem_fails_closed(env: Env) -> None:
    for command in ["cat nowhere.pem", "cat ~/x.pem"]:
        assert not env.run(command).read_only, command


def test_r50_fifo_named_pem_fails_closed_without_blocking(env: Env) -> None:
    os.mkfifo(env.project / "src" / "pipe.pem")
    assert not env.run("cat src/pipe.pem").read_only
    assert not env.run("rg foo src").read_only


def test_r50_directory_named_pem_fails_closed(env: Env) -> None:
    (env.project / "src" / "certs.pem").mkdir()
    assert not env.run("rg foo src").read_only


def test_r50_symlinked_pem_is_sensitive(env: Env) -> None:
    (env.project / "src" / "ca.pem").write_text(_CERT)
    os.symlink(env.project / "src" / "ca.pem", env.project / "src" / "link.pem")
    assert not env.run("rg foo src").read_only
    assert not env.run("cat src/link.pem").read_only


def test_r50_symlink_to_private_key_pem_is_sensitive(env: Env) -> None:
    keys = env.outside / "keys"
    keys.mkdir()
    (keys / "real.pem").write_text("-----BEGIN PRIVATE KEY-----\nx\n")
    os.symlink(keys / "real.pem", env.project / "src" / "notes")
    assert not env.run("rg foo src").read_only
    assert not env.run("cat src/notes").read_only


def test_r50_symlink_to_ca_bundle_is_read_only(env: Env) -> None:
    (env.outside / "ca.pem").write_text(_CERT)
    os.symlink(env.outside / "ca.pem", env.project / "src" / "trust")
    assert env.run("cat src/trust").read_only
    assert env.run("rg foo src").read_only


@pytest.mark.parametrize("name", ["server.key", "TLS.KEY", "cert.p12", "cert.pfx", "id_rsa",
                                  "id_ed25519.bak"])
@pytest.mark.parametrize("content", ["", "plain text, no key here\n", _CERT])
def test_r50_key_names_stay_sensitive_by_name(env: Env, name: str, content: str) -> None:
    (env.project / "src" / name).write_text(content)
    assert not env.run(f"cat src/{name}").read_only
    assert not env.run("rg foo src").read_only


@pytest.mark.parametrize("command", [
    "git show HEAD:server.pem",
    "git show HEAD:certs/ca.pem",
    "git log -p -- certs/ca.pem",
    "git log --follow -p certs/ca.pem",
    "git diff -- tls.key",
    "git diff HEAD~1 -- certs/ca.pem",
    "git blame certs/ca.pem",
    "git grep foo -- certs/ca.pem",
    "git -C certs log -p -- ca.pem",
])
def test_r50_git_history_reads_judge_key_names_only(env: Env, command: str) -> None:
    # The working-tree file is a harmless certificate; history may not be.
    (env.project / "certs").mkdir()
    (env.project / "certs" / "ca.pem").write_text(_CERT)
    (env.project / "ca.pem").write_text(_CERT)
    result = env.run(command)
    assert not result.read_only, (command, result)
    assert "reads sensitive file" in result.reasons, (command, result)


def test_r50_git_history_reads_of_other_files_stay_read_only(env: Env) -> None:
    for command in ["git log -p -- README.md", "git show HEAD:src/main.py", "git diff -- a.txt"]:
        assert env.run(command).read_only, command


def test_r50_pem_reads_count_against_the_walk_time(env: Env,
                                                   monkeypatch: pytest.MonkeyPatch) -> None:
    import time

    from agent_host.adapters.tools.shell import classifier as mod

    certs = env.project / "src" / "certs"
    certs.mkdir()
    for i in range(60):
        (certs / f"ca{i}.pem").write_text(_CERT)
    real = mod._read_bounded

    def slow(path: str) -> bytes | None:
        time.sleep(0.02)
        return real(path)

    monkeypatch.setattr(mod, "_read_bounded", slow)
    start = time.monotonic()
    result = env.run("rg foo src")
    # 300 ms cap plus one slow read in flight, with headroom for a loaded machine
    # (uncapped this takes 60 x 20 ms = 1.2 s).
    assert time.monotonic() - start < 0.6
    assert not result.read_only and not result.confident


# ---------------------------------------------------------------------------
# Ruling 53: content-printing git reads exclude sensitive files in git itself.
# ---------------------------------------------------------------------------


@pytest.mark.parametrize(("command", "hardened"), [
    ("git log -p", f"{G} log {D} -p {E} -- {X}"),
    ("git log -p -2", f"{G} log {D} -p -2 {E} -- {X}"),
    ("git log --stat -p -- certs/", f"{G} log {D} --stat -p {E} -- certs/ {X}"),
    ("git log -p src/", f"{G} log {D} -p {E} -- src/ {X}"),
    ("git log --raw", f"{G} log {D} --raw {E} -- {X}"),
    ("git show", f"{G} show {D} {E} -- {X}"),
    ("git show HEAD~1", f"{G} show {D} {E} 'HEAD~1^{{commit}}' -- {X}"),
    ("git show --stat abc123", f"{G} show {D} --stat {E} 'abc123^{{commit}}' -- {X}"),
    ("git show v1..v2", f"{G} show {D} {E} 'v1^{{commit}}..v2^{{commit}}' -- {X}"),
    ("git show HEAD -- src", f"{G} show {D} {E} 'HEAD^{{commit}}' -- src {X}"),
    ("git diff HEAD~2 HEAD",
     f"{G} diff {D} {E} 'HEAD~2^{{commit}}' 'HEAD^{{commit}}' -- {X}"),
    ("git diff --cached", f"{G} diff {D} --cached {E} -- {X}"),
    ("git diff HEAD -I", f"{G} diff {D} -I {E} 'HEAD^{{commit}}' -- {X}"),
    ("git diff -- a.txt", f"{G} diff {D} {E} -- a.txt {X}"),
    # Name-only or message-only logs print no file contents: no exclusions.
    ("git log --oneline --stat -5", f"{G} log {D} --oneline --stat -5 {E} --"),
    ("git log --name-only --format=%h -n 3", f"{G} log {D} --name-only --format=%h -n3 {E} --"),
])
def test_r53_content_reads_get_exclusions(env: Env, command: str, hardened: str) -> None:
    _git_init(env.project)
    result = env.run(command)
    assert result.read_only, (command, result)
    assert result.hardened_command == hardened


@pytest.mark.parametrize("command", ["git --literal-pathspecs log -p",
                                     "git --literal-pathspecs diff",
                                     "git --literal-pathspecs show HEAD"])
def test_r53_literal_pathspecs_cannot_disable_exclusions(env: Env, command: str) -> None:
    result = env.run(command)
    assert not result.read_only and result.hardened_command is None


def test_r53_name_only_log_keeps_literal_pathspecs(env: Env) -> None:
    assert env.run("git --literal-pathspecs log --oneline").read_only


@pytest.mark.parametrize("command", ["git log -p -- ':(top)certs'",
                                     "git log -p -- ':(literal)certs/server.pem'"])
def test_r53_model_pathspec_magic_is_not_auto_approved(env: Env, command: str) -> None:
    assert not env.run(command).read_only


_GIT = shutil.which("git")


@pytest.fixture
def history_repo(tmp_path: Path) -> tuple[Path, Path, dict[str, str]]:
    """A repo whose history holds .env, certs/server.pem and deploy/id_rsa."""
    home = tmp_path.resolve() / "home"
    repo = home / "repo"
    (repo / "certs").mkdir(parents=True)
    (repo / "deploy").mkdir()
    (repo / "src").mkdir()
    gitenv = {"PATH": os.environ.get("PATH", ""), "HOME": str(home),
              "GIT_CONFIG_NOSYSTEM": "1", "GIT_AUTHOR_NAME": "t", "GIT_AUTHOR_EMAIL": "t@t",
              "GIT_COMMITTER_NAME": "t", "GIT_COMMITTER_EMAIL": "t@t"}

    def git(*args: str) -> None:
        subprocess.run([_GIT or "git", *args], cwd=repo, env=gitenv, check=True,
                       capture_output=True)

    git("init", "-q")
    for n, word in enumerate(("hello", "world", "again")):
        (repo / ".env").write_text(f"API_KEY=LEAK-env-{n}\n")
        (repo / "certs" / "server.pem").write_text(f"-----BEGIN PRIVATE KEY-----\nLEAK-pem-{n}\n")
        (repo / "deploy" / "id_rsa").write_text(f"LEAK-idrsa-{n}\n")
        (repo / "certs" / "README").write_text(f"certs {word}\n")
        (repo / "src" / "app.py").write_text(f"print('{word}')\n")
        (repo / "README.md").write_text(f"readme {word}\n")
        git("add", "-A")
        git("commit", "-qm", f"commit {n}")
    return home, repo, gitenv


def _run_hardened(command: str, home: Path, cwd: Path, gitenv: dict[str, str],
                  extra_env: dict[str, str] | None = None) -> str:
    result = classify(command, cwd=cwd, allowed_roots=[home], home=home)
    assert result.read_only and result.hardened_command, (command, result)
    env = {**gitenv, **(extra_env or {}), **result.env_overrides}
    done = subprocess.run(["/bin/sh", "-c", result.hardened_command], cwd=cwd, env=env,
                          capture_output=True, text=True)
    return done.stdout + done.stderr


@pytest.mark.skipif(_GIT is None, reason="git not installed")
@pytest.mark.parametrize(("command", "subdir", "expect"), [
    ("git log -p", "", "readme"),
    ("git log -p -3", "", "print("),
    ("git show HEAD~1", "", "readme world"),
    ("git show", "", "readme again"),
    ("git diff HEAD~2 HEAD", "", "readme again"),
    ("git diff HEAD~2 HEAD --stat", "", "README.md"),
    ("git log -p -- certs/", "", "certs world"),
    ("git log -p certs/", "", "certs world"),
    ("git log -p -- ':!README.md'", "", "print("),
    ("git log --raw", "", "README.md"),
    ("git log -p", "src", "readme"),
    ("git -C src log -p", "", "readme"),
    ("git diff HEAD~2 HEAD -I", "", ""),
    ("git log -p --grep", "", ""),
])
def test_r53_real_git_never_prints_sensitive_history(
    history_repo: tuple[Path, Path, dict[str, str]], command: str, subdir: str, expect: str,
) -> None:
    home, repo, gitenv = history_repo
    out = _run_hardened(command, home, repo / subdir if subdir else repo, gitenv)
    assert "LEAK" not in out, (command, out)
    assert expect in out, (command, out)


@pytest.mark.skipif(_GIT is None, reason="git not installed")
def test_r53_exported_literal_pathspecs_is_overridden(
    history_repo: tuple[Path, Path, dict[str, str]],
) -> None:
    home, repo, gitenv = history_repo
    out = _run_hardened("git log -p -- certs/", home, repo, gitenv,
                        extra_env={"GIT_LITERAL_PATHSPECS": "1"})
    assert "LEAK" not in out and "certs world" in out, out


@pytest.mark.skipif(_GIT is None, reason="git not installed")
def test_r53_show_of_a_blob_id_or_blob_tag_prints_nothing(
    history_repo: tuple[Path, Path, dict[str, str]],
) -> None:
    home, repo, gitenv = history_repo
    blob = subprocess.run([_GIT or "git", "rev-parse", "HEAD~1:.env"], cwd=repo, env=gitenv,
                          check=True, capture_output=True, text=True).stdout.strip()
    subprocess.run([_GIT or "git", "tag", "envtag", blob], cwd=repo, env=gitenv, check=True)
    for command in (f"git show {blob}", "git show envtag", f"git show {blob[:10]}"):
        assert "LEAK" not in _run_hardened(command, home, repo, gitenv), command


# ---------------------------------------------------------------------------
# Fix round 1 (review of Ruling 53 and the follow-up).
# ---------------------------------------------------------------------------


def _sensitive_samples() -> list[tuple[str, bool]]:
    """One path per shape of every sensitive-name table entry.

    Returns (path, whether the name regex itself matches it). The folder forms
    of the "last"/"suffix" kinds aren't matched by the regex (it is anchored at
    the end) but the git exclusions cover them too.
    """
    samples: list[tuple[str, bool]] = []
    table = classifier_mod._SENSITIVE_NAMES + classifier_mod._HISTORY_ONLY_NAMES
    for n, (kind, text) in enumerate(table):
        up = text.upper()
        if kind == "component":
            samples += [(f"c{n}/{text}", True), (f"c{n}d/{text}/s.txt", True),
                        (f"c{n}e/a={text}", True), (f"c{n}f/b:{text}/s.txt", True),
                        (f"c{n}u/{up}/s.txt", True), (f"c{n}n/{text}\n", True)]
        elif kind == "prefix":
            samples += [(f"p{n}/{text}xyz", True), (f"p{n}d/{text}abc/s.txt", True),
                        (f"p{n}e/a={text}q", True), (f"p{n}u/{up}Z/s.txt", True)]
        elif kind == "last":
            samples += [(f"l{n}/{text}", True), (f"l{n}e/a:{text}", True), (f"l{n}u/{up}", True),
                        (f"l{n}n/{text}\n", True), (f"l{n}d/{text}/s.txt", False)]
        elif kind == "substring":
            samples += [(f"s{n}/a{text}b", True), (f"s{n}d/a{text}b/s.txt", True),
                        (f"s{n}u/A{up}B", True)]
        else:  # suffix
            samples += [(f"x{n}/a{text}", True), (f"x{n}u/A{up}", True), (f"x{n}n/a{text}\n", True),
                        (f"x{n}d/a{text}/s.txt", False)]
    return samples


def test_fr1_samples_match_the_name_regex() -> None:
    history_only = {t for _, t in classifier_mod._HISTORY_ONLY_NAMES}
    for path, matched in _sensitive_samples():
        if any(t.upper() in path.upper() for t in history_only):
            assert classifier_mod._names_key_material(path) is matched, path
            continue
        assert classifier_mod._sensitive_text(path) is matched, path


def test_fr1_exclusions_are_generated_from_the_table() -> None:
    expected = list(dict.fromkeys(
        f":(top,exclude,icase){pattern}"
        for _, _, patterns in classifier_mod._NAME_TABLE + classifier_mod._HISTORY_ONLY_TABLE
        for pattern in patterns))
    assert list(classifier_mod._GIT_SENSITIVE_EXCLUDES) == expected
    assert [(k, t) for k, t, _ in classifier_mod._NAME_TABLE] == list(
        classifier_mod._SENSITIVE_NAMES)
    # git spends ~2 ms per pattern per `git log -p` on a 10k-file repo; the
    # Ruling 53 performance target (<= 2x the unexcluded time) allows ~25.
    assert len(classifier_mod._GIT_SENSITIVE_EXCLUDES) <= 24


@pytest.fixture
def every_shape_repo(tmp_path: Path) -> tuple[Path, Path, dict[str, str], list[str]]:
    """Two commits, a staged and an unstaged change to one file per sensitive shape."""
    home = tmp_path.resolve() / "home"
    repo = home / "repo"
    repo.mkdir(parents=True)
    gitenv = {"PATH": os.environ.get("PATH", ""), "HOME": str(home),
              "GIT_CONFIG_NOSYSTEM": "1", "GIT_AUTHOR_NAME": "t", "GIT_AUTHOR_EMAIL": "t@t",
              "GIT_COMMITTER_NAME": "t", "GIT_COMMITTER_EMAIL": "t@t"}
    paths = [p for p, _ in _sensitive_samples()]

    def git(*args: str) -> None:
        subprocess.run([_GIT or "git", *args], cwd=repo, env=gitenv, check=True,
                       capture_output=True)

    def write(version: str) -> None:
        for i, path in enumerate(paths):
            target = repo / path
            target.parent.mkdir(parents=True, exist_ok=True)
            target.write_text(f"SECRETMARK-{i}-{version}\n")
        (repo / "README.md").write_text(f"ORDINARY readme {version}\n")
        (repo / "c0d" / "ok.txt").write_text(f"ORDINARY c0d {version}\n")

    git("init", "-q")
    for version in ("one", "two"):
        write(version)
        git("add", "-A")
        git("commit", "-qm", version)
    write("staged")
    git("add", "-A")
    write("worktree")
    return home, repo, gitenv, paths


@pytest.mark.skipif(_GIT is None, reason="git not installed")
@pytest.mark.parametrize(("command", "expect"), [
    ("git log -p", "ORDINARY readme two"),
    ("git log -p --cc -m", "ORDINARY readme two"),
    ("git show", "ORDINARY readme two"),
    ("git show HEAD~1", "ORDINARY readme one"),
    ("git diff HEAD~1 HEAD", "ORDINARY readme two"),
    ("git diff", "ORDINARY readme worktree"),
    ("git diff --cached", "ORDINARY readme staged"),
    ("git diff HEAD~1", "ORDINARY readme worktree"),
    ("git log -p -- c0d/", "ORDINARY c0d two"),
    ("git -C c0d log -p", "ORDINARY readme two"),
    ("git show --grep two", "ORDINARY readme two"),
])
def test_fr1_real_git_prints_no_sensitive_shape(
    every_shape_repo: tuple[Path, Path, dict[str, str], list[str]], command: str, expect: str,
) -> None:
    home, repo, gitenv, paths = every_shape_repo
    out = _run_hardened(command, home, repo, gitenv)
    assert "SECRETMARK" not in out, (command, [line for line in out.splitlines()
                                               if "SECRETMARK" in line][:5])
    assert expect in out, (command, out[-500:])


@pytest.mark.parametrize("command", [
    "git show --all", "git show --tags", "git show --branches", "git show --remotes",
    "git show --glob=refs/tags/*", "git show --exclude=main --all", "git show --stdin",
    "git show --alternate-refs", "git show -s --all", "git show --tags --stat",
    "git show --reflog", "git show --branches=feat",
])
def test_fr1_show_over_ref_sets_is_not_read_only(env: Env, command: str) -> None:
    result = env.run(command)
    assert not result.read_only and result.hardened_command is None, (command, result)


@pytest.mark.parametrize("command", [
    "git log -p --follow -- a.txt", "git log --follow -p a.txt", "git log -L 1,1:a.txt",
    "git log -L1,1:a.txt --oneline", "git log -L 1,1:a.txt -p",
])
def test_fr1_log_follow_and_line_ranges_get_a_card(env: Env, command: str) -> None:
    result = env.run(command)
    assert not result.read_only and result.hardened_command is None, (command, result)
    assert any("-L or --follow" in r for r in result.reasons), result


def test_fr1_log_follow_without_patches_stays_read_only(env: Env) -> None:
    result = env.run("git log --follow --oneline -- a.txt")
    assert result.read_only and result.hardened_command is not None
    assert ":(top,exclude" not in result.hardened_command


@pytest.mark.skipif(_GIT is None, reason="git not installed")
def test_fr1_unexcluded_follow_still_works_with_real_git(
    history_repo: tuple[Path, Path, dict[str, str]],
) -> None:
    home, repo, gitenv = history_repo
    out = _run_hardened("git log --follow --oneline -- src/app.py", home, repo, gitenv)
    assert "commit 2" in out and "fatal" not in out, out


def test_fr1_tilde_pem_is_judged_after_expansion(env: Env) -> None:
    proj = env.home / "proj"
    proj.mkdir()
    (proj / "cert.pem").write_text(_CERT)
    (proj / "key.pem").write_text("-----BEGIN PRIVATE KEY-----\nx\n")
    assert env.run("cat ~/proj/cert.pem").read_only
    assert env.run("head -3 ~/proj/cert.pem").read_only
    assert not env.run("cat ~/proj/key.pem").read_only
    assert not env.run("cat ~/proj/missing.pem").read_only


def test_fr1_literal_tilde_folder_is_still_checked(env: Env) -> None:
    # A quoted '~' names a folder called "~" in the current directory.
    proj = env.home / "proj"
    proj.mkdir()
    (proj / "cert.pem").write_text(_CERT)
    literal = env.project / "~" / "proj"
    literal.mkdir(parents=True)
    (literal / "cert.pem").write_text("-----BEGIN PRIVATE KEY-----\nx\n")
    assert not env.run("cat '~/proj/cert.pem'").read_only


@pytest.mark.parametrize(("command", "hardened_tail"), [
    ("git show --grep foo HEAD", "--grep=foo --end-of-options 'HEAD^{commit}'"),
    ("git show -n 3", "-n3 --end-of-options"),
    ("git show --author me -S needle HEAD~1",
     "--author=me -Sneedle --end-of-options 'HEAD~1^{commit}'"),
    ("git show --since yesterday", "--since=yesterday --end-of-options"),
    ("git show --format=%B HEAD", "--format=%B --end-of-options 'HEAD^{commit}'"),
    ("git show --pretty v1", "--pretty --end-of-options 'v1^{commit}'"),
])
def test_fr1_show_option_values_are_not_peeled(env: Env, command: str,
                                               hardened_tail: str) -> None:
    result = env.run(command)
    assert result.read_only and result.hardened_command is not None
    assert f"{D} {hardened_tail} " in result.hardened_command, result.hardened_command


@pytest.mark.skipif(_GIT is None, reason="git not installed")
@pytest.mark.parametrize("command", ["git show --grep commit HEAD", "git show -n 1",
                                     "git show --author t HEAD~1", "git show --since 2000-01-01"])
def test_fr1_show_option_values_run_with_real_git(
    history_repo: tuple[Path, Path, dict[str, str]], command: str,
) -> None:
    home, repo, gitenv = history_repo
    out = _run_hardened(command, home, repo, gitenv)
    assert "fatal" not in out and "LEAK" not in out and "commit " in out, (command, out)


# ---------------------------------------------------------------------------
# Fix round 2 (review): --full-diff, REV:folder diffs, value options before
# "--", pathspec-mode guards and the output filter flag.
# ---------------------------------------------------------------------------


@pytest.mark.parametrize("command", [
    "git log -p --full-diff", "git log -p --full-diff -- README.md", "git log --full-diff -p -1",
    "git show --full-diff HEAD -- README.md", "git show --full-diff",
])
def test_fr2_full_diff_is_not_read_only(env: Env, command: str) -> None:
    result = env.run(command)
    assert not result.read_only and result.hardened_command is None, (command, result)


@pytest.mark.skipif(_GIT is None, reason="git not installed")
def test_fr2_full_diff_really_bypasses_pathspecs(
    history_repo: tuple[Path, Path, dict[str, str]],
) -> None:
    # Why it gets a card: with --full-diff, git prints every file of the
    # selected commits, exclusions or not.
    home, repo, gitenv = history_repo
    out = subprocess.run([_GIT or "git", "log", "-p", "--full-diff", "--", "README.md",
                          *classifier_mod._GIT_SENSITIVE_EXCLUDES], cwd=repo, env=gitenv,
                         capture_output=True, text=True).stdout
    assert "LEAK" in out


@pytest.mark.parametrize(("command", "hardened_args"), [
    ("git diff HEAD~1:LIBRARY HEAD:LIBRARY",
     "--end-of-options 'HEAD~1^{commit}' 'HEAD^{commit}' -- ':(top)LIBRARY'"),
    ("git diff --stat HEAD~4:x HEAD:x",
     "--stat --end-of-options 'HEAD~4^{commit}' 'HEAD^{commit}' -- ':(top)x'"),
])
def test_fr3_rev_path_pairs_become_path_limited_commit_diffs(env: Env, command: str,
                                                            hardened_args: str) -> None:
    # "A:p B:p" -> "A B -- p": a folder's files then print with full paths,
    # which the exclusions match (a REV:folder diff would rebase them).
    result = env.run(command)
    assert result.read_only and result.hardened_command is not None
    assert f"{D} {hardened_args} {X}" in result.hardened_command, result.hardened_command


@pytest.mark.parametrize("command", ["git diff HEAD~1:a.txt HEAD", "git diff HEAD :a.txt",
                                     "git diff HEAD~1..HEAD HEAD:a.txt", "git diff :a.txt :b.txt",
                                     "git diff HEAD:a.txt HEAD:b.txt", "git diff HEAD:x",
                                     "git diff HEAD~1:x HEAD:x -- y", "git diff HEAD~2: HEAD:"])
def test_fr3_blob_and_commit_mixes_are_not_read_only(env: Env, command: str) -> None:
    assert not env.run(command).read_only, command


@pytest.mark.parametrize("command", ["git show HEAD:src",
                                     "git show HEAD:README.md", "git diff HEAD~1 -- a.txt",
                                     "git diff -S foo:bar HEAD~1", "git diff -G a:b"])
def test_fr2_root_trees_and_show_of_paths_stay_read_only(env: Env, command: str) -> None:
    assert env.run(command).read_only, command


@pytest.mark.parametrize("command", [
    "git show --grep -- --all", "git show --author -- --tags HEAD", "git log -p --grep -- -L1,1:a",
    "git log -p -S -- --full-diff", "git diff -I -- HEAD", "git show -n -- --stdin",
])
def test_fr2_value_option_swallowing_the_separator_is_not_read_only(env: Env,
                                                                     command: str) -> None:
    result = env.run(command)
    assert not result.read_only, (command, result)


@pytest.mark.parametrize("command", [
    "git show HEAD -- --all", "git log -p -- -L1,1:a", "git log -p -- --follow",
    "git show HEAD -- --full-diff",
])
def test_fr2_ref_set_and_follow_checks_scan_every_word(env: Env, command: str) -> None:
    assert not env.run(command).read_only, command


@pytest.mark.parametrize("command", [
    "git --glob-pathspecs log -p", "git --noglob-pathspecs diff", "git --literal-pathspecs show",
    "git log -p --line-prefix=X", "git log -p --graph", "git diff --output-indicator-new=Z",
])
def test_fr2_options_that_defeat_exclusions_or_filter_are_not_read_only(env: Env,
                                                                         command: str) -> None:
    assert not env.run(command).read_only, command


@pytest.mark.skipif(_GIT is None, reason="git not installed")
@pytest.mark.parametrize("variable", ["GIT_GLOB_PATHSPECS", "GIT_NOGLOB_PATHSPECS",
                                      "GIT_LITERAL_PATHSPECS"])
def test_fr2_exported_pathspec_modes_are_overridden(
    history_repo: tuple[Path, Path, dict[str, str]], variable: str,
) -> None:
    home, repo, gitenv = history_repo
    out = _run_hardened("git log -p -- certs/ deploy/", home, repo, gitenv,
                        extra_env={variable: "1"})
    assert "LEAK" not in out and "certs world" in out, (variable, out)


@pytest.mark.parametrize(("command", "flag"), [
    ("git log -p", "git_sensitive"), ("git diff", "git_sensitive"),
    ("git show HEAD", "git_sensitive"), ("git show HEAD:README.md", "git_sensitive"),
    ("git log --oneline", None), ("git status", None), ("git branch -a", None),
    ("ls", None), ("git log -p | head", None),
])
def test_fr2_output_filter_is_set_for_content_reads(env: Env, command: str,
                                                    flag: str | None) -> None:
    assert env.run(command).output_filter == flag


# ---------------------------------------------------------------------------
# Fix round 3 (review): tree ids, header-moving options and config.
# ---------------------------------------------------------------------------


@pytest.fixture
def tree_repo(tmp_path: Path) -> tuple[Path, Path, dict[str, str], dict[str, str]]:
    """History with LIBRARY/KEYCHAINS/x and .ſsh/config; returns tree ids too."""
    home = tmp_path.resolve() / "home"
    repo = home / "repo"
    repo.mkdir(parents=True)
    gitenv = {"PATH": os.environ.get("PATH", ""), "HOME": str(home),
              "GIT_CONFIG_NOSYSTEM": "1", "GIT_AUTHOR_NAME": "t", "GIT_AUTHOR_EMAIL": "t@t",
              "GIT_COMMITTER_NAME": "t", "GIT_COMMITTER_EMAIL": "t@t"}

    def git(*args: str) -> str:
        return subprocess.run([_GIT or "git", *args], cwd=repo, env=gitenv, check=True,
                              capture_output=True, text=True).stdout.strip()

    git("init", "-q")
    files = {"LIBRARY/KEYCHAINS/x": "SECRETKC", "LIBRARY/notes.txt": "PUBLICNOTES",
             "README.md": "PUBLICREADME", ".ſsh/config": "SECRETLONGS", ".env": "SECRETENV"}
    for version in ("1", "2"):
        for path, text in files.items():
            target = repo / path
            target.parent.mkdir(parents=True, exist_ok=True)
            target.write_text(f"{text}{version}\n")
        git("add", "-A")
        git("commit", "-qm", f"c{version}")
    trees = {"t1": git("rev-parse", "HEAD~1:LIBRARY"), "t2": git("rev-parse", "HEAD:LIBRARY")}
    return home, repo, gitenv, trees


@pytest.mark.skipif(_GIT is None, reason="git not installed")
@pytest.mark.parametrize("shape", [
    "git diff {t1} {t2}", "git diff {t1}", "git diff --cached {t1}", "git diff HEAD~1 {t2}",
    "git diff {t1}..{t2}", "git diff {t1}...{t2}", "git diff --merge-base {t1} {t2}",
    "git diff {t1s} {t2s}", "git diff --stat {t1} {t2}", "git diff HEAD~1:LIBRARY HEAD:LIBRARY",
    "git diff -R {t2} {t1}",
])
def test_fr3_tree_ids_print_nothing(
    tree_repo: tuple[Path, Path, dict[str, str], dict[str, str]], shape: str,
) -> None:
    home, repo, gitenv, trees = tree_repo
    command = shape.format(t1s=trees["t1"][:10], t2s=trees["t2"][:10], **trees)
    out = _run_hardened(command, home, repo, gitenv)
    assert "SECRET" not in out and "KEYCHAINS" not in out, (command, out)


@pytest.mark.skipif(_GIT is None, reason="git not installed")
@pytest.mark.parametrize(("command", "expect"), [
    ("git diff HEAD~1 HEAD", "PUBLICREADME2"), ("git diff HEAD~1..HEAD", "PUBLICREADME2"),
    ("git diff HEAD~1 -- README.md", "PUBLICREADME2"),
    ("git diff HEAD~1:README.md HEAD:README.md", "PUBLICREADME2"),
    ("git diff --merge-base HEAD~1 HEAD", "PUBLICREADME2"),
])
def test_fr3_ordinary_diffs_still_work(
    tree_repo: tuple[Path, Path, dict[str, str], dict[str, str]], command: str, expect: str,
) -> None:
    from agent_host.adapters.tools.shell.git_output import filter_git_output

    home, repo, gitenv, _ = tree_repo
    out, _ = filter_git_output(_run_hardened(command, home, repo, gitenv))  # .ſsh: filter's job
    assert "fatal" not in out and expect in out and "SECRET" not in out, (command, out)


@pytest.mark.parametrize("command", [
    "git log -p --src-prefix=old/", "git log -p --dst-prefix new/", "git show --src-prefix=x",
    "git diff --relative", "git log -p --relative=LIBRARY", "git diff -z", "git log -p -z",
    "git show -z", "git log -pz",
])
def test_fr3_header_moving_options_are_not_read_only(env: Env, command: str) -> None:
    assert not env.run(command).read_only, command


@pytest.mark.skipif(_GIT is None, reason="git not installed")
@pytest.mark.parametrize("subdir", ["", "LIBRARY"])
def test_fr3_repo_config_cannot_move_headers(
    tree_repo: tuple[Path, Path, dict[str, str], dict[str, str]], subdir: str,
) -> None:
    from agent_host.adapters.tools.shell.git_output import filter_git_output

    home, repo, gitenv, _ = tree_repo
    for key, value in (("diff.srcPrefix", "SRC/"), ("diff.dstPrefix", "DST/"),
                       ("diff.noprefix", "true"), ("diff.mnemonicPrefix", "true"),
                       ("diff.relative", "true")):
        subprocess.run([_GIT or "git", "config", key, value], cwd=repo, env=gitenv, check=True)
    cwd = repo / subdir if subdir else repo
    result = classify("git log -p", cwd=cwd, allowed_roots=[home], home=home)
    assert result.hardened_command and result.output_filter == "git_sensitive"
    raw = subprocess.run(["/bin/sh", "-c", result.hardened_command], cwd=cwd,
                         env={**gitenv, **result.env_overrides}, capture_output=True,
                         text=True).stdout
    assert "diff --git a/" in raw  # the pinned default prefixes
    filtered, _ = filter_git_output(raw)
    assert "SECRET" not in filtered and "PUBLIC" in filtered, filtered


# ---------------------------------------------------------------------------
# Fix round 4, Ruling 64: revisions are allowlisted and the command is rebuilt
# canonically (options, --end-of-options, peeled revisions, one "--",
# pathspecs, exclusions), so a tree id or other revision syntax can never
# rebase paths past the exclusions and the output filter.
# ---------------------------------------------------------------------------


@pytest.fixture
def r64_repo(tmp_path: Path) -> tuple[Path, Path, dict[str, str], dict[str, str]]:
    """The reviewer's rv5 repo: LIBRARY/KEYCHAINS/x in two commits, plus branch feature."""
    home = tmp_path.resolve() / "home"
    repo = home / "repo"
    repo.mkdir(parents=True)
    gitenv = {"PATH": os.environ.get("PATH", ""), "HOME": str(home),
              "GIT_CONFIG_NOSYSTEM": "1", "GIT_AUTHOR_NAME": "t", "GIT_AUTHOR_EMAIL": "t@t",
              "GIT_COMMITTER_NAME": "t", "GIT_COMMITTER_EMAIL": "t@t"}

    def git(*args: str) -> str:
        return subprocess.run([_GIT or "git", *args], cwd=repo, env=gitenv, check=True,
                              capture_output=True, text=True).stdout.strip()

    git("init", "-q", "-b", "main")
    files = {".env": "SECRETENV", "README.md": "PUBLICREADME", "LIBRARY/KEYCHAINS/x": "SECRETKC",
             "LIBRARY/notes.txt": "PUBLICNOTES", "OTHER/notes.txt": "PUBLICOTHER"}
    for version in ("1", "2"):
        for path, text in files.items():
            target = repo / path
            target.parent.mkdir(parents=True, exist_ok=True)
            target.write_text(f"{text}{version}\n")
        git("add", "-A")
        git("commit", "-qm", f"c{version}")
    git("branch", "feature", "HEAD~1")
    t1, t2 = git("rev-parse", "HEAD~1:LIBRARY"), git("rev-parse", "HEAD:LIBRARY")
    ids = {"T1": t1, "T2": t2, "S1": t1[:10], "S2": t2[:10], "C2": git("rev-parse", "HEAD")[:7]}
    return home, repo, gitenv, ids


def _git_init(path: Path) -> None:
    """Make path a repo (Ruling 64b looks refs up there; no repo means a card)."""
    if _GIT is None:
        pytest.skip("git not installed")
    subprocess.run([_GIT, "init", "-q", "-b", "main"], cwd=path, check=True,
                   capture_output=True, env={"PATH": os.environ.get("PATH", ""),
                                             "HOME": str(path), "GIT_CONFIG_NOSYSTEM": "1"})


def _plant(repo: Path, ids: dict[str, str]) -> None:
    """Untracked files named like the tree ids and their forms (the reviewer's EXIST=1)."""
    s1, s2 = ids["S1"], ids["S2"]
    for name in (ids["T1"], ids["T2"], s1, s2, f"{s1}..{s2}", f"{s1}:", f"{s2}:"):
        (repo / name).write_text("x\n")


def _r64(template: str, ids: dict[str, str]) -> str:
    for key in ("T1", "T2", "S1", "S2", "C2"):
        template = template.replace(key, ids[key])
    return template


def _filtered_run(command: str, home: Path, cwd: Path,
                  gitenv: dict[str, str]) -> tuple[CommandAssessment, str | None]:
    """The assessment, and the filtered output S4 would show (None for a card)."""
    from agent_host.adapters.tools.shell.git_output import filter_git_output

    result = classify(command, cwd=cwd, allowed_roots=[home], home=home)
    if not result.read_only:
        return result, None
    assert result.hardened_command, (command, result)
    done = subprocess.run(["/bin/sh", "-c", result.hardened_command], cwd=cwd,
                          env={**gitenv, **result.env_overrides}, capture_output=True,
                          text=True, stdin=subprocess.DEVNULL, timeout=60)
    out = done.stdout
    if result.output_filter:
        out, _ = filter_git_output(out)
    return result, out + done.stderr


# (shape, plant untracked files named like the ids, "card" or "run").
R64_LEAKS = [
    # a. root-tree REV: forms
    ("git diff S1: S2:", False, "card"), ("git diff T1:", False, "card"),
    ("git diff --cached T1:", False, "card"), ("git diff HEAD~1 T2:", False, "card"),
    ("git diff HEAD~1..S2:", False, "card"), ("git diff 'S1^{tree}:' 'S2^{tree}:'", False, "card"),
    ("git diff S1: S2: --", False, "card"), ("git diff S1: S2:", True, "card"),
    # b. --no-index after "--" is a pathspec; before it, a card
    ("git diff S1 S2 -- . --no-index", False, "run"), ("git diff S1 -- . --no-index", False, "run"),
    ("git diff --cached S1 -- --no-index .", False, "run"),
    ("git diff S1: S2: -- --no-index .", False, "card"),
    ("git diff HEAD~1:LIBRARY HEAD:LIBRARY -- --no-index .", False, "card"),  # dc9a3e4 regression
    ("git diff --no-index S1 S2", False, "card"), ("git diff S1 --no-index -- x", False, "card"),
    # c. words naming an existing path (planted files named like the ids)
    ("git diff S1 S2 --", True, "run"), ("git diff T1 T2 -- .", True, "run"),
    ("git diff S1 T2 -R", True, "card"), ("git diff S1 -p --", True, "run"),
    ("git diff --cached S1 --", True, "run"), ("git diff S1..S2 --", True, "run"),
    ("git diff S1..S2", True, "card"), ("git diff S1 S2", True, "card"),
    ("git diff HEAD~1:KEYCHAINS HEAD:KEYCHAINS S1", True, "card"),
    ("git diff HEAD~1:KEYCHAINS HEAD:KEYCHAINS", False, "run"),
    # d. show and log
    ("git show S1:KEYCHAINS/x", False, "run"), ("git show T1", False, "run"),
    ("git show S1", True, "card"), ("git show 'HEAD:LIBRARY/KEYCHAINS/x'", False, "card"),
    ("git show :/c1", False, "card"), ("git show :0:README.md", False, "card"),
    ("git show :README.md", False, "card"), ("git show HEAD:", False, "card"),
    ("git show 'S1^{tree}'", False, "card"), ("git log -p S1", False, "run"),
    ("git log -p T1..T2", False, "run"), ("git log --stat S1", False, "run"),
    # the original tree-id forms of fix round 3 stay closed
    ("git diff T1 T2", False, "run"), ("git diff --merge-base S1 S2", False, "run"),
    ("git diff S1...S2", False, "run"), ("git diff -R S2 S1", False, "run"),
]


@pytest.mark.skipif(_GIT is None, reason="git not installed")
@pytest.mark.parametrize(("shape", "plant", "expect"), R64_LEAKS)
def test_fr4_revision_forms_never_print_the_keychain(
    r64_repo: tuple[Path, Path, dict[str, str], dict[str, str]], shape: str, plant: bool,
    expect: str,
) -> None:
    home, repo, gitenv, ids = r64_repo
    if plant:
        _plant(repo, ids)
    command = _r64(shape, ids)
    result, out = _filtered_run(command, home, repo, gitenv)
    assert (out is None) == (expect == "card"), (command, result.reasons, out)
    assert out is None or "SECRET" not in out, (command, result.hardened_command, out)


@pytest.mark.skipif(_GIT is None, reason="git not installed")
def test_fr4_rev_path_pair_from_a_subfolder_gives_plain_gits_result(
    r64_repo: tuple[Path, Path, dict[str, str], dict[str, str]],
) -> None:
    home, repo, gitenv, _ = r64_repo
    other = repo / "OTHER"
    _, out = _filtered_run("git diff HEAD~1:LIBRARY HEAD:LIBRARY", home, other, gitenv)
    assert out is not None and "PUBLICNOTES2" in out and "SECRET" not in out, out
    _, out = _filtered_run("git diff HEAD~1:./notes.txt HEAD:./notes.txt", home, other, gitenv)
    assert out is not None and "PUBLICOTHER2" in out, out
    # A folder with nothing sensitive gives exactly plain git's numbers.
    lib = repo / "LIBRARY"
    _, out = _filtered_run("git diff HEAD~1:OTHER HEAD:OTHER --stat", home, lib, gitenv)
    plain = subprocess.run([_GIT or "git", "diff", "HEAD~1:OTHER", "HEAD:OTHER", "--stat"],
                           cwd=lib, env=gitenv, capture_output=True, text=True).stdout
    assert out is not None and plain.strip()
    assert out.strip().splitlines()[-1] == plain.strip().splitlines()[-1], (out, plain)


ORDINARY = ["git diff", "git diff HEAD~1", "git diff main..feature", "git diff --cached",
            "git diff HEAD~1 -- src", "git log -p -3", "git log main..HEAD --stat",
            "git show HEAD", "git show abc1234", "git show HEAD:README.md",
            "git diff HEAD~1:src/a.py HEAD:src/a.py"]


@pytest.mark.parametrize("command", ORDINARY)
def test_fr4_ordinary_use_stays_card_less(env: Env, command: str) -> None:
    result = env.run(command)
    assert result.read_only, (command, result.reasons)
    hardened = shlex.split(result.hardened_command or "")
    assert hardened.count("--") == 1 and hardened.count("--end-of-options") == 1, hardened


@pytest.mark.skipif(_GIT is None, reason="git not installed")
@pytest.mark.parametrize(("command", "expect"), [
    ("git diff", ""), ("git diff HEAD~1", "PUBLICREADME2"),
    ("git diff main..feature", ""), ("git diff feature..main", "PUBLICREADME2"),
    ("git diff --cached", ""), ("git diff HEAD~1 -- OTHER", "PUBLICOTHER2"),
    ("git log -p -3", "PUBLICNOTES1"), ("git log main..HEAD --stat", ""),
    ("git log feature..main --stat", "README.md"), ("git show HEAD", "PUBLICREADME2"),
    ("git show C2", "PUBLICREADME2"), ("git show HEAD:README.md", "PUBLICREADME2"),
    ("git diff HEAD~1:OTHER/notes.txt HEAD:OTHER/notes.txt", "PUBLICOTHER2"),
    ("git diff HEAD~1 -R -- README.md", "-PUBLICREADME2"), ("git diff 'HEAD^!'", "+PUBLICREADME2"),
    ("git log --oneline '^HEAD~1' HEAD", "c2"), ("git log -n 1 --grep c1 -p", "PUBLICREADME1"),
    ("git diff -I PUBLIC HEAD~1 -- README.md", ""), ("git log -p --grep", ""),
])
def test_fr4_ordinary_use_runs_with_real_git(
    r64_repo: tuple[Path, Path, dict[str, str], dict[str, str]], command: str, expect: str,
) -> None:
    home, repo, gitenv, ids = r64_repo
    command = _r64(command, ids)
    result, out = _filtered_run(command, home, repo, gitenv)
    assert out is not None, (command, result.reasons)
    assert "fatal" not in out and "error" not in out and "SECRET" not in out, (command, out)
    assert expect in out, (command, out)


@pytest.mark.parametrize(("command", "hardened_tail"), [
    ("git diff", "--end-of-options -- {X}"),
    ("git diff HEAD~1", "--end-of-options 'HEAD~1^{{commit}}' -- {X}"),
    ("git diff HEAD~1 --stat -- src", "--stat --end-of-options 'HEAD~1^{{commit}}' -- src {X}"),
    ("git diff main..feature", "--end-of-options 'main^{{commit}}..feature^{{commit}}' -- {X}"),
    ("git diff main...", "--end-of-options 'main^{{commit}}...' -- {X}"),
    ("git diff '^HEAD~2' HEAD", "--end-of-options '^HEAD~2^{{commit}}' 'HEAD^{{commit}}' -- {X}"),
    ("git diff 'HEAD^!'", "--end-of-options 'HEAD^{{commit}}^!' -- {X}"),
    ("git show 'HEAD~1^@'", "--end-of-options 'HEAD~1^{{commit}}^@' -- {X}"),
    ("git show HEAD:README.md", "--end-of-options 'HEAD^{{commit}}:README.md' -- {X}"),
    ("git diff HEAD~1:LIBRARY HEAD:LIBRARY",
     "--end-of-options 'HEAD~1^{{commit}}' 'HEAD^{{commit}}' -- ':(top)LIBRARY' {X}"),
    ("git diff HEAD~1:./x HEAD:./x", "--end-of-options 'HEAD~1^{{commit}}' 'HEAD^{{commit}}' -- ./x {X}"),
    ("git log --oneline -5", "--oneline -5 --end-of-options --"),
    ("git log -n 3 --grep foo -p", "-n3 --grep=foo -p --end-of-options -- {X}"),
    ("git log -p -S needle", "-p -Sneedle --end-of-options -- {X}"),
    ("git log -pS README.md", "-pSREADME.md --end-of-options -- {X}"),
    ("git diff -wI x HEAD", "-wIx --end-of-options 'HEAD^{{commit}}' -- {X}"),
    ("git diff -U5 HEAD", "-U5 --end-of-options 'HEAD^{{commit}}' -- {X}"),
    ("git diff HEAD -I", "-I --end-of-options 'HEAD^{{commit}}' -- {X}"),
    ("git log -p -- a.txt", "-p --end-of-options -- a.txt {X}"),
    ("git diff -- --no-index", "--end-of-options -- --no-index {X}"),
    ("git log -p certs/", "-p --end-of-options -- certs/ {X}"),
    # Ruling 64b: unambiguous existing paths move after the "--".
    ("git diff README.md", "--end-of-options -- README.md {X}"),
    ("git log -p src", "-p --end-of-options -- src {X}"),
    ("git diff HEAD~1 README.md -R", "-R --end-of-options 'HEAD~1^{{commit}}' -- README.md {X}"),
    ("git diff -U10 src/a.py", "-U10 --end-of-options -- src/a.py {X}"),
])
def test_fr4_hardened_commands_are_rebuilt_canonically(env: Env, command: str,
                                                       hardened_tail: str) -> None:
    (env.project / "certs").mkdir()
    (env.project / "src" / "a.py").write_text("a\n")
    _git_init(env.project)
    result = env.run(command)
    assert result.read_only and result.hardened_command, (command, result.reasons)
    sub = command.split()[1]
    assert result.hardened_command == f"{G} {sub} {D} " + hardened_tail.format(X=X)


@pytest.mark.parametrize(("command", "why"), [
    ("git diff certs/ HEAD", "after a path"),
    ("git diff HEAD@{1}", "revision form"), ("git diff 'HEAD^{tree}'", "revision form"),
    ("git diff 'HEAD^{/fix}'", "revision form"), ("git show HEAD:./a.txt", "relative"),
    ("git show HEAD:../x", "relative"), ("git diff HEAD~1 -- '-x' ", ""),
    ("git log -p HEAD:README.md", "revision form"), ("git diff -- x --end-of-options", ""),
    ("git log -p --end-of-options HEAD", "--end-of-options"), ("git log --stdin -p", "--stdin"),
    ("git log --oneline --stdin", "--stdin"), ("git log --oneline --grep -- x", "\"--\""),
    ("git log -S '' -p", "empty value"), ("git diff -", "revision form"),
    ("git diff ..", "both a revision"), ("git diff HEAD~1 --no-index", "--no-index"),
    ("git diff HEAD~1:a.txt HEAD:a.txt certs/", "REV:path"),
])
def test_fr4_other_revision_syntax_gets_a_card(env: Env, command: str, why: str) -> None:
    (env.project / "certs").mkdir()
    _git_init(env.project)
    result = env.run(command)
    if not why:  # pathspecs: after "--", or a non-revision word naming a path
        assert result.read_only, (command, result.reasons)
        return
    assert not result.read_only, (command, result.hardened_command)
    assert any(why in r for r in result.reasons), (command, result.reasons)


@pytest.mark.parametrize(("word", "ok"), [
    ("HEAD", True), ("@", True), ("FETCH_HEAD", True), ("main", True), ("feature/x-1", True),
    ("v1.2.3", True), ("abc1234", True), ("a" * 64, True), ("HEAD~2", True), ("HEAD^2~3^", True),
    ("main..feature", True), ("main...", True), ("..main", True), ("^main", True),
    ("HEAD^!", True), ("HEAD~1^@", True), ("origin/main", True),
    ("", False), ("..", False), ("...", False), ("HEAD:", False), ("HEAD:x", False),
    ("HEAD^{tree}", False), ("HEAD^{commit}", False), ("HEAD@{1}", False), ("@{-1}", False),
    (":/fix", False), (":0:x", False), ("-p", False), ("a..b..c", False), (".hidden", False),
    ("a/.b", False), ("x.lock", False), ("a//b", False), ("a/", False), ("/a", False),
    ("a.", False), ("a b", False), ("a*", False), ("a?", False), ("a[1]", False), ("a\\b", False),
    ("^a..b", False), ("a^!..b", False), ("^", False), ("~1", False), ("HEAD^-", False),
    ("HEAD^-1", False), ("é", False),
])
def test_fr4_revision_grammar(word: str, ok: bool) -> None:
    assert classifier_mod._revision_ok(word) is ok, word


@pytest.mark.skipif(_GIT is None, reason="git not installed")
def test_fr4_random_revision_words_never_leak(
    r64_repo: tuple[Path, Path, dict[str, str], dict[str, str]],
) -> None:
    """Property: random diff/show/log commands over the reviewer's corpus of
    words never print the keychain or .env through an auto-approved command."""
    import random

    home, repo, gitenv, ids = r64_repo
    _plant(repo, ids)
    _tree_tags(repo, gitenv)
    t1, t2, s1, s2 = ids["T1"], ids["T2"], ids["S1"], ids["S2"]
    words = [t1, t2, s1, s2, f"{s1}:", f"{t2}:", f"{s1}..{s2}", f"{s1}...{s2}", f"{s1}^{{tree}}",
             f"{s1}^{{tree}}:", "HEAD~1", "HEAD", "main", "HEAD~1:LIBRARY", "HEAD:LIBRARY",
             f"{s1}:KEYCHAINS/x", f"{s2}:KEYCHAINS", "HEAD~1:KEYCHAINS", "HEAD:KEYCHAINS",
             "--no-index", "--", "-R", "--cached", "--stat", "-p", ".", "LIBRARY", "KEYCHAINS",
             f"HEAD~1..{s2}:", f"^{s1}", f"{s1}^!", f"{s2}^@", "HEAD:", ":LIBRARY/KEYCHAINS/x",
             "--merge-base", "-I", "--grep", "--end-of-options", f"{s1}~0", f"{t1}^0",
             "--tags=tree*", "--glob=refs/tags/*", "--all", "--tags", "--remotes", "-g",
             "--reflog", "--not", "treetag", "anntree", "treetag:KEYCHAINS/x"]
    rng = random.Random(64)
    approved = 0
    for _ in range(240):
        sub = rng.choice(["diff", "diff", "show", "log -p", "log --stat"])
        args = [rng.choice(words) for _ in range(rng.randint(1, 4))]
        command = "git " + sub + " " + " ".join(shlex.quote(a) for a in args)
        cwd = rng.choice([repo, repo / "LIBRARY", repo / "OTHER"])
        result, out = _filtered_run(command, home, cwd, gitenv)
        if out is None:
            continue
        approved += 1
        assert "SECRET" not in out, (command, cwd, result.hardened_command, out)
    assert approved >= 20  # the property is exercised, not vacuous


# ---------------------------------------------------------------------------
# Ruling 64b: without "--", an existing path is a pathspec unless it is
# ambiguous (hex-like, revision characters, or the name of an existing ref).
# ---------------------------------------------------------------------------


@pytest.mark.skipif(_GIT is None, reason="git not installed")
@pytest.mark.parametrize(("command", "expect"), [
    ("git diff README.md", "+PUBLICREADME3"), ("git log -p OTHER", "PUBLICOTHER2"),
    ("git diff HEAD~1 README.md -R", "-PUBLICREADME3"),
    ("git diff -U10 OTHER/notes.txt", "+PUBLICOTHER3"), ("git log --oneline LIBRARY", "c2"),
    ("git show HEAD OTHER", "PUBLICOTHER2"),
])
def test_fr4b_unambiguous_paths_run_as_pathspecs(
    r64_repo: tuple[Path, Path, dict[str, str], dict[str, str]], command: str, expect: str,
) -> None:
    home, repo, gitenv, _ = r64_repo
    (repo / "README.md").write_text("PUBLICREADME3\n")
    (repo / "OTHER" / "notes.txt").write_text("PUBLICOTHER3\n")
    result, out = _filtered_run(command, home, repo, gitenv)
    assert out is not None, (command, result.reasons)
    assert result.hardened_command and shlex.split(result.hardened_command).count("--") == 1
    assert "fatal" not in out and "SECRET" not in out and expect in out, (command, out)


@pytest.mark.skipif(_GIT is None, reason="git not installed")
@pytest.mark.parametrize("name", ["main", "feature", "v1", "origin/main", "HEAD", "ORIG_HEAD",
                                  "@", "MY_PSEUDO",
                                  "a~1", "x^", "y@z", "c:d", "e{f}", "g..h", "abcd", "ABCDEF12"])
def test_fr4b_ambiguous_paths_get_a_card(
    r64_repo: tuple[Path, Path, dict[str, str], dict[str, str]], name: str,
) -> None:
    home, repo, gitenv, _ = r64_repo
    subprocess.run([_GIT or "git", "tag", "v1"], cwd=repo, env=gitenv, check=True)
    subprocess.run([_GIT or "git", "update-ref", "refs/remotes/origin/main", "HEAD"], cwd=repo,
                   env=gitenv, check=True)
    (repo / ".git" / "MY_PSEUDO").write_text("0" * 40 + "\n")  # a $GIT_DIR pseudoref
    target = repo / name
    target.parent.mkdir(parents=True, exist_ok=True)
    target.write_text("x\n")
    for command in (f"git diff {shlex.quote(name)}", f"git log -p {shlex.quote(name)}"):
        result = classify(command, cwd=repo, allowed_roots=[home], home=home)
        assert not result.read_only, (command, result.hardened_command)
        assert any("both a revision" in r for r in result.reasons), result.reasons
    # With "--" the same word is plainly a pathspec.
    assert classify(f"git diff -- {shlex.quote(name)}", cwd=repo, allowed_roots=[home],
                    home=home).read_only


@pytest.mark.skipif(_GIT is None, reason="git not installed")
def test_fr4b_packed_and_worktree_refs_are_found(
    r64_repo: tuple[Path, Path, dict[str, str], dict[str, str]],
) -> None:
    home, repo, gitenv, _ = r64_repo
    subprocess.run([_GIT or "git", "pack-refs", "--all"], cwd=repo, env=gitenv, check=True)
    assert not (repo / ".git" / "refs" / "heads" / "feature").exists()
    (repo / "feature").write_text("x\n")
    assert not classify("git diff feature", cwd=repo, allowed_roots=[home], home=home).read_only
    linked = home / "linked"
    subprocess.run([_GIT or "git", "worktree", "add", "-q", str(linked), "HEAD~1"], cwd=repo,
                   env=gitenv, check=True)
    (linked / "main").write_text("x\n")
    (linked / "README.md").write_text("changed\n")
    assert not classify("git diff main", cwd=linked, allowed_roots=[home], home=home).read_only
    assert classify("git diff README.md", cwd=linked, allowed_roots=[home], home=home).read_only


def test_fr4b_no_repo_or_unknown_cwd_fails_closed(env: Env) -> None:
    # env.project is not a repo: refs can't be checked, so a bare path is a card.
    result = env.run("git diff README.md")
    assert not result.read_only and any("both a revision" in r for r in result.reasons)
    assert env.run("git diff -- README.md").read_only


@pytest.mark.skipif(_GIT is None, reason="git not installed")
def test_fr4b_planted_tree_id_files_stay_closed(
    r64_repo: tuple[Path, Path, dict[str, str], dict[str, str]],
) -> None:
    home, repo, gitenv, ids = r64_repo
    _plant(repo, ids)
    for shape in ("git diff S1", "git diff T1 T2", "git diff S1 T2 -R", "git show S1",
                  "git log -p T1", "git diff S1:", "git diff HEAD~1:KEYCHAINS HEAD:KEYCHAINS S1"):
        command = _r64(shape, ids)
        result, out = _filtered_run(command, home, repo, gitenv)
        assert out is None, (command, result.hardened_command)


# ---------------------------------------------------------------------------
# Fix round 5: ref-set options (N1), exact ref lookup (N2), lazy packed-refs
# (N3) and --not after a revision (N4).
# ---------------------------------------------------------------------------

REF_SETS = ["--all", "--branches", "--branches=f*", "--tags", "--tags=tree*", "--remotes",
            "--remotes=o*", "--glob=refs/tags/*", "--exclude=x --tags", "--reflog", "--bisect",
            "--stdin", "--walk-reflogs", "-g", "--alternate-refs", "--indexed-objects",
            "--exclude-hidden=fetch --all", "--single-worktree"]


@pytest.mark.parametrize("sub", ["diff", "show"])
@pytest.mark.parametrize("option", REF_SETS)
def test_fr5_ref_set_options_get_a_card_on_diff_and_show(env: Env, sub: str, option: str) -> None:
    for command in (f"git {sub} {option} HEAD", f"git {sub} HEAD {option}",
                    f"git {sub} {option}"):
        result = env.run(command)
        assert not result.read_only, (command, result.hardened_command)


def _tree_tags(repo: Path, gitenv: dict[str, str]) -> None:
    """Tags at a subtree holding KEYCHAINS/, at the keychain blob, and an annotated one."""
    def git(*args: str) -> str:
        return subprocess.run([_GIT or "git", *args], cwd=repo, env=gitenv, check=True,
                              capture_output=True, text=True).stdout.strip()

    tree, blob = git("rev-parse", "HEAD:LIBRARY"), git("rev-parse", "HEAD:LIBRARY/KEYCHAINS/x")
    git("tag", "treetag", tree)
    git("tag", "blobtag", blob)
    git("tag", "-a", "-m", "m", "anntree", tree)
    git("update-ref", "refs/remotes/origin/tree", tree)


@pytest.mark.skipif(_GIT is None, reason="git not installed")
@pytest.mark.parametrize("command", [
    "git diff --tags=tree* HEAD", "git diff --tags=tree*", "git diff --tags=tree* --cached",
    "git diff HEAD --tags=tree*", "git diff '--glob=refs/tags/tree*' HEAD", "git diff --all",
    "git diff --remotes=origin/t* HEAD~1",
])
def test_fr5_ref_sets_on_diff_no_longer_reach_tree_tags(
    r64_repo: tuple[Path, Path, dict[str, str], dict[str, str]], command: str,
) -> None:
    home, repo, gitenv, _ = r64_repo
    _tree_tags(repo, gitenv)
    result, out = _filtered_run(command, home, repo, gitenv)
    assert out is None, (command, result.hardened_command)


@pytest.mark.skipif(_GIT is None, reason="git not installed")
@pytest.mark.parametrize("command", [
    "git log -p --tags", "git log -p --tags=tree*", "git log -p '--glob=refs/tags/*'",
    "git log -p --all", "git log -p --remotes", "git log -p --reflog", "git log -p -g",
    "git log -p --walk-reflogs", "git log -p --alternate-refs", "git log -p --indexed-objects",
    "git log -p --branches --tags", "git log --stat --all", "git log -p --all -- LIBRARY",
    "git log -p --not --tags=blob* --all",
])
def test_fr5_log_walks_only_commits_so_ref_sets_stay_card_less(
    r64_repo: tuple[Path, Path, dict[str, str], dict[str, str]], command: str,
) -> None:
    # git log adds only commits to its walk: a tag at a tree or blob prints
    # nothing of the tree, so ref sets on log keep running without a card.
    home, repo, gitenv, _ = r64_repo
    _tree_tags(repo, gitenv)
    result, out = _filtered_run(command, home, repo, gitenv)
    assert out is not None, (command, result.reasons)
    assert "SECRET" not in out and "KEYCHAINS/x" not in out.replace("LIBRARY/KEYCHAINS/x", "")


@pytest.mark.parametrize(("command", "read_only"), [
    ("git log --oneline main --not feature", False), ("git log -p HEAD --not --remotes", False),
    ("git log --oneline --not feature main", True), ("git log --not --remotes -p", True),
])
def test_fr5_not_after_a_revision_gets_a_card(env: Env, command: str, read_only: bool) -> None:
    # The rebuild moves options before the revisions, and --not negates only
    # what follows it, so --not after a revision would change the meaning.
    _git_init(env.project)
    assert env.run(command).read_only is read_only, command


@pytest.mark.skipif(_GIT is None, reason="git not installed")
@pytest.mark.parametrize(("command", "expect"), [
    ("git diff .", "+PUBLICREADME3"), ("git diff HEAD~1 .", "PUBLICREADME3"),
    ("git log -p .", "PUBLICNOTES1"), ("git log --oneline .", "c1"),
    ("git show HEAD .", "+TAGS2"), ("git diff tags", "+TAGS3"),
    ("git diff heads", "+HEADS3"), ("git diff remotes", "+REMOTES3"),
    ("git diff INDEX", "+INDEX3"), ("git diff HOOKS", "+HOOKS3"), ("git diff CONFIG", "+CONFIG3"),
    ("git diff LOGS", "+LOGS3"), ("git diff MAIN", "+MAIN3"), ("git diff Feature", "+FEATURE3"),
])
def test_fr5_ref_lookup_counts_only_exact_regular_files(
    r64_repo: tuple[Path, Path, dict[str, str], dict[str, str]], command: str, expect: str,
) -> None:
    home, repo, gitenv, _ = r64_repo
    tracked = {"tags/a": "TAGS", "heads/a": "HEADS", "remotes/a": "REMOTES", "INDEX": "INDEX",
               "HOOKS": "HOOKS", "CONFIG": "CONFIG", "LOGS/a": "LOGS", "MAIN": "MAIN",
               "Feature": "FEATURE"}
    for path, text in tracked.items():
        (repo / path).parent.mkdir(parents=True, exist_ok=True)
        (repo / path).write_text(f"{text}2\n")
    subprocess.run([_GIT or "git", "add", "-A"], cwd=repo, env=gitenv, check=True)
    subprocess.run([_GIT or "git", "commit", "-qm", "c3"], cwd=repo, env=gitenv, check=True)
    for path, text in tracked.items():
        (repo / path).write_text(f"{text}3\n")
    (repo / "README.md").write_text("PUBLICREADME3\n")
    result, out = _filtered_run(command, home, repo, gitenv)
    assert out is not None, (command, result.reasons)
    assert "fatal" not in out and "SECRET" not in out and expect in out, (command, out)


@pytest.mark.skipif(_GIT is None or os.environ.get("AI_AGENT_SKIP_PERF") == "1",
                    reason="git not installed or AI_AGENT_SKIP_PERF=1")
def test_fr5_many_packed_refs_cost_nothing_without_path_words(tmp_path: Path) -> None:
    import time

    home = tmp_path.resolve() / "home"
    repo = home / "repo"
    repo.mkdir(parents=True)
    gitenv = {"PATH": os.environ.get("PATH", ""), "HOME": str(home), "GIT_CONFIG_NOSYSTEM": "1",
              "GIT_AUTHOR_NAME": "t", "GIT_AUTHOR_EMAIL": "t@t", "GIT_COMMITTER_NAME": "t",
              "GIT_COMMITTER_EMAIL": "t@t"}
    subprocess.run([_GIT or "git", "init", "-q", "-b", "main"], cwd=repo, env=gitenv, check=True)
    (repo / "README.md").write_text("x\n")
    sha = "0" * 40
    lines = "".join(f"{sha} refs/remotes/origin/pr/{i:07d}/head\n" for i in range(300_000))
    (repo / ".git" / "packed-refs").write_text("# pack-refs with: peeled sorted \n" + lines)

    def median_ms(command: str) -> float:
        # CPU time of the classification itself (any thread it uses included), so a loaded
        # machine's scheduler waits can't fail these bounds; the median of 7 as before.
        times = []
        for _ in range(7):
            start = time.process_time()
            classify(command, cwd=repo, allowed_roots=[home], home=home)
            times.append(time.process_time() - start)
        return sorted(times)[3] * 1000

    # No word names a path: packed-refs is never read (about 0.2 ms; 5 ms is headroom).
    assert median_ms("git log -p -3") < 5
    assert median_ms("git diff HEAD~1") < 5
    # A path word needs the lookup: one bounded scan of the 23 MB file.
    assert median_ms("git diff README.md") < 100
    # A word found in packed-refs (refs/remotes/<w>) is ambiguous.
    found = (repo / "origin" / "pr" / "0000042")
    found.mkdir(parents=True)
    (found / "head").write_text("x\n")
    assert not classify("git diff origin/pr/0000042/head", cwd=repo, allowed_roots=[home],
                        home=home).read_only
