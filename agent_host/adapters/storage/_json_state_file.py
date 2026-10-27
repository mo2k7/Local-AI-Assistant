"""Small private JSON state files (Session 3 spend and layout stores).

Reads refuse links, non-regular files and files over the cap. Writes are atomic (a temp
file in the same folder, fsync, ``os.replace``) and private (file 0600, folder 0700).
Every failure surfaces as ``AdapterError``.
"""

from __future__ import annotations

import json
import os
import stat
import tempfile
from pathlib import Path
from typing import Any

from agent_host.contracts.types.errors import AdapterError


def read_json_object(path: Path, *, max_bytes: int, source: str) -> dict[str, Any] | None:
    try:
        fd = os.open(path, os.O_RDONLY | os.O_NOFOLLOW)
    except FileNotFoundError:
        return None
    except OSError as exc:
        raise AdapterError("state file can't be opened", source=source, cause=exc) from exc
    try:
        info = os.fstat(fd)
        if not stat.S_ISREG(info.st_mode):
            raise AdapterError("state file is not a regular file", source=source)
        if info.st_size > max_bytes:
            raise AdapterError("state file is too large", source=source)
        with os.fdopen(fd, "rb", closefd=False) as handle:
            raw = handle.read(max_bytes + 1)
    except OSError as exc:
        raise AdapterError("state file can't be read", source=source, cause=exc) from exc
    finally:
        os.close(fd)
    if len(raw) > max_bytes:
        raise AdapterError("state file is too large", source=source)
    try:
        body = json.loads(raw.decode("utf-8"))
    except (UnicodeDecodeError, json.JSONDecodeError) as exc:
        raise AdapterError("state file is not JSON", source=source, cause=exc) from exc
    if not isinstance(body, dict):
        raise AdapterError("state file is not an object", source=source)
    return body


def write_json_object(path: Path, body: dict[str, Any], *, source: str) -> None:
    data = json.dumps(body, ensure_ascii=False, sort_keys=True).encode("utf-8")
    try:
        path.parent.mkdir(parents=True, exist_ok=True, mode=0o700)
        os.chmod(path.parent, 0o700)
        fd, temp = tempfile.mkstemp(prefix=f".{path.name}.", dir=path.parent)
        try:
            with os.fdopen(fd, "wb") as handle:
                handle.write(data)
                handle.flush()
                os.fsync(handle.fileno())
            os.chmod(temp, 0o600)
            os.replace(temp, path)
        except BaseException:
            try:
                os.unlink(temp)
            except OSError:
                pass
            raise
    except OSError as exc:
        raise AdapterError("state file can't be written", source=source, cause=exc) from exc


def quarantine_file(path: Path) -> None:
    try:
        os.replace(path, path.with_name(path.name + ".corrupt"))
    except OSError:
        pass
