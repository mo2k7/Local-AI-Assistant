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
  and everything in ``~/Library`` (LaunchAgents, LaunchDaemons, preferences), except
  iCloud Drive (``~/Library/Mobile Documents/com~apple~CloudDocs``) and the inside of
  each CloudStorage provider folder (``~/Library/CloudStorage/<provider>/...``, Rulings
  83e and 84c addendum): the owner's own documents, where nothing runs by itself. The
  rest of Mobile Documents (other apps' iCloud containers) and the bare CloudStorage
  level stay ``~/Library``. The other rules still apply inside the two places.

Ruling 83c: a git folder that a plan copies, moves or removes whole, inside a larger
folder (a repo travelling with its work tree), is ordinary, except a live hook in it
(``protected_entry``). Writing into an existing git folder stays protected.

Paths are compared case-folded the way APFS folds names (Ruling 81f), so a
``.GIT/HOOKS`` or ``~/LIBRARY`` spelling can't step around the check. Inside a git
folder the raw spelling is judged as well (81f addendum: any non-ASCII byte there is
protected, as the shell denies it), since the fold would turn ``refſ`` into ``refs``.
"""

from __future__ import annotations

import os
import stat
from collections.abc import Sequence
from functools import lru_cache
from pathlib import Path

from agent_host.adapters.tools.shell.classifier import git_dir_write_allowed

PROTECTED_REASON = (
    "writes a protected location (git internals or hooks, ~/Library, home dotfiles or "
    ".envrc), which the owner's own tools run or load later"
)


def fold(text: str) -> str:
    """Case-fold a path as APFS compares names (ſ→s, K→k, İ/ı→i)."""
    return text.casefold().replace("i\u0307", "i").replace("\u0131", "i")


def fold_parts(path: Path | str) -> tuple[str, ...]:
    """``Path(fold(path)).parts``, without pathlib's cost for a plain absolute path (the
    run-time guard calls this for every entry of a tree)."""
    return _split_parts(fold(os.fspath(path)))


def _split_parts(text: str) -> tuple[str, ...]:
    """``Path(text).parts``, with a fast path for a plain absolute path."""
    if (text.startswith("/") and not text.startswith("//") and "//" not in text
            and "/./" not in text and not text.endswith(("/", "/."))):
        return ("/", *text[1:].split("/")) if len(text) > 1 else ("/",)
    return Path(text).parts


@lru_cache(maxsize=16)
def _home_parts(home: str) -> tuple[str, ...]:
    return fold_parts(home)


def _is_git_dir_name(name: str) -> bool:
    return name == ".git" or (name.endswith(".git") and len(name) > len(".git"))


#: Rulings 83e and 84c addendum: the two places in ``~/Library`` that are ordinary user
#: files, as folded names. Other apps' iCloud containers (the rest of Mobile Documents)
#: and the bare CloudStorage level are ``~/Library``.
MOBILE_DOCUMENTS = "mobile documents"
ICLOUD_DRIVE = "com~apple~clouddocs"
CLOUD_STORAGE = "cloudstorage"


def cloud_relative(relative_to_home: Sequence[str]) -> bool:
    """``~/<relative_to_home>`` (folded components; any slice that starts at ``library``
    works) is in one of the two cloud places (Ruling 84c addendum): the iCloud Drive
    folder ``~/Library/Mobile Documents/com~apple~CloudDocs`` (itself and all inside it),
    or the inside of a provider folder, ``~/Library/CloudStorage/<provider>/...``. A
    provider folder itself, the bare ``CloudStorage`` folder, ``Mobile Documents`` and
    every other container in it are not."""
    if len(relative_to_home) < 3 or relative_to_home[0] != "library":
        return False
    if relative_to_home[1] == MOBILE_DOCUMENTS:
        return relative_to_home[2] == ICLOUD_DRIVE
    return relative_to_home[1] == CLOUD_STORAGE and len(relative_to_home) >= 4


def protected_destination(path: Path | str, home: Path | str, *,
                          unit_from: int | None = None) -> str | None:
    """Why ``path`` (already resolved) is protected, or None for an ordinary path.

    ``unit_from`` (Ruling 83c, through ``protected_entry``): the number of leading
    components that name the top of a tree moving as one unit. A git folder at or after
    that index, when none comes before it, is part of a repo moving whole, so the git
    rule doesn't apply to it or to what is inside it."""
    raw_text = os.fspath(path)
    parts = fold_parts(raw_text)
    raw_parts: tuple[str, ...] | None = None
    for index, name in enumerate(parts):
        if name in (".envrc", ".direnv"):
            return PROTECTED_REASON
        if _is_git_dir_name(name):
            if unit_from is not None and index >= unit_from:
                continue  # a repo moving whole; .envrc and the home rules still count
            inner = parts[index + 1:]
            if not inner or not git_dir_write_allowed("/.git/" + "/".join(inner)):
                return PROTECTED_REASON
            # 81f addendum: the shell judges the name as written (any non-ASCII byte under
            # a git folder is denied), and our fold turns ſ, K, ß or ﬁ into ASCII first, so
            # judge the raw spelling too. Protected when either denies (never laxer).
            if raw_parts is None:
                raw_parts = _split_parts(raw_text)
            if (len(raw_parts) != len(parts)
                    or not git_dir_write_allowed("/.git/" + "/".join(raw_parts[index + 1:]))):
                return PROTECTED_REASON
            unit_from = None  # inside an existing git folder: no unit below it
    home_parts = _home_parts(os.fspath(home))
    if len(parts) > len(home_parts) and parts[:len(home_parts)] == home_parts:
        rest = parts[len(home_parts):]
        if rest[0].startswith(".") or (rest[0] == "library" and not cloud_relative(rest)):
            return PROTECTED_REASON
    return None


