"""Archive inspection only: never extract members onto the filesystem."""

import io
import stat
import tarfile
import zipfile
from pathlib import PurePosixPath
from typing import Any, BinaryIO

from agent_host.adapters.tools.files.read.common import (
    MAX_EXPANDED, MAX_MEMBER, paginate, unavailable,
)


def safe_name(name: str) -> bool:
    path = PurePosixPath(name.replace("\\", "/"))
    return bool(name) and not path.is_absolute() and ".." not in path.parts and "\0" not in name


def validate_zip(archive: zipfile.ZipFile) -> str | None:
    items = archive.infolist()
    if len(items) > 10000 or sum(item.file_size for item in items) > MAX_EXPANDED:
        return "Archive expansion limit exceeded."
    for item in items:
        if item.flag_bits & 1:
            return "This archive is password-protected."
        if not safe_name(item.filename) or stat.S_ISLNK(item.external_attr >> 16):
            return "Archive contains an unsafe member."
        if item.file_size > MAX_MEMBER or item.file_size > max(1, item.compress_size) * 200:
            return "Archive member expansion limit exceeded."
    return None


def read_archive(stream: BinaryIO, arguments: dict[str, Any]) -> dict[str, Any]:
    member = arguments.get("member")
    if member is not None and not safe_name(str(member)):
        return unavailable("archive", "Unsafe archive member name.")
    if zipfile.is_zipfile(stream):
        stream.seek(0)
        with zipfile.ZipFile(stream) as archive:
            problem = validate_zip(archive)
            if problem:
                return unavailable("archive", problem)
            if member is None:
                rows = [f"{item.filename}\t{item.file_size} bytes" for item in archive.infolist()]
                return paginate("archive", "\n".join(rows), arguments)
            info = archive.getinfo(member)
            if info.is_dir():
                return unavailable("archive", "Member is a directory.")
            return member_text(archive.read(info), arguments)
    stream.seek(0)
    rows = []
    expanded = 0
    with tarfile.open(fileobj=stream, mode="r|*") as archive:
        for index, item in enumerate(archive):
            expanded += item.size
            if index >= 10000 or expanded > MAX_EXPANDED or item.size > MAX_MEMBER:
                return unavailable("archive", "Archive expansion limit exceeded.")
            if not safe_name(item.name) or not (item.isfile() or item.isdir()):
                return unavailable("archive", "Archive contains an unsafe member.")
            if item.name == member:
                handle = archive.extractfile(item)
                if handle is None:
                    return unavailable("archive", "Member is not a regular file.")
                with handle:
                    return member_text(handle.read(MAX_MEMBER + 1), arguments)
            rows.append(f"{item.name}\t{item.size} bytes")
    if member is not None:
        return unavailable("archive", "Archive member not found.")
    return paginate("archive", "\n".join(rows), arguments)


def member_text(raw: bytes, arguments: dict[str, Any]) -> dict[str, Any]:
    from agent_host.adapters.tools.files.read.text import read_text
    result = read_text(io.BytesIO(raw), arguments)
    result["kind"] = "archive"
    if "next" in result:
        result["next"]["member"] = arguments.get("member")
    return result
