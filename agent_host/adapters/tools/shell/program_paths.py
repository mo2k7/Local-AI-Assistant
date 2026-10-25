"""Which folders the sandboxed shell can write, the session base PATH, and program lookup.

Two rulings meet here:

* Ruling 46: the session's base PATH starts with the selected Xcode default toolchain
  (when present), then ``$(xcode-select -p)/usr/bin`` (avoiding xcrun compiler shims), then ``/usr/bin:/bin:/usr/sbin:/sbin``, then the owner's
  PATH entries that exist and are NOT writable by the shell.
* Ruling 58: a command is never read-only when one of its programs resolves, through the
  session's carried PATH, to a file in a folder the shell can write. Otherwise a command
  run earlier (with a card) could plant ``bin/ls`` and every later card-less ``ls`` would
  run it.

"Writable" mirrors the S3 sandbox profile: inside ``allowed_roots`` (case-insensitively, as
APFS is), or a shared temporary folder; minus the home paths the sandbox always denies
(``~/.*`` and ``~/Library``), plus the app's fixed, always-writable tool cache.
Programs planted in that cache need the same approval as any other writable program.

Residual (documented): resolution happens when the command is classified. A background
job could plant a program in a writable PATH entry in the moment between that check and
the exec. Such a program still runs inside the default sandbox (no network, no writes
outside the allowed folders).
"""

from __future__ import annotations

import os
import subprocess
import tempfile
from collections.abc import Callable, Iterable, Sequence
from pathlib import Path
from typing import Any

ESSENTIAL_PATH: tuple[str, ...] = ("/usr/bin", "/bin", "/usr/sbin", "/sbin")
TOOL_CACHE_RELATIVE = Path("Library/Caches/com.aiagent.shell")

# Shared temporary folders the sandbox lets every command write (its own TMPDIR lives
# under /var/folders). Resolved forms are compared, so /tmp and /private/tmp both match.
DEFAULT_TEMP_DIRS: tuple[str, ...] = (
    "/tmp", "/private/tmp", "/var/tmp", "/private/var/tmp", "/var/folders",
    "/private/var/folders", tempfile.gettempdir(),
)

# Names bash runs itself, never through PATH (a file called `echo` in PATH is ignored).
_BASH_BUILTINS = frozenset({
    ".", ":", "[", "alias", "bg", "bind", "break", "builtin", "caller", "cd", "command",
    "compgen", "complete", "continue", "declare", "dirs", "disown", "echo", "enable",
    "eval", "exec", "exit", "export", "false", "fc", "fg", "getopts", "hash", "help",
    "history", "jobs", "kill", "let", "local", "logout", "mapfile", "popd", "printf",
    "pushd", "pwd", "read", "readarray", "readonly", "return", "set", "shift", "shopt",
    "source", "suspend", "test", "time", "times", "trap", "true", "type", "typeset",
    "ulimit", "umask", "unalias", "unset", "wait",
})


def _resolve(path: str | Path) -> Path:
    return Path(os.path.realpath(os.path.expanduser(str(path))))


def _folded(path: Path) -> str:
    return str(path).casefold().rstrip("/") or "/"


def _under(path: Path, base: Path) -> bool:
    p, b = _folded(path), _folded(base)
    return p == b or p.startswith(b if b.endswith("/") else b + "/")


def _protected_home(path: Path, home: Path) -> bool:
    """``~/.*`` and ``~/Library``: the sandbox denies writes there even inside a root."""
    if not _under(path, home) or _folded(path) == _folded(home):
        return False
    first = str(path)[len(str(home).rstrip("/")) + 1:].split("/", 1)[0]
    return first.startswith(".") or first.casefold() == "library"


def is_tool_cache_path(path: Path, home: Path) -> bool:
    """Exact fixed cache subtree; callers pass resolved paths (never follow a cache link)."""
    return _under(path, home / TOOL_CACHE_RELATIVE)


