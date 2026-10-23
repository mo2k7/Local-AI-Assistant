"""Facts about a shell command line that the classifier doesn't report.

The classifier (S1) decides read-only vs risky and is used as-is. The ``shell`` tool also
needs:

* the simple commands of the line (from the classifier's own lexer, so both agree);
* the programs it would look up through PATH (Ruling 58);
* the argv of a sudo command, which the app executes WITHOUT a shell (Ruling 47);
* whether it opens apps or files (the sandbox re-allows LaunchServices only for an
  approved ``open``, Ruling 27);
* the ``.git`` paths a repository-creating git command writes, which the sandbox denies
  unless an approved run re-allows them (Rulings 48 / 57).

Getting any of these wrong fails closed: a missed write path makes the sandbox deny the
write; anything unparseable gets a card or a refusal.
"""

from __future__ import annotations

import os
import re
import shlex
from collections.abc import Sequence
from dataclasses import dataclass
from pathlib import Path

from agent_host.adapters.tools.shell.classifier import (
    _ASSIGN_RE,
    _ParseError,
    _scan,
    _segments,
    _tokenize,
)

# Programs that run the next word(s) as another program.
_WRAPPERS = frozenset({
    "nohup", "time", "nice", "timeout", "gtimeout", "command", "builtin", "caffeinate",
    "stdbuf", "xargs", "env", "sudo", "exec", "doas",
})

# A sudo command reaches the app as argv and is executed with no shell, so nothing a
# shell would expand or interpret may appear in it (Ruling 47).
_SUDO_FORBIDDEN = re.compile(r"[|;&<>()$`*?\[\]{}~!#\\\n\r\t\x00-\x08\x0b-\x1f\x7f]")
SUDO_SPLIT_REFUSAL = (
    "sudo runs only one simple command, executed directly without a shell: no pipes, "
    "';', '&&', '||', '&', redirections, $ or backtick substitutions, globs, '~', "
    "backslashes, comments or newlines. Split the work into separate commands, run only "
    "the part that needs root with sudo, and use absolute paths."
)
SUDO_OPTION_REFUSAL = (
    "sudo options aren't supported (the app always runs `sudo -k -- <command>`). "
    "Use `sudo <program> <arguments>`."
)
SUDO_FORM_REFUSAL = "Start the command with sudo and name the program to run, e.g. `sudo ls /var/root`."


def simple_commands(command: str) -> list[list[str]] | None:
    """Words of each simple command, leading ``VAR=value`` words dropped; None if unparseable."""
    scan = _scan(command)
    if scan.unterminated:
        return None
    try:
        segments, _ = _segments(_tokenize(scan.text))
    except (ValueError, _ParseError):
        return None
    out: list[list[str]] = []
    for segment in segments:
        words = list(segment.words)
        while words and _ASSIGN_RE.match(words[0]):
            words.pop(0)
        if words:
            out.append(words)
    return out


def _base(word: str) -> str:
    return os.path.basename(word).lower()


def program_candidates(commands: Sequence[Sequence[str]]) -> list[str]:
    """Words that may be looked up as programs: each command's first word, and every
    later non-option word after a wrapper such as ``env``, ``xargs`` or ``nohup``
    (a superset, which only ever adds a card)."""
    names: list[str] = []
    for words in commands:
        if not words:
            continue
        first = words[0]
        if _base(first) in _WRAPPERS:
            names.extend(
                w for w in words[1:] if w and not w.startswith("-") and not _ASSIGN_RE.match(w)
            )
        else:
            names.append(first)
    return list(dict.fromkeys(names))


def opens_app(commands: Sequence[Sequence[str]]) -> bool:
    """True if any command runs ``open`` (directly or behind a wrapper)."""
    for words in commands:
        if not words:
            continue
        if _base(words[0]) == "open":
            return True
        if _base(words[0]) in _WRAPPERS and any(_base(w) == "open" for w in words[1:]):
            return True
    return False


def sudo_argv(command: str) -> tuple[tuple[str, ...] | None, str | None]:
    """``(("sudo", "-k", program, *args), None)`` or ``(None, refusal)``.

    The app checks ``argv[:2] == ["sudo", "-k"]`` and executes
    ``/usr/bin/sudo -k -- argv[2:]`` directly, so the card shows exactly what runs.
    """
    if _SUDO_FORBIDDEN.search(command):
        return None, SUDO_SPLIT_REFUSAL
    try:
        words = shlex.split(command, posix=True)
    except ValueError:
        return None, SUDO_SPLIT_REFUSAL
    if not words or words[0] not in ("sudo", "/usr/bin/sudo"):
        return None, SUDO_FORM_REFUSAL
    rest = words[1:]
    while rest and rest[0] == "-k":
        rest = rest[1:]
    if rest and rest[0] == "--":
        rest = rest[1:]
    if not rest:
        return None, SUDO_FORM_REFUSAL
    if rest[0].startswith("-"):
        return None, SUDO_OPTION_REFUSAL
    if _ASSIGN_RE.match(rest[0]):
        return None, SUDO_FORM_REFUSAL
    return ("sudo", "-k", *rest), None


