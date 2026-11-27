"""Shared path normalization and security utilities for tool plugins.

Extracted from ``ToolExecutor._normalize_user_path`` to enable
self-contained tool plugins without coupling to the executor.

This module lives in the adapter layer because it performs filesystem
I/O (``Path.resolve()``, ``Path.stat()``).
"""

from __future__ import annotations

import os
import logging
import pwd
import stat
import sys
from functools import lru_cache
from pathlib import Path
from typing import Any, Final, Sequence

from agent_host.contracts.ports.roots import BLOCKED_REASON, BlockedEntry, BlockedSet, fold_path
from agent_host.contracts.types.errors import AgentError, ErrorCode
from agent_host.contracts.types.result import Failure, Result, Success
from agent_host.memory.private_files import is_shared_directory as _is_shared_dir
from agent_host.memory.private_files import path_spellings as _spellings

logger = logging.getLogger(__name__)

ALWAYS_BLOCKED_HOME_ENTRIES: Final = (
    ".ssh", ".gnupg", ".aws", ".config", ".kube", ".docker", ".netrc", ".git-credentials",
    "Library", ".local/share/ai-agent",
)
SEALED_STORE_NAMES: Final = (
    "shell", "permissions", "rules", "folders", "receipts", "privacy", "owner_auth", "pairing",
    "access",
    # Keep the original flat names denied too, including damaged/quarantined copies.
    "permissions.bin", "rules.bin", "folders.bin", "privacy.bin",
    "owner_auth.bin", "owner_auth.reset", "folders.fresh",
)
LIFTABLE_HOME_ENTRIES: Final = frozenset({"Library"})


def account_homes() -> tuple[Path, ...]:
    """Also protect the account home when a launcher sets a different HOME."""
    home = Path(pwd.getpwuid(os.getuid()).pw_dir)
    return (home,) if home.is_absolute() and home != Path.home() else ()


def install_root() -> Path:
    from agent_host.config import _get_project_root

    return _get_project_root().resolve()


def _packaged_install_paths(root: Path) -> tuple[Path, ...]:
    """Protect the containing app and its separately installed Python/browser runtime."""
    if root.parts[-3:] != ("Contents", "Resources", "Backend"):
        return ()
    bundle = root.parents[2]
    if bundle.suffix != ".app":
        return ()
    runtimes = Path.home() / "Library/Application Support/AIAgent/InstalledRuntimes"
    paths: tuple[Path, ...] = (bundle, runtimes)
    if sys.prefix != sys.base_prefix:
        paths += (Path(sys.prefix),)
    return paths


def install_write_paths(root: Path) -> tuple[Path, ...]:
    """A-17: immutable shell denies, including an external real virtualenv."""
    roots = (root, root / ".venv", *_packaged_install_paths(root))
    paths = tuple(dict.fromkeys(spelling for path in roots for spelling in _spellings(path)))
    if any(path == Path("/") for path in paths):
        raise ValueError("The agent cannot use the filesystem root as its install or environment")
    return paths