def protected_entry(root: Path | str, relative: Path | str, home: Path | str) -> str | None:
    """Ruling 83c: ``protected_destination`` for ``root/relative``, an entry of a tree a
    plan copies, moves or removes whole (``root`` its top). A git folder inside the tree
    (in ``relative``, with none in ``root``) is a repo travelling with its work tree:
    its internals are ordinary, except a live hook (callers check ``live_git_hook``)."""
    top = Path(root)
    rel = Path(relative)
    path = top if rel == Path(".") else top / rel
    return protected_destination(path, home, unit_from=len(fold_parts(top)))


def hook_in_unit(root: Path | str, relative: Path | str) -> bool:
    """The git folder holding ``root/relative`` lies wholly inside ``relative`` and none
    lies in ``root``: the hook travels with its repo (Ruling 83c)."""
    rel_parts = Path(fold(os.fspath(relative))).parts
    return (not any(_is_git_dir_name(name) for name in fold_parts(root))
            and any(_is_git_dir_name(name) for name in rel_parts))


def git_repo_of(path: Path | str) -> Path | None:
    """The repo that ``path`` is in the git folder of (Ruling 83f): the folder holding
    its first ``.git`` component, or a bare ``*.git`` folder itself; None outside any."""
    parts = Path(path).parts
    for index, name in enumerate(parts):
        folded = fold(name)
        if folded == ".git":
            return Path(*parts[:index]) if index else Path(parts[0])
        if _is_git_dir_name(folded):
            return Path(*parts[:index + 1])
    return None


#: Ruling 83c: the names git runs from a hooks folder (githooks(5)), folded.
GIT_HOOK_NAMES = frozenset({
    "applypatch-msg", "pre-applypatch", "post-applypatch", "pre-commit",
    "pre-merge-commit", "prepare-commit-msg", "commit-msg", "post-commit", "pre-rebase",
    "post-checkout", "post-merge", "pre-push", "pre-receive", "update", "proc-receive",
    "post-receive", "post-update", "reference-transaction", "push-to-checkout",
    "pre-auto-gc", "post-rewrite", "sendemail-validate", "fsmonitor-watchman",
    "p4-changelist", "p4-prepare-changelist", "p4-post-changelist", "p4-pre-submit",
    "post-index-change",
})


def live_git_hook(path: Path | str, *, directory: bool = False) -> bool:
    """``path`` is a live git hook (Ruling 83c): a regular file directly in a git
    ``hooks`` folder (of a repo, a bare repo, a submodule or a worktree) whose name is
    one git runs. The hooks folder itself, a ``*.sample`` file, any other name and a
    folder (``directory``) are not. Callers that don't know the type pass nothing,
    which treats it as a file (fail closed)."""
    if directory or fold(os.path.basename(os.fspath(path))) not in GIT_HOOK_NAMES:
        return False
    parts = fold_parts(path)
    if len(parts) < 3 or parts[-2] != "hooks" or parts[-1] not in GIT_HOOK_NAMES:
        return False
    for index, name in enumerate(parts[:-2]):
        if not _is_git_dir_name(name):
            continue
        inner = parts[index + 1:-1]
        if inner == ("hooks",) or (inner and inner[0] in ("modules", "worktrees")):
            return True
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
