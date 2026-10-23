"""Ruling 81a: destinations `files` never writes without the owner's Touch ID.

The same table the shell's sandbox enforces (SandboxProfile / classifier, pinned by
``tests/fixtures/shell/grant_rules.json``): paths the owner's own tools run or read
later, so a write there plants code that runs outside any sandbox.

- inside any git folder (``.git``, or a bare repo's ``*.git``): everything except
  the Ruling 77j allowlist of what ordinary git work writes (hooks, config, info,
  ``commondir``, ``gitdir``, worktree and submodule admin folders stay protected),
  and the git folder entry itself;
- ``.envrc`` and ``.direnv`` anywhere (direnv runs them on ``cd``);
- top-level home dotfiles and dot-folders (shell rc files, ``~/.ssh``, ``~/.config``)
  and everything in ``~/Library`` (LaunchAgents, LaunchDaemons, preferences).

Paths are compared case-folded the way APFS folds names (Ruling 81f), so a
``.GIT/HOOKS`` or ``~/LIBRARY`` spelling can't step around the check.
"""

from __future__ import annotations

import os
import stat
from pathlib import Path

from agent_host.adapters.tools.shell.classifier import git_dir_write_allowed

PROTECTED_REASON = (
    "writes a protected location (git internals or hooks, ~/Library, home dotfiles or "
    ".envrc), which the owner's own tools run or load later"
)


def fold(text: str) -> str:
    """Case-fold a path as APFS compares names (ſ→s, K→k, İ/ı→i)."""
    return text.casefold().replace("i\u0307", "i").replace("\u0131", "i")


def _is_git_dir_name(name: str) -> bool:
    return name == ".git" or (name.endswith(".git") and len(name) > len(".git"))


def protected_destination(path: Path | str, home: Path | str) -> str | None:
    """Why ``path`` (already resolved) is protected, or None for an ordinary path."""
    parts = Path(fold(str(path))).parts
    for index, name in enumerate(parts):
        if name in (".envrc", ".direnv"):
            return PROTECTED_REASON
        if _is_git_dir_name(name):
            inner = parts[index + 1:]
            if not inner or not git_dir_write_allowed("/.git/" + "/".join(inner)):
                return PROTECTED_REASON
    home_parts = Path(fold(str(home))).parts
    if len(parts) > len(home_parts) and parts[:len(home_parts)] == home_parts:
        first = parts[len(home_parts)]
        if first.startswith(".") or first == "library":
            return PROTECTED_REASON
    return None


def live_git_hook(path: Path | str) -> bool:
    """``path`` is a git ``hooks`` folder, or an entry in one other than a ``*.sample``
    file: a name git would run (Ruling 81a: a sample is never renamed live)."""
    parts = Path(fold(str(path))).parts
    for index, name in enumerate(parts):
        if not _is_git_dir_name(name):
            continue
        inner = parts[index + 1:]
        if inner and inner[0] in ("hooks", "modules", "worktrees") and "hooks" in inner:
            return inner[-1] == "hooks" or not inner[-1].endswith(".sample")
    return False


def strip_exec_bits(path: Path) -> None:
    """Clear every exec bit on the regular files at or under ``path`` (never through a
    symlink); folders keep theirs so they stay traversable."""
    targets = [path]
    if path.is_dir() and not path.is_symlink():
        for folder, _dirs, names in os.walk(path, followlinks=False):
            targets.extend(Path(folder) / name for name in names)
    nofollow = os.chmod in os.supports_follow_symlinks
    for target in targets:
        try:
            status = target.lstat()
        except OSError:
            continue
        if stat.S_ISREG(status.st_mode) and status.st_mode & 0o111:
            mode = stat.S_IMODE(status.st_mode) & ~0o111
            if nofollow:
                os.chmod(target, mode, follow_symlinks=False)
            else:
                os.chmod(target, mode)
