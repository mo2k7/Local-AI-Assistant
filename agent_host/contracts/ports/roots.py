"""D-07 path-denial value objects. Filesystem resolution belongs to adapters."""

from __future__ import annotations

import unicodedata
from collections.abc import Iterable, Sequence
from dataclasses import dataclass
from typing import Final

DATA_VOLUME_PREFIX: Final = "/System/Volumes/Data"
BLOCKED_REASON: Final = "blocked_path"


def fold_path(path: str) -> str:
    """NFC/case-insensitive deny key, including the macOS data-volume alias."""
    text = unicodedata.normalize("NFC", path)
    prefix = DATA_VOLUME_PREFIX.casefold()
    lowered = text.casefold()
    if lowered == prefix:
        text = "/"
    elif lowered.startswith(prefix + "/"):
        text = text[len(DATA_VOLUME_PREFIX):]
    return unicodedata.normalize("NFC", (text.rstrip("/") or "/").casefold())


def cloud_relative(relative: Sequence[str]) -> bool:
    """Rulings 83e/84c: ordinary cloud files, using already-folded home components.

    iCloud Drive itself is ordinary. CloudStorage exempts only entries *inside*
    a provider, never its container or provider roots or loose files.
    """
    if len(relative) < 3 or relative[0] != "library":
        return False
    if relative[1] == "mobile documents":
        return relative[2] == "com~apple~clouddocs"
    return relative[1] == "cloudstorage" and len(relative) >= 4


@dataclass(frozen=True)
class BlockedEntry:
    key: str
    label: str
    name_prefix: str = ""
    path: str = ""
    liftable: bool = False

    def __post_init__(self) -> None:
        if not self.key.startswith("/") or self.key == "/" or fold_path(self.key) != self.key:
            raise ValueError(f"BlockedEntry key must be a folded absolute path, not {self.key!r}")
        if not self.label:
            raise ValueError("BlockedEntry needs a label")
        if self.name_prefix and ("/" in self.name_prefix
                                 or fold_path("/" + self.name_prefix) != "/" + self.name_prefix):
            raise ValueError("name_prefix must be one folded path component")

    def covers(self, folded: str) -> bool:
        if not self.name_prefix:
            return folded == self.key or folded.startswith(self.key + "/")
        if not folded.startswith(self.key + "/"):
            return False
        first = folded[len(self.key) + 1:].split("/", 1)[0]
        return first.startswith(self.name_prefix)


@dataclass(frozen=True)
class BlockedSet:
    """Immutable deny set; first entry wins, and only Library entries are liftable.

    A-21 preserves the pre-P3 cloud shapes through ``existing_cloud_folders``.
    This is compatibility, not an owner grant: ``with_lifted`` replaces it with
    P3's explicit selections. Independent app-data entries always win.
    """

    entries: tuple[BlockedEntry, ...]
    lifted: tuple[str, ...] = ()
    existing_cloud_folders: bool = False

    def __post_init__(self) -> None:
        if not self.entries:
            raise ValueError("BlockedSet must not be empty")
        for key in self.lifted:
            if not key.startswith("/") or fold_path(key) != key or not any(
                e.liftable and e.covers(key) and key != e.key for e in self.entries
            ):
                raise ValueError(f"lifted key {key!r} must sit strictly inside a liftable entry")

    def match(self, path: str) -> BlockedEntry | None:
        if not path.startswith("/"):
            raise ValueError("BlockedSet.match needs an absolute path")
        folded = fold_path(path)
        lifted = any(folded == k or folded.startswith(k + "/") for k in self.lifted)
        for entry in self.entries:
            if not entry.covers(folded):
                continue
            if entry.liftable:
                if lifted:
                    continue
                if self.existing_cloud_folders and cloud_relative(
                    ("library", *folded[len(entry.key) + 1:].split("/"))
                ):
                    continue
            return entry
        return None

    def with_lifted(self, keys: Iterable[str]) -> BlockedSet:
        return BlockedSet(self.entries, tuple(sorted(dict.fromkeys(fold_path(k) for k in keys))))

    def touches(self, path: str) -> bool:
        """`path` is blocked, or holds a blocked location (a folder above one): never one
        to hand whole to something beyond the path checks (a VM share, a workspace folder)."""
        if self.match(path) is not None:
            return True
        folded = fold_path(path).rstrip("/") or "/"
        prefix = "/" if folded == "/" else folded + "/"
        return any(entry.key == folded or entry.key.startswith(prefix) for entry in self.entries)

    def match_any(self, paths: Iterable[str]) -> BlockedEntry | None:
        for path in paths:
            if (hit := self.match(path)) is not None:
                return hit
        return None

    @property
    def labels(self) -> tuple[str, ...]:
        return tuple(dict.fromkeys(entry.label for entry in self.entries))
