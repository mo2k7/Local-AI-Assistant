"""One Markdown page per workspace, kept inside the memory root (always blocked to `files`).

Owner-private (0700 folder, 0600 files), written atomically, bounded: past the cap the
oldest entries go first, so a page can't grow without end.
"""

from __future__ import annotations

import os
import re
import tempfile
import threading
from pathlib import Path
from typing import Final

from agent_host.contracts.types.errors import AdapterError

_WORKSPACE_RE: Final = re.compile(r"^[A-Za-z0-9][A-Za-z0-9._-]{0,63}$")
DEFAULT_MAX_BYTES: Final = 256 * 1024


class FileBlackboardStore:
    def __init__(self, root: Path, *, max_bytes: int = DEFAULT_MAX_BYTES) -> None:
        self._root, self._max_bytes = Path(root), max_bytes
        self._lock = threading.Lock()

    def _path(self, workspace_id: str) -> Path:
        if not isinstance(workspace_id, str) or not _WORKSPACE_RE.fullmatch(workspace_id):
            raise ValueError("workspace_id must be a workspace slug")
        return self._root / f"{workspace_id}.md"

    def read(self, workspace_id: str) -> str:
        path = self._path(workspace_id)
        try:
            return path.read_text(encoding="utf-8")
        except FileNotFoundError:
            return ""
        except OSError as exc:
            raise AdapterError(f"The blackboard could not be read: {exc.strerror}") from exc

    def append(self, workspace_id: str, entry: str) -> int:
        path = self._path(workspace_id)
        with self._lock:
            page = self._trim(self.read(workspace_id) + entry)
            try:
                self._root.mkdir(parents=True, exist_ok=True, mode=0o700)
                fd, temp = tempfile.mkstemp(dir=self._root, prefix=".bb-", suffix=".md")
                try:
                    with os.fdopen(fd, "w", encoding="utf-8") as handle:
                        handle.write(page)
                    os.chmod(temp, 0o600)
                    os.replace(temp, path)
                except BaseException:
                    Path(temp).unlink(missing_ok=True)
                    raise
            except OSError as exc:
                raise AdapterError(f"The blackboard could not be saved: {exc.strerror}") from exc
        return len(page)

    def _trim(self, page: str) -> str:
        while len(page.encode("utf-8")) > self._max_bytes:
            cut = page.find("\n## ", 1)
            if cut < 0:  # one entry bigger than the cap: keep its newest part
                return page.encode("utf-8")[-self._max_bytes:].decode("utf-8", "ignore")
            page = page[cut + 1:]
        return page