def build_blocked_set(
    *, home: Path, extra_homes: Sequence[Path] = (), memory_root: Path | None = None,
    audit_log_path: Path | None = None, allowed_roots: Sequence[Path] = (),
    install_root: Path | None = None, env_files: Sequence[Path] = (),
) -> BlockedSet:
    """Build deny authority once, before accepting requests (P0-D4/D5, A-2/A-21)."""
    home = home.expanduser().absolute()
    homes = (home, *extra_homes)
    entries: list[BlockedEntry] = []
    seen: set[tuple[str, str]] = set()

    def display(path: Path) -> str:
        return "~/" + str(path.relative_to(home)) if path.is_relative_to(home) else str(path)

    def add(path: Path, label: str, *, prefix: str = "", liftable: bool = False) -> None:
        spellings = _spellings(path)
        for spelling in spellings:
            key = fold_path(str(spelling))
            if key == "/":
                logger.error("Refusing an always-blocked entry for the filesystem root")
                continue
            identity = (key, prefix)
            if identity in seen:
                continue
            seen.add(identity)
            # A Library symlink does not manufacture a cloud exception outside its
            # normal location. Both its name and its target remain denied.
            library_names = {fold_path(str(spellings[0])),
                             fold_path(str(path.parent.resolve(strict=False) / path.name))}
            can_lift = liftable and key in library_names
            entries.append(BlockedEntry(key, label, prefix, str(spelling), can_lift))

    for owner_home in homes:
        for relative in ALWAYS_BLOCKED_HOME_ENTRIES:
            add(owner_home / relative, "~/" + relative, liftable=relative in LIFTABLE_HOME_ENTRIES)

    if install_root is not None:
        root = install_root.expanduser().absolute()
        root_keys = {fold_path(str(p)) for p in _spellings(root)}
        home_keys = {fold_path(str(p)) for h in homes for p in _spellings(h)}
        shared = any(k == "/" or any(h == k or h.startswith(k + "/") for h in home_keys)
                     for k in root_keys)
        if shared:
            logger.warning("Install folder is shared; blocking only the agent's code and secrets")
            for name in (".env", ".ai-agent-security", "agent_host", "scripts", ".venv"):
                add(root / name, "the agent's install folder")
        else:
            add(root, "the agent's install folder")
        # In particular, .venv may be a symlink to .venv.nosync or another volume.
        add(root / ".venv", "the agent's Python environment")
        for path in _packaged_install_paths(root):
            add(path, "the agent's installed application or runtime")
    for path in env_files:
        add(path, "the agent's .env")

    if memory_root is not None:
        memory_root = memory_root.expanduser().absolute()
        add(memory_root, display(memory_root))
        parent = memory_root.parent
        if not _is_shared_dir(parent, homes, allowed_roots):
            add(parent, display(parent))
        else:
            for name in SEALED_STORE_NAMES:
                add(parent / name, display(parent / name))
                if name.endswith(".bin"):
                    add(parent, display(parent / name), prefix=fold_path("/" + name + ".")[1:])
            logger.warning("memory_root's folder %s is shared; blocking memory_root and "
                           "the sealed stores only", parent)
    if audit_log_path is not None:
        audit_log_path = audit_log_path.expanduser().absolute()
        parent = audit_log_path.parent
        if not _is_shared_dir(parent, homes, allowed_roots):
            add(parent, display(parent))
        else:
            add(parent, display(audit_log_path),
                prefix=fold_path("/" + audit_log_path.stem + ".")[1:])
            add(audit_log_path, display(audit_log_path))
            logger.warning("Audit folder %s is shared; blocking the log and rotations only", parent)
    return BlockedSet(tuple(entries), existing_cloud_folders=True)


@lru_cache(maxsize=32)
def _default_blocked_set(home: Path, homes: tuple[Path, ...], root: Path) -> BlockedSet:
    return build_blocked_set(home=home, extra_homes=homes, install_root=root,
                             env_files=(root / ".env",))


def default_blocked_set(*, home: Path | None = None) -> BlockedSet:
    return _default_blocked_set(home if home is not None else Path.home(), account_homes(),
                                install_root())


def blocked_failure(display: Path, entry: BlockedEntry) -> Failure:
    return Failure(AgentError(
        ErrorCode.PERMISSION,
        f"Path '{display}' is in an always-blocked location ({entry.label}). The agent can "
        "never read or change anything there, by any path or link; do not retry.",
        source="path_security", context={"reason": BLOCKED_REASON, "blocked": entry.label},
    ))


class PathRefused(ValueError):
    """Preserve structured permission errors through the existing mutation API."""

    def __init__(self, error: AgentError):
        super().__init__(error.message)
        self.error = error


