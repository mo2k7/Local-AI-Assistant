"""Skill zips: safe unpacking for import, deterministic packing for export.

Nothing is ever extracted to disk here: entries are checked and read into memory with byte
caps (``extractall`` is never used), so a hostile archive can't write outside a folder, plant a
link or exhaust the disk. Installing staged bytes is the library's job.
"""

from __future__ import annotations

import io
import posixpath
import stat
import zipfile
from collections.abc import Mapping

from agent_host.adapters.skills.frontmatter import SkillFormatError, parse_skill_md
from agent_host.contracts.ports.skills import SkillImportError
from agent_host.contracts.types.skills import (
    MAX_DEPTH, MAX_FILE_BYTES, MAX_FILES, MAX_SKILL_BYTES, MAX_SKILL_MD_BYTES, StagedSkill,
)

MAX_ZIP_BYTES = 8 * 1024 * 1024
_SKIPPED_PREFIXES = ("__MACOSX/",)
_SKIPPED_NAMES = frozenset({".DS_Store"})


def safe_rel(name: str) -> str:
    """A relative path inside a skill: no absolute paths, ``..``, backslashes or drive names."""
    if (not name or name.startswith("/") or "\\" in name or "\x00" in name
            or any(ord(char) < 32 for char in name)):
        raise SkillImportError(f"Unsafe file name in the skill: {name[:80]!r}")
    parts = name.split("/")
    if any(part in {"", ".", ".."} or ":" in part for part in parts):
        raise SkillImportError(f"Unsafe file name in the skill: {name[:80]!r}")
    if len(parts) - 1 > MAX_DEPTH:
        raise SkillImportError(f"Folders nest too deep (more than {MAX_DEPTH}).")
    return name


def stage_files(files: Mapping[str, bytes], source: str) -> StagedSkill:
    """Check a set of skill files and parse its SKILL.md; nothing touches the disk."""
    if "SKILL.md" not in files:
        raise SkillImportError("The skill has no SKILL.md at its top level.")
    if len(files) > MAX_FILES:
        raise SkillImportError(f"A skill can hold at most {MAX_FILES} files.")
    total = 0
    for rel, data in files.items():
        safe_rel(rel)
        limit = MAX_SKILL_MD_BYTES if rel == "SKILL.md" else MAX_FILE_BYTES
        if len(data) > limit:
            raise SkillImportError(f"{rel} is larger than {limit // 1024} KB.")
        total += len(data)
    if total > MAX_SKILL_BYTES:
        raise SkillImportError("A skill can hold at most 4 MB.")
    try:
        front, _ = parse_skill_md(files["SKILL.md"].decode("utf-8"))
    except UnicodeDecodeError:
        raise SkillImportError("SKILL.md isn't UTF-8 text.") from None
    except SkillFormatError as error:
        raise SkillImportError(str(error)) from None
    return StagedSkill(name=front.name, frontmatter=front,
                       files=dict(sorted(files.items())), source=source)


def unpack_skill_zip(data: bytes) -> StagedSkill:
    if len(data) > MAX_ZIP_BYTES:
        raise SkillImportError("That zip is larger than 8 MB.")
    try:
        archive = zipfile.ZipFile(io.BytesIO(data))
    except (zipfile.BadZipFile, ValueError, OSError):
        raise SkillImportError("That isn't a zip file.") from None
    entries: dict[str, bytes] = {}
    total = 0
    try:
        with archive:
            infos = archive.infolist()
            if len(infos) > MAX_FILES * 4:
                raise SkillImportError(f"A skill can hold at most {MAX_FILES} files.")
            for info in infos:
                name = info.filename
                if name.startswith(_SKIPPED_PREFIXES) or \
                        posixpath.basename(name.rstrip("/")) in _SKIPPED_NAMES:
                    continue
                if info.flag_bits & 0x1:
                    raise SkillImportError("Encrypted zips can't be imported.")
                mode = info.external_attr >> 16
                if stat.S_ISLNK(mode):
                    raise SkillImportError("Skills can't contain links.")
                if info.is_dir():
                    safe_rel(name.rstrip("/"))
                    continue
                # Many zips store only permission bits (no file type): those are regular
                # files. A type that is present must be "regular".
                if stat.S_IFMT(mode) not in (0, stat.S_IFREG):
                    raise SkillImportError(f"{name[:80]} isn't a regular file.")
                rel = safe_rel(name)
                if info.file_size > MAX_FILE_BYTES:
                    raise SkillImportError(f"{rel} is larger than {MAX_FILE_BYTES // 1024} KB.")
                total += info.file_size
                if total > MAX_SKILL_BYTES:
                    raise SkillImportError("A skill can hold at most 4 MB.")
                with archive.open(info) as handle:
                    blob = handle.read(MAX_FILE_BYTES + 1)
                if len(blob) > MAX_FILE_BYTES:
                    raise SkillImportError(f"{rel} is larger than {MAX_FILE_BYTES // 1024} KB.")
                if rel in entries:
                    raise SkillImportError(f"{rel} appears twice in the zip.")
                entries[rel] = blob
                if len(entries) > MAX_FILES:
                    raise SkillImportError(f"A skill can hold at most {MAX_FILES} files.")
    except (zipfile.BadZipFile, zipfile.LargeZipFile, OSError, EOFError, NotImplementedError):
        raise SkillImportError("The zip is damaged or uses an unsupported format.") from None
    if "SKILL.md" not in entries and entries:
        tops = {rel.split("/", 1)[0] for rel in entries}
        if len(tops) == 1 and all("/" in rel for rel in entries):
            top = tops.pop()
            entries = {rel[len(top) + 1:]: blob for rel, blob in entries.items()}
    return stage_files(entries, "zip")


def pack_skill_zip(name: str, blobs: Mapping[str, bytes]) -> bytes:
    """``<name>/<file>`` entries in path order with fixed dates and modes: the same skill
    always exports to the same bytes."""
    buffer = io.BytesIO()
    with zipfile.ZipFile(buffer, "w", zipfile.ZIP_DEFLATED) as archive:
        for rel in sorted(blobs):
            info = zipfile.ZipInfo(f"{name}/{rel}", date_time=(1980, 1, 1, 0, 0, 0))
            info.external_attr = 0o100644 << 16
            info.compress_type = zipfile.ZIP_DEFLATED
            archive.writestr(info, blobs[rel])
    return buffer.getvalue()
