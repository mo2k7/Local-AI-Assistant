"""Confined access to skill folders.

Every read walks the path one component at a time with ``O_NOFOLLOW`` relative to the folder's
own descriptor, so a link anywhere (the folder, a directory, the file) or a ``..`` can never
leave the skill. Scans use ``lstat`` only and turn anything unusual (a link, a pipe, too many or
too large files, too deep) into a problem the owner sees, never an exception.
"""

from __future__ import annotations

import hashlib
import os
import stat
from collections.abc import Mapping, Sequence
from dataclasses import dataclass, field
from pathlib import Path

from agent_host.adapters.skills.frontmatter import SkillFormatError, parse_skill_md
from agent_host.contracts.ports.skills import SkillFileError
from agent_host.contracts.types.skills import (
    MAX_DEPTH,
    MAX_FILES,
    MAX_SKILL_BYTES,
    MAX_SKILL_MD_BYTES,
    SkillFrontmatter,
)

SKILL_MD = "SKILL.md"
_IGNORED_NAMES = frozenset({".DS_Store"})


class SkillPathError(SkillFileError):
    """The path isn't a regular file inside the skill folder. Safe to show the model."""


@dataclass(frozen=True)
class ScannedSkill:
    folder: str
    name: str                              # the folder's name
    frontmatter: SkillFrontmatter | None
    body: str
    files: tuple[str, ...]
    content_hash: str
    problem: str | None
    file_digests: Mapping[str, str] = field(default_factory=dict)  # rel → sha256 of its bytes
    blobs: Mapping[str, bytes] = field(default_factory=dict)  # the hashed bytes (keep_bytes)


def _components(rel: str) -> list[str]:
    if not rel or "\x00" in rel or "\\" in rel or rel.startswith("/"):
        raise SkillPathError("Use a path from the skill's file list.")
    parts = rel.split("/")
    if any(part in {"", ".", ".."} for part in parts):
        raise SkillPathError("Use a path from the skill's file list.")
    return parts


def read_skill_file(folder: Path, rel: str, *, max_bytes: int) -> bytes:
    """Bytes of ``folder/rel``, never following a link and never leaving ``folder``."""
    parts = _components(rel)
    descriptors: list[int] = []
    try:
        try:
            descriptors.append(os.open(folder, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW))
            for part in parts[:-1]:
                descriptors.append(os.open(part, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW,
                                           dir_fd=descriptors[-1]))
            descriptors.append(os.open(parts[-1], os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK,
                                       dir_fd=descriptors[-1]))
        except OSError:
            raise SkillPathError(f"{rel} isn't a file in this skill.") from None
        info = os.fstat(descriptors[-1])
        if not stat.S_ISREG(info.st_mode):
            raise SkillPathError(f"{rel} isn't a regular file.")
        if info.st_nlink != 1:  # a hard link could be any file on the volume
            raise SkillPathError(f"{rel} is a hard link, which skills can't use.")
        if info.st_size > max_bytes:
            raise SkillPathError(f"{rel} is larger than {max_bytes // 1024} KB.")
        chunks: list[bytes] = []
        remaining = max_bytes + 1
        while remaining > 0 and (chunk := os.read(descriptors[-1], min(65536, remaining))):
            chunks.append(chunk)
            remaining -= len(chunk)
        data = b"".join(chunks)
        if len(data) > max_bytes:
            raise SkillPathError(f"{rel} is larger than {max_bytes // 1024} KB.")
        return data
    finally:
        for descriptor in reversed(descriptors):
            os.close(descriptor)


class _ScanProblem(Exception):
    pass


def _walk(folder: Path) -> tuple[list[str], int]:
    files: list[str] = []
    total = 0

    def visit(directory: Path, prefix: str, depth: int) -> None:
        nonlocal total
        with os.scandir(directory) as entries:
            for entry in sorted(entries, key=lambda item: item.name):
                if entry.name in _IGNORED_NAMES:
                    continue
                rel = f"{prefix}{entry.name}"
                info = entry.stat(follow_symlinks=False)
                if stat.S_ISLNK(info.st_mode):
                    raise _ScanProblem(f"Skill folders can't contain links ({rel}).")
                if stat.S_ISDIR(info.st_mode):
                    if depth >= MAX_DEPTH:
                        raise _ScanProblem(f"Folders nest too deep (more than {MAX_DEPTH}).")
                    visit(Path(entry.path), rel + "/", depth + 1)
                elif stat.S_ISREG(info.st_mode):
                    if info.st_nlink != 1:
                        raise _ScanProblem(f"Skill folders can't contain hard links ({rel}).")
                    files.append(rel)
                    total += info.st_size
                    if len(files) > MAX_FILES:
                        raise _ScanProblem(f"A skill can hold at most {MAX_FILES} files.")
                    if total > MAX_SKILL_BYTES:
                        raise _ScanProblem("A skill can hold at most 4 MB.")
                else:
                    raise _ScanProblem(f"{rel} isn't a regular file or folder.")

    visit(folder, "", 0)
    return files, total