def is_writable(
    path: str | Path,
    roots: Sequence[str | Path],
    home: str | Path,
    temp_dirs: Iterable[str | Path] = DEFAULT_TEMP_DIRS,
) -> bool:
    """Whether a sandboxed shell command could create or change ``path``."""
    resolved = _resolve(path)
    home_path = _resolve(home)
    if is_tool_cache_path(resolved, home_path):
        return True
    if _protected_home(resolved, home_path):
        return False
    if any(_under(resolved, _resolve(root)) for root in roots):
        return True
    return any(_under(resolved, _resolve(temp)) for temp in temp_dirs)


def developer_bin_dir(runner: Callable[..., Any] | None = None) -> str | None:
    """``$(xcode-select -p)/usr/bin`` if it exists, else ``None`` (resolved once at startup)."""
    run = runner or subprocess.run
    try:
        done = run(
            ["/usr/bin/xcode-select", "-p"], capture_output=True, text=True, timeout=5,
            check=False,
        )
    except (OSError, subprocess.SubprocessError, ValueError):
        return None
    if getattr(done, "returncode", 1) != 0:
        return None
    developer = str(getattr(done, "stdout", "") or "").strip()
    if not developer or not os.path.isabs(developer):
        return None
    candidate = os.path.join(developer, "usr", "bin")
    return candidate if os.path.isdir(candidate) else None


def build_base_path(
    owner_path: str,
    *,
    developer_bin: str | None,
    roots: Sequence[str | Path],
    home: str | Path,
    temp_dirs: Iterable[str | Path] = DEFAULT_TEMP_DIRS,
) -> str:
    """The PATH every shell session starts with (Ruling 46)."""
    temps = tuple(temp_dirs)
    entries: list[str] = []
    seen: set[str] = set()

    def add(entry: str, *, must_exist: bool) -> None:
        if not entry or not os.path.isabs(entry) or ":" in entry:
            return
        if must_exist and not os.path.isdir(entry):
            return
        key = _folded(_resolve(entry))
        if key in seen or is_writable(entry, roots, home, temps):
            return
        seen.add(key)
        entries.append(entry)

    if developer_bin:
        # A full Xcode keeps swift/clang in its default toolchain, not Developer/usr/bin.
        # CLT installations keep them directly in usr/bin. Both paths pass the same
        # writable-directory exclusion before they can precede the system tools.
        developer = Path(developer_bin).parent.parent
        add(str(developer / "Toolchains" / "XcodeDefault.xctoolchain" / "usr" / "bin"),
            must_exist=True)
        add(developer_bin, must_exist=True)
    for entry in ESSENTIAL_PATH:
        add(entry, must_exist=False)
    for entry in (owner_path or "").split(os.pathsep):
        add(entry.strip(), must_exist=True)
    return ":".join(entries)


def _executable(path: Path) -> bool:
    return path.is_file() and os.access(path, os.X_OK)


def programs_from_writable_dirs(
    candidates: Sequence[str],
    *,
    path: str | None,
    cwd: str | Path,
    roots: Sequence[str | Path],
    home: str | Path,
    temp_dirs: Iterable[str | Path] = DEFAULT_TEMP_DIRS,
) -> tuple[list[str], bool]:
    """Return ``(programs that would run from a writable folder, path_unknown)``.

    ``path`` is the session's carried PATH (``None`` when the app has not reported it
    since a command that could have changed it). With an unknown PATH no lookup is
    possible, so ``path_unknown`` is True whenever a non-builtin program is named.
    Relative or empty PATH entries depend on the directory at exec time and are
    treated as writable.
    """
    temps = tuple(temp_dirs)
    flagged: list[str] = []
    unknown = False
    for name in dict.fromkeys(candidates):
        if not name:
            continue
        if "/" in name:
            target = Path(name) if os.path.isabs(name) else Path(cwd) / name
            if is_writable(target, roots, home, temps):
                flagged.append(name)
            continue
        if name in _BASH_BUILTINS:
            continue
        if path is None:
            unknown = True
            continue
        for entry in path.split(":"):
            if not entry or not os.path.isabs(entry):
                flagged.append(name)  # resolves against whatever the cwd is at exec time
                break
            program = Path(entry) / name
            if not _executable(program):
                continue
            if is_writable(entry, roots, home, temps) or is_writable(program, roots, home,
                                                                     temps):
                flagged.append(name)
            break
    return flagged, unknown
