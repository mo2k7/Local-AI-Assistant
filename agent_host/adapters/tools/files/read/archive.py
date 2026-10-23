"""Archive inspection only: never extract members onto the filesystem."""

import bz2
import gzip
import io
import lzma
import stat
import tarfile
import zipfile
from pathlib import PurePosixPath
from collections.abc import Callable
from typing import Any, BinaryIO

from agent_host.adapters.tools.files.read.common import (
    MAX_EXPANDED, MAX_MEMBER, paginate, unavailable,
)


#: Ruling 81b (third addendum): set by the files tool (never by the model) once the
#: owner approved reading a sensitive member on its card.
SENSITIVE_MEMBER_OK = "_sensitive_member_ok"


def _sensitive_gate(entry: str, arguments: dict[str, Any]) -> dict[str, Any] | None:
    """The entry the reader resolved, classified by its normalized name: a sensitive one
    is not read without the owner's approval (the files tool then asks on a card)."""
    from agent_host.adapters.tools.files.sensitive import (
        normalize_member_name,
        sensitive_member_name,
    )

    if arguments.get(SENSITIVE_MEMBER_OK) is True or not sensitive_member_name(entry):
        return None
    shown = normalize_member_name(entry) or entry  # cleaned for display by the card
    return {"kind": "archive", "text": "", "sensitive_member": shown,
            "message": "This member may hold secrets; reading it needs the owner's approval."}


def safe_name(name: str) -> bool:
    path = PurePosixPath(name.replace("\\", "/"))
    return bool(name) and not path.is_absolute() and ".." not in path.parts and "\0" not in name


# Generic archives keep a tight per-member ratio. Office parts are repetitive XML
# (identical paragraphs or cells compress ~250-1000x); they are still bounded by the
# 10 MiB member and 50 MiB total limits and by the worker's memory cap.
ARCHIVE_MAX_RATIO = 200
OFFICE_MAX_RATIO = 2000


def validate_zip(archive: zipfile.ZipFile, *, max_ratio: int = ARCHIVE_MAX_RATIO) -> str | None:
    items = archive.infolist()
    if len(items) > 10000 or sum(item.file_size for item in items) > MAX_EXPANDED:
        return "Archive expansion limit exceeded."
    for item in items:
        if item.flag_bits & 1:
            return "This archive is password-protected."
        if not safe_name(item.filename) or stat.S_ISLNK(item.external_attr >> 16):
            return "Archive contains an unsafe member."
        if item.file_size > MAX_MEMBER or item.file_size > max(1, item.compress_size) * max_ratio:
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
            gated = _sensitive_gate(info.filename, arguments)
            if gated is not None:
                return gated
            return member_text(archive.read(info), arguments)
    stream.seek(0)
    if not _is_tar(stream):
        stream.seek(0)
        return _single_file(stream, arguments)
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
                gated = _sensitive_gate(item.name, arguments)
                if gated is not None:
                    return gated
                handle = archive.extractfile(item)
                if handle is None:
                    return unavailable("archive", "Member is not a regular file.")
                with handle:
                    return member_text(handle.read(MAX_MEMBER + 1), arguments)
            rows.append(f"{item.name}\t{item.size} bytes")
    if member is not None:
        return unavailable("archive", "Archive member not found.")
    return paginate("archive", "\n".join(rows), arguments)


_DECOMPRESSORS: dict[bytes, Callable[[BinaryIO], io.BufferedIOBase]] = {
    b"\x1f\x8b": lambda raw: gzip.GzipFile(fileobj=raw, mode="rb"),
    b"BZh": lambda raw: bz2.BZ2File(raw, mode="rb"),
    b"\xfd7zXZ\x00": lambda raw: lzma.LZMAFile(raw, mode="rb"),
}


def _is_tar(stream: BinaryIO) -> bool:
    try:
        with tarfile.open(fileobj=stream, mode="r|*") as archive:
            archive.next()
        return True
    except (tarfile.TarError, EOFError, OSError, lzma.LZMAError):
        return False


def _single_file(stream: BinaryIO, arguments: dict[str, Any]) -> dict[str, Any]:
    """One compressed file (log.txt.gz, data.csv.bz2, dump.json.xz), never written out."""
    if arguments.get("member") is not None:
        return unavailable("archive", "This compressed file holds one file; omit `member`.")
    head = stream.read(6)
    stream.seek(0)
    opener = next((open_ for magic, open_ in _DECOMPRESSORS.items() if head.startswith(magic)),
                  None)
    if opener is None:
        return unavailable("archive", "Can't read this compressed format.")
    with opener(stream) as decompressed:
        raw = decompressed.read(MAX_MEMBER + 1)
    if len(raw) > MAX_MEMBER:
        return unavailable("archive", "Archive member expansion limit exceeded.")
    return member_text(raw, arguments)


def member_text(raw: bytes, arguments: dict[str, Any]) -> dict[str, Any]:
    from agent_host.adapters.tools.files.read.text import read_text
    result = read_text(io.BytesIO(raw), arguments)
    result["kind"] = "archive"
    if "next" in result and arguments.get("member") is not None:
        result["next"]["member"] = arguments["member"]
    return result