def _read_all(folder: Path, files: Sequence[str]) -> dict[str, bytes]:
    """Every file read exactly once, with the running total held to the skill's size cap."""
    blobs: dict[str, bytes] = {}
    budget = MAX_SKILL_BYTES
    for rel in sorted(files):
        data = read_skill_file(folder, rel, max_bytes=budget)
        budget -= len(data)
        blobs[rel] = data
    return blobs


def _hash_blobs(blobs: Mapping[str, bytes]) -> str:
    digest = hashlib.sha256()
    for rel in sorted(blobs):
        data = blobs[rel]
        digest.update(rel.encode("utf-8") + b"\0" + str(len(data)).encode() + b"\0")
        digest.update(data)
    return digest.hexdigest()


def content_hash(folder: Path, files: Sequence[str]) -> str:
    """sha256 over every file's relative path, size and bytes, in sorted path order."""
    return _hash_blobs(_read_all(folder, files))


def scan_skill_folder(folder: Path, *, keep_bytes: bool = False) -> ScannedSkill:
    """Scan one skill folder. Problems are reported, never raised. ``keep_bytes`` returns the
    exact bytes that were hashed (for a review, so nothing is read twice)."""
    name = folder.name

    def failed(problem: str, files: Sequence[str] = ()) -> ScannedSkill:
        return ScannedSkill(str(folder), name, None, "", tuple(files), "", problem)

    try:
        files, _ = _walk(folder)
    except _ScanProblem as problem:
        return failed(str(problem))
    except OSError:
        return failed("The skill folder can't be read.")
    if SKILL_MD not in files:
        return failed("No SKILL.md in this folder.", files)
    # One read per file: the body and the hash come from the very same bytes, so a file
    # swapped mid-scan can't pair new instructions with an approved hash.
    try:
        blobs = _read_all(folder, files)
    except SkillPathError as error:
        return failed(str(error), files)
    if len(blobs[SKILL_MD]) > MAX_SKILL_MD_BYTES:
        return failed("SKILL.md is larger than 64 KB.", files)
    try:
        front, body = parse_skill_md(blobs[SKILL_MD].decode("utf-8"))
    except UnicodeDecodeError:
        return failed("SKILL.md isn't UTF-8 text.", files)
    except SkillFormatError as error:
        return failed(str(error), files)
    digest = _hash_blobs(blobs)
    digests = {rel: hashlib.sha256(data).hexdigest() for rel, data in blobs.items()}
    mismatch = (None if front.name == name
                else f"The name in SKILL.md must match its folder name ({name}).")
    return ScannedSkill(str(folder), name, front, body, tuple(files), digest, mismatch, digests,
                        blobs if keep_bytes else {})


def _is_real_dir(path: Path) -> bool:
    try:
        return stat.S_ISDIR(os.lstat(path).st_mode)
    except OSError:
        return False


def scan_skills_dir(skills_dir: Path, *, guard: Sequence[Path] = (),
                    keep_bytes_for: str | None = None) -> list[ScannedSkill]:
    """Every skill folder directly inside ``skills_dir``, sorted by name.

    ``skills_dir`` and each ``guard`` path (e.g. the ``.aiagent`` folder above it) must be
    real directories, not links; otherwise nothing is listed.
    """
    if not all(_is_real_dir(path) for path in (*guard, skills_dir)):
        return []
    found: list[ScannedSkill] = []
    try:
        with os.scandir(skills_dir) as entries:
            candidates = sorted((entry for entry in entries), key=lambda item: item.name)
    except OSError:
        return []
    for entry in candidates:
        if entry.name.startswith(".") or not entry.is_dir(follow_symlinks=False):
            continue
        found.append(scan_skill_folder(Path(entry.path),
                                       keep_bytes=entry.name == keep_bytes_for))
    return found