# ---------------------------------------------------------------------------
# Repository creation (Rulings 48 / 57)
# ---------------------------------------------------------------------------


@dataclass(frozen=True)
class RepoWrites:
    """``.git`` paths a command creates or rewrites, which the sandbox denies by default."""

    paths: tuple[str, ...] = ()
    # The git subcommand whose destination couldn't be worked out (then the tool refuses).
    undetermined: str | None = None


_GIT_GLOBAL_VALUE = frozenset({"-c", "--exec-path", "--namespace", "--config-env",
                               "--super-prefix", "--list-cmds", "--attr-source"})
_INIT_VALUE = frozenset({"-b", "--initial-branch", "--template", "--separate-git-dir",
                         "--object-format", "--ref-format"})
_CLONE_VALUE = frozenset({
    "-o", "--origin", "-b", "--branch", "-u", "--upload-pack", "--reference",
    "--reference-if-able", "--separate-git-dir", "--depth", "--shallow-since",
    "--shallow-exclude", "-c", "--config", "--template", "-j", "--jobs", "--filter",
    "--server-option", "--bundle-uri", "--ref-format", "--revision",
})
_WORKTREE_ADD_VALUE = frozenset({"-b", "-B", "--reason"})
_SUBMODULE_ADD_VALUE = frozenset({"-b", "--branch", "--name", "--reference", "--depth"})
_SUBMODULE_UPDATE_VALUE = frozenset({"--reference", "--depth", "-j", "--jobs", "--filter"})
_GITMODULES_PATH_RE = re.compile(r"^\s*path\s*=\s*(.+?)\s*$", re.MULTILINE)


def _positionals(args: Sequence[str], value_opts: frozenset[str]) -> tuple[list[str], set[str]]:
    """(positionals, flags seen) for a git subcommand's arguments."""
    positionals: list[str] = []
    flags: set[str] = set()
    i = 0
    while i < len(args):
        arg = args[i]
        if arg == "--":
            positionals.extend(args[i + 1:])
            break
        if arg.startswith("-") and arg != "-":
            name = arg.split("=", 1)[0]
            flags.add(name)
            if "=" not in arg and name in value_opts:
                i += 1
        else:
            positionals.append(arg)
        i += 1
    return positionals, flags


def _humanish(repo: str) -> str:
    name = repo.rstrip("/")
    if name.endswith("/.git"):
        name = name[: -len("/.git")]
    name = re.split(r"[/:]", name)[-1]
    if name.endswith(".git"):
        name = name[:-4]
    return name or "repo"


def _git_dir(start: Path) -> Path | None:
    """The git directory of the repository containing ``start`` (main repo for worktrees)."""
    for folder in (start, *start.parents):
        dot = folder / ".git"
        if dot.is_dir():
            return dot
        if dot.is_file():
            try:
                text = dot.read_text(encoding="utf-8", errors="replace")[:4096]
            except OSError:
                return None
            match = re.match(r"gitdir:\s*(.+)", text.strip())
            if not match:
                return None
            target = Path(match.group(1).strip())
            target = target if target.is_absolute() else folder / target
            if target.parent.name == "worktrees":
                return target.parent.parent
            return target
    return None


def _lexical(path: Path) -> Path:
    return Path(os.path.normpath(str(path)))


def _git_argv(words: Sequence[str]) -> list[str] | None:
    """The git argv inside ``words`` (possibly behind wrappers), else None."""
    for index, word in enumerate(words):
        if _base(word) == "git":
            before = words[:index]
            if all(_base(w) in _WRAPPERS or w.startswith("-") or w.isdigit()
                   or _ASSIGN_RE.match(w) for w in before):
                return list(words[index:])
            return None
    return None


def repo_creation_writes(
    commands: Sequence[Sequence[str]], *, cwd: str | Path, home: str | Path
) -> RepoWrites:
    """``.git`` write paths for ``git init``/``clone``/``worktree add``/``submodule add``
    and ``submodule update --init``, following literal ``cd`` between commands."""
    current: Path | None = _lexical(Path(cwd))
    paths: list[str] = []
    for words in commands:
        name = _base(words[0])
        if name == "cd":
            current = _cd(current, words[1:], Path(home))
            continue
        if name in ("pushd", "popd"):
            current = None
            continue
        argv = _git_argv(words)
        if argv is None:
            continue
        found = _git_writes(argv[1:], current)
        if found is None:
            continue
        sub, writes = found
        if writes is None:
            return RepoWrites(tuple(dict.fromkeys(paths)), undetermined=sub)
        # Symlinks resolved, as the classifier does for its write paths (and the app does).
        paths.extend(os.path.realpath(p) for p in writes)
    return RepoWrites(tuple(dict.fromkeys(paths)))