def normalize_user_path(
    raw_path: str,
    *,
    allowed_roots: Sequence[Path],
    must_exist: bool,
    operate_on_symlink_path: bool = False,
    check_target_root: bool = True,
    blocked: BlockedSet | None = None,
) -> Result[Path]:
    """Normalize and security-validate a user-provided path.

    Mirrors the logic of ``ToolExecutor._normalize_user_path`` but as a
    standalone function that receives ``allowed_roots`` explicitly.

    Returns the resolved path that was security-checked for normal target
    operations. For explicit symlink-path operations with target checks
    disabled, returns the lexical link path after validating it and its parent.
    """
    if not raw_path.strip():
        return Failure(AgentError(
            ErrorCode.VALIDATION, "Path cannot be empty",
            source="path_security",
        ))
    if "\x00" in raw_path:
        return Failure(AgentError(
            ErrorCode.VALIDATION, "Path contains invalid null byte",
            source="path_security",
        ))
    try:
        candidate = Path(raw_path).expanduser()
        if not candidate.is_absolute():
            candidate = Path.cwd() / candidate
        blocked_set = blocked if blocked is not None else default_blocked_set()
        lexical_path = Path(os.path.normpath(candidate))
        if hit := blocked_set.match(str(lexical_path)):
            return blocked_failure(lexical_path, hit)
        # L1: a dangling link into a denied location must not become an existence oracle.
        probe = candidate.resolve(strict=False)
        if hit := blocked_set.match(str(probe)):
            return blocked_failure(lexical_path, hit)
        resolved = candidate.resolve(strict=must_exist)
        if hit := blocked_set.match(str(resolved)):
            return blocked_failure(lexical_path, hit)
    except (OSError, RuntimeError, ValueError) as exc:
        return Failure(AgentError(
            ErrorCode.VALIDATION, f"Invalid path '{raw_path}': {exc}",
            source="path_security",
        ))

    # Check resolved target is within allowed roots.
    if check_target_root:
        if not path_within_roots(resolved, allowed_roots):
            roots_str = ", ".join(str(r) for r in allowed_roots)
            return Failure(AgentError(
                ErrorCode.PERMISSION,
                f"Path '{resolved}' is outside allowed roots: {roots_str}",
                source="path_security",
            ))

    # Lexical path for the link itself.
    lexical_path = Path(os.path.normpath(candidate))
    if not check_target_root:
        if not path_within_roots(lexical_path, allowed_roots):
            return Failure(AgentError(
                ErrorCode.PERMISSION,
                f"Path '{lexical_path}' is outside allowed roots",
                source="path_security",
            ))
        # Verify PARENT directory is safe (prevents symlink-parent traversal).
        try:
            parent_resolved = lexical_path.parent.resolve(strict=must_exist)
            # A-21: a provider root is Library, but the selected entry inside it
            # is ordinary. Probe the actual entry under its resolved parent.
            if hit := blocked_set.match(str(parent_resolved / lexical_path.name)):
                return blocked_failure(lexical_path, hit)
            if not path_within_roots(parent_resolved, allowed_roots):
                return Failure(AgentError(
                    ErrorCode.PERMISSION,
                    f"Path parent '{parent_resolved}' resolves outside allowed roots",
                    source="path_security",
                ))
        except (OSError, RuntimeError, ValueError) as exc:
            if must_exist:
                return Failure(AgentError(
                    ErrorCode.VALIDATION,
                    f"Could not resolve parent of '{raw_path}': {exc}",
                    source="path_security",
                ))

    # Symlink TOCTOU mitigation.
    if operate_on_symlink_path and candidate.is_symlink():
        link_target = candidate.resolve(strict=False)
        if check_target_root and not path_within_roots(link_target, allowed_roots):
            return Failure(AgentError(
                ErrorCode.PERMISSION,
                f"Symlink '{candidate}' resolves to '{link_target}' "
                f"which is outside allowed roots",
                source="path_security",
            ))

    if operate_on_symlink_path and not check_target_root:
        return Success(lexical_path)

    return Success(resolved)


def path_within_roots(path: Path, allowed_roots: Sequence[Path]) -> bool:
    """Check if a resolved path falls within any of the allowed roots."""
    for root in allowed_roots:
        if path == root or root in path.parents:
            return True
    return False


def serialize_stat(path: Path) -> dict[str, Any]:
    """Return stat metadata dict for a path."""
    data = path.stat()
    mode = stat.S_IMODE(data.st_mode)
    return {
        "path": str(path),
        "exists": True,
        "is_file": path.is_file(),
        "is_dir": path.is_dir(),
        "size_bytes": int(data.st_size),
        "permissions_octal": oct(mode),
        "created_at": float(data.st_ctime),
        "modified_at": float(data.st_mtime),
    }
