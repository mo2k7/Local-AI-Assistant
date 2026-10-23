"""Compact stat and Spotlight metadata; unavailable attributes remain explicit."""

import plistlib
from pathlib import Path
from typing import Any

from agent_host.adapters.tools.files.process import run_bounded
from agent_host.contracts.types.errors import AdapterError


def file_info(path: Path) -> dict[str, Any]:
    metadata = path.stat()
    spotlight: dict[str, Any] = {}
    try:
        result = run_bounded(
            ["/usr/bin/mdls", "-plist", "-", "-name", "kMDItemContentType",
             "-name", "kMDItemTitle", "-name", "kMDItemAuthors", "-name", "kMDItemWhereFroms",
             str(path)], timeout=2, max_output=65536,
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
    return {
        "kind": "directory" if path.is_dir() else path.suffix.lower().lstrip(".") or "file",
        "size": metadata.st_size,
        "created": getattr(metadata, "st_birthtime", metadata.st_ctime),
        "modified": metadata.st_mtime,
        "uti": spotlight.get("kMDItemContentType"), "spotlight": spotlight,
    }