def _cd(current: Path | None, args: Sequence[str], home: Path) -> Path | None:
    targets = [a for a in args if a != "--"]
    if not targets:
        return home
    if len(targets) != 1 or current is None:
        return None
    target = targets[0]
    if target == "-" or "$" in target or "`" in target:
        return None
    if target == "~" or target.startswith("~/"):
        target = str(home) + target[1:]
    elif target.startswith("~"):
        return None
    return _lexical(current / target)


def _git_writes(
    args: Sequence[str], cwd: Path | None
) -> tuple[str, list[Path] | None] | None:
    """``(subcommand, paths)`` for a repo-creating git argv (without ``git``); paths is
    None when undetermined; returns None for any other git command."""
    base = cwd
    i = 0
    custom_git_dir = False
    while i < len(args) and args[i].startswith("-"):
        arg = args[i]
        name = arg.split("=", 1)[0]
        if name == "-C" and "=" not in arg:
            if i + 1 >= len(args):
                return None
            base = None if base is None or "$" in args[i + 1] else _lexical(base / args[i + 1])
            i += 2
            continue
        if name in ("--git-dir", "--work-tree", "--bare"):
            custom_git_dir = True
        if name in _GIT_GLOBAL_VALUE and "=" not in arg:
            i += 1
        elif name in ("--git-dir", "--work-tree") and "=" not in arg:
            i += 1
        i += 1
    if i >= len(args):
        return None
    sub, rest = args[i].lower(), list(args[i + 1:])
    if sub == "init":
        label = "git init"
        positionals, flags = _positionals(rest, _INIT_VALUE)
        if custom_git_dir or base is None:
            return label, None
        if "--bare" in flags:
            return label, []
        dest = _lexical(base / positionals[0]) if positionals else base
        return label, [dest / ".git"]
    if sub == "clone":
        label = "git clone"
        positionals, flags = _positionals(rest, _CLONE_VALUE)
        if custom_git_dir or base is None or not positionals:
            return label, None
        if flags & {"--bare", "--mirror"}:
            return label, []
        target = positionals[1] if len(positionals) > 1 else _humanish(positionals[0])
        return label, [_lexical(base / target) / ".git"]
    if sub == "worktree":
        positionals, _ = _positionals(rest, _WORKTREE_ADD_VALUE)
        if not positionals or positionals[0] != "add":
            return None
        label = "git worktree add"
        git_dir = _git_dir(base) if base is not None else None
        if custom_git_dir or base is None or len(positionals) < 2 or git_dir is None:
            return label, None
        return label, [_lexical(base / positionals[1]) / ".git", git_dir / "worktrees"]
    if sub == "submodule":
        return _submodule_writes(rest, base, custom_git_dir)
    return None


def _submodule_writes(
    rest: Sequence[str], base: Path | None, custom_git_dir: bool
) -> tuple[str, list[Path] | None] | None:
    k = 0
    while k < len(rest) and rest[k].startswith("-"):
        k += 1
    if k >= len(rest):
        return None
    action, args = rest[k], list(rest[k + 1:])
    if action == "add":
        label = "git submodule add"
        positionals, _ = _positionals(args, _SUBMODULE_ADD_VALUE)
        git_dir = _git_dir(base) if base is not None else None
        if custom_git_dir or base is None or git_dir is None or not positionals:
            return label, None
        target = positionals[1] if len(positionals) > 1 else _humanish(positionals[0])
        return label, [_lexical(base / target) / ".git", git_dir / "modules",
                       git_dir / "config"]
    if action == "update":
        positionals, flags = _positionals(args, _SUBMODULE_UPDATE_VALUE)
        if "--init" not in flags:
            return None
        label = "git submodule update --init"
        git_dir = _git_dir(base) if base is not None else None
        if custom_git_dir or base is None or git_dir is None:
            return label, None
        top = git_dir.parent
        try:
            listed = _GITMODULES_PATH_RE.findall(
                (top / ".gitmodules").read_text(encoding="utf-8", errors="replace")[:262_144]
            )
        except OSError:
            listed = []
        targets = [_lexical(top / p.strip('"')) for p in listed]
        targets += [_lexical(base / p) for p in positionals]
        return label, [*(t / ".git" for t in targets), git_dir / "modules",
                       git_dir / "config"]
    return None
