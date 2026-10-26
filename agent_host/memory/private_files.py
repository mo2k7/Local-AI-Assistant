"""Shared directory boundaries for private stores and filesystem adapters."""

from __future__ import annotations

import os
import sys
import tempfile
from collections.abc import Sequence
from pathlib import Path

from agent_host.contracts.ports.roots import fold_path

_SHARED_SYSTEM_DIRS = (
    "/tmp", "/private/tmp", "/var/tmp", "/private/var/tmp", "/var/folders",
    "/private/var/folders", "/private", "/private/var", "/var", "/Volumes",
)


def storage_path(path: Path) -> Path:
    """Pin cwd and fixed macOS aliases without resolving owner-controlled links."""
    path = Path(os.path.abspath(path.expanduser()))
    if sys.platform == "darwin":
        for source in ("/tmp", "/var", "/etc"):
            if path == Path(source) or path.is_relative_to(source):
                path = Path("/private") / str(path).lstrip("/")
                break
    if not path.name or "\0" in str(path):
        raise ValueError("Expected a private store filename")
    return path


def path_spellings(path: Path) -> tuple[Path, ...]:
    """Lexical and resolved spellings for deny-side comparisons only."""
    path = path.expanduser().absolute()
    return tuple(dict.fromkeys((Path(os.path.normpath(path)), path.resolve(strict=False))))


def is_shared_directory(directory: Path, homes: Sequence[Path], roots: Sequence[Path]) -> bool:
    """P0-D4/M7: never chmod a shared parent to make it a private settings folder."""
    keys = {fold_path(str(p)) for p in path_spellings(directory)}
    system = {fold_path(str(p)) for d in (*_SHARED_SYSTEM_DIRS, tempfile.gettempdir())
              for p in path_spellings(Path(d))}
    if "/" in keys or keys & system:
        return True
    for path in (*homes, *roots):
        for spelling in path_spellings(path):
            child = fold_path(str(spelling))
            if any(child == key or child.startswith(key + "/") for key in keys):
                return True
    return False


def open_directory(path: Path, *, create: bool = False) -> int:
    """Hold a directory fd without following any component (M9).

    New components are private. Existing components are never chmodded here;
    callers that mutate the final directory must separately verify its owner.
    """
    if not path.is_absolute() or ".." in path.parts:
        raise ValueError("Expected an absolute, normalized directory")
    flags = os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW | os.O_CLOEXEC
    directory = os.open("/", flags)
    try:
        for part in path.parts[1:]:
            if create:
                try:
                    os.mkdir(part, mode=0o700, dir_fd=directory)
                except FileExistsError:
                    pass
            child = os.open(part, flags, dir_fd=directory)
            previous = directory
            directory = child
            os.close(previous)
        return directory
    except BaseException:
        os.close(directory)
        raise
