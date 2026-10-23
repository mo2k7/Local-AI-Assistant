"""Tests for the shell tool's command classifier.

The LLM that writes these commands is an untrusted principal, so the
classifier must never call a command read-only unless it is sure. Every
"risky" expectation below is a security property: a regression that turns one
of them read-only would let the model run it without an approval card.
"""

from __future__ import annotations

import os
from dataclasses import dataclass
from pathlib import Path
from typing import Any

import pytest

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
    "find . -name '*.py'",
    "find src -type f -mtime -1",
    "stat a.txt",
    "file a.txt",
    "which python3",
    "pwd",
    "echo hello",
    "echo 'a;b|c > d'",
    "du -sh .",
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
    ("echo hi > /etc/x", {"outside": ["/etc/x"], "always": False}),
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
    ("make test", {"confident": False, "reason": "unrecognized"}),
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
