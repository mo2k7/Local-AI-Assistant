"""Compact stat and Spotlight metadata; unavailable attributes remain explicit."""

import plistlib
import os
import stat
from pathlib import Path
from typing import Any

from agent_host.adapters.tools.files.process import run_bounded
from agent_host.adapters.tools.files.io import open_item, stat_nofollow
from agent_host.contracts.types.errors import AdapterError


def file_info(path: Path) -> dict[str, Any]:
    metadata = stat_nofollow(path)
    spotlight: dict[str, Any] = {}
    if stat.S_ISREG(metadata.st_mode) or stat.S_ISDIR(metadata.st_mode):
        with open_item(path) as descriptor:
            metadata = os.fstat(descriptor)
            spotlight = _spotlight_info(descriptor)
    return {
        "kind": "directory" if stat.S_ISDIR(metadata.st_mode) else path.suffix.lower().lstrip(".") or "file",
        "size": metadata.st_size,
        "created": getattr(metadata, "st_birthtime", metadata.st_ctime),
        "modified": metadata.st_mtime,
        "uti": spotlight.get("kMDItemContentType"), "spotlight": spotlight,
    }


def _spotlight_info(descriptor: int) -> dict[str, Any]:
    """Query only the held inode. mdls may not index /dev/fd; report that honestly.

    Never fall back to the original filename: a rename or symlink replacement
    would turn optional metadata into a read of an unchecked file (M9).
    """
    spotlight: dict[str, Any] = {}
    try:
        result = run_bounded(
            ["/usr/bin/mdls", "-plist", "-", "-name", "kMDItemContentType",
             "-name", "kMDItemTitle", "-name", "kMDItemAuthors", "-name", "kMDItemWhereFroms",
             f"/dev/fd/{descriptor}"], timeout=2, max_output=65536, pass_fds=(descriptor,),
        )
        if result:
            raw = plistlib.loads(result)
            if isinstance(raw, dict):
                for key, value in raw.items():
                    if isinstance(value, str):
                        spotlight[key] = value[:2000]
                    elif isinstance(value, list):
                        spotlight[key] = [str(item)[:1000] for item in value[:20]]
    except (AdapterError, ValueError, plistlib.InvalidFileException):
        pass
    return spotlight
