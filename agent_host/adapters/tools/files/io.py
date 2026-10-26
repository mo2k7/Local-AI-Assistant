"""Open normalized files without following a replaced symlink component."""

import os
import stat
from collections.abc import Iterator
from contextlib import contextmanager
from pathlib import Path
from typing import BinaryIO

from agent_host.memory.private_files import open_directory as open_directory


def stat_nofollow(path: Path) -> os.stat_result:
    """Metadata through a held parent; never open a FIFO/device or follow a link."""
    parent = open_directory(path.parent)
    try:
        return os.stat(path.name or ".", dir_fd=parent, follow_symlinks=False)
    finally:
        os.close(parent)


def walk_directory(path: Path) -> Iterator[tuple[str, list[str], list[str], int]]:
    """A prunable walk rooted at a held directory, never through a replaced parent."""
    directory = open_directory(path)
    try:
        for relative, folders, files, current in os.fwalk(".", dir_fd=directory):
            location = path / relative
            try:
                unchanged = os.path.samestat(os.fstat(current), stat_nofollow(location))
            except OSError:
                unchanged = False
            if not unchanged:
                folders[:] = []
                continue
            yield str(location), folders, files, current
    finally:
        os.close(directory)


@contextmanager
def open_item(path: Path) -> Iterator[int]:
    """Open a regular file or directory through held, no-follow parents."""
    directory = open_directory(path.parent)
    descriptor = None
    try:
        descriptor = os.open(path.name or ".", os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK | os.O_CLOEXEC,
                             dir_fd=directory)
        mode = os.fstat(descriptor).st_mode
        if not (stat.S_ISREG(mode) or stat.S_ISDIR(mode)):
            raise ValueError("Not a regular file or directory")
        yield descriptor
    finally:
        if descriptor is not None:
            os.close(descriptor)
        os.close(directory)


@contextmanager
def open_regular(path: Path) -> Iterator[BinaryIO]:
    with open_item(path) as descriptor:
        if not stat.S_ISREG(os.fstat(descriptor).st_mode):
            raise ValueError("Not a regular file")
        with os.fdopen(descriptor, "rb", closefd=False) as stream:
            yield stream
