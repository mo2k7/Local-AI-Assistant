"""The skill library: global skills in ``~/.aiagent/skills`` plus each granted folder's
``.aiagent/skills``.

Reads go through ``read_skill_file`` anchored at the real root (the home folder or the granted
folder), so every component of ``.aiagent/skills/<name>/<file>`` is opened with ``O_NOFOLLOW``:
replacing ``.aiagent`` with a link after a scan can't redirect a read.
"""

from __future__ import annotations

import hashlib
import os
import secrets
import shutil
import time
from collections.abc import Callable, Mapping, Sequence
from pathlib import Path

from agent_host.adapters.skills.archive import pack_skill_zip, safe_rel, unpack_skill_zip
from agent_host.contracts.ports.skills import SkillImportError
from agent_host.adapters.skills.fs import (
    ScannedSkill, SkillPathError, read_skill_file, scan_skills_dir,
)
from agent_host.contracts.types.skills import (
    MAX_FILE_BYTES, SkillMeta, SkillRecord, SkillScope, SkillSnapshot, StagedSkill,
)

_DUPLICATE = "Another skill already uses this name."


def project_key_prefix(real_root: str) -> str:
    return "project:" + hashlib.sha256(real_root.encode("utf-8")).hexdigest()[:16]


class FileSkillLibrary:
    def __init__(self, global_dir: Path, project_roots: Callable[[], Sequence[Path]], *,
                 cache_ttl_s: float = 2.0, clock: Callable[[], float] = time.monotonic,
                 trash_dir: Path | None = None) -> None:
        self._global_dir = global_dir
        self._trash_dir = trash_dir if trash_dir is not None else Path.home() / ".Trash"
        self._project_roots = project_roots
        self._ttl, self._clock = cache_ttl_s, clock
        self._cached: tuple[float, list[SkillRecord]] | None = None
        # key → (real anchor root, "<.aiagent>/skills/<name>/" prefix under it)
        self._locations: dict[str, tuple[str, str]] = {}

    # ---- scanning -------------------------------------------------------------------

    def records(self) -> list[SkillRecord]:
        now = self._clock()
        if self._cached is not None and now - self._cached[0] < self._ttl:
            return list(self._cached[1])
        records, _ = self._scan_all()
        self._cached = (now, records)
        return list(records)

    def invalidate(self) -> None:
        self._cached = None

    def _scan_all(self, keep_bytes_for: str | None = None
                  ) -> tuple[list[SkillRecord], dict[str, Mapping[str, bytes]]]:
        records: list[SkillRecord] = []
        blobs: dict[str, Mapping[str, bytes]] = {}
        locations: dict[str, tuple[str, str]] = {}
        seen: set[str] = set()
        aiagent = self._global_dir.parent
        global_anchor = os.path.realpath(aiagent.parent)
        prefix = f"{aiagent.name}/{self._global_dir.name}/"
        for scanned in scan_skills_dir(self._global_dir, guard=(aiagent,),
                                       keep_bytes_for=keep_bytes_for):
            record = self._record(scanned, "global", SkillScope.GLOBAL, "Global", seen)
            records.append(record)
            blobs[record.meta.key] = scanned.blobs
            locations[record.meta.key] = (global_anchor, prefix + scanned.name + "/")
        for root in self._project_roots():
            real_root = os.path.realpath(root)
            base = Path(real_root) / ".aiagent"
            label = Path(real_root).name or real_root
            for scanned in scan_skills_dir(base / "skills", guard=(base,),
                                           keep_bytes_for=keep_bytes_for):
                record = self._record(scanned, project_key_prefix(real_root),
                                      SkillScope.PROJECT, label, seen)
                if record.meta.key in locations:
                    continue  # the same granted folder listed twice
                records.append(record)
                blobs[record.meta.key] = scanned.blobs
                locations[record.meta.key] = (real_root, f".aiagent/skills/{scanned.name}/")
        self._locations = locations
        return records, blobs

    @staticmethod
    def _record(scanned: ScannedSkill, key_prefix: str, scope: SkillScope, label: str,
                seen: set[str]) -> SkillRecord:
        front = scanned.frontmatter
        meta = SkillMeta(
            key=f"{key_prefix}:{scanned.name}", name=scanned.name,
            description=front.description if front else "",
            modes=front.modes if front else (), scope=scope, folder=scanned.folder,
            root_label=label, content_hash=scanned.content_hash, files=scanned.files,
            has_scripts=any(rel.startswith("scripts/") for rel in scanned.files),
        )
        problem = scanned.problem
        if problem is None and scanned.name in seen:
            problem = _DUPLICATE
        seen.add(scanned.name)
        return SkillRecord(meta=meta, body=scanned.body if problem is None else "",
                           problem=problem, file_digests=dict(scanned.file_digests))

    def rescan(self, meta: SkillMeta) -> SkillRecord | None:
        """A fresh full scan (same guards, same duplicate check); this skill's record."""
        records, _ = self._scan_all()
        self._cached = (self._clock(), records)
        return next((record for record in records if record.meta.key == meta.key), None)

    def snapshot(self, meta: SkillMeta) -> SkillSnapshot | None:
        """A fresh anchored scan that keeps this skill's hashed bytes: no second read."""
        records, blobs = self._scan_all(keep_bytes_for=meta.name)
        self._cached = (self._clock(), records)
        record = next((r for r in records if r.meta.key == meta.key), None)
        if record is None:
            return None
        return SkillSnapshot(record=record, blobs=dict(blobs.get(meta.key, {})))

    # ---- reads ----------------------------------------------------------------------

    def read_file(self, meta: SkillMeta, rel: str) -> bytes:
        location = self._locations.get(meta.key)
        if location is None:
            self.rescan(meta)
            location = self._locations.get(meta.key)
        if location is None:  # fail closed: never read from a path the scan didn't anchor
            raise SkillPathError("That skill is no longer in the library.")
        anchor, prefix = location
        return read_skill_file(Path(anchor), prefix + rel, max_bytes=MAX_FILE_BYTES)

    # ---- import, export, remove --------------------------------------------------------

    def stage_zip(self, data: bytes) -> StagedSkill:
        return unpack_skill_zip(data)

    def export_zip(self, meta: SkillMeta) -> bytes:
        snapshot = self.snapshot(meta)
        if snapshot is None:
            raise SkillImportError("That skill is no longer in the library.")
        return pack_skill_zip(meta.name, snapshot.blobs)

    def _real_dir_or_absent(self, path: Path) -> None:
        if path.is_symlink() or (path.exists() and not path.is_dir()):
            raise SkillImportError(f"{path} isn't a normal folder, so skills can't be saved.")

    def install(self, staged: StagedSkill, *, replace: bool) -> SkillMeta:
        """Write the staged files into a hidden temp folder (0700/0600, no exec bits, never
        through a link), then rename it into place; an existing skill goes to the Trash."""
        aiagent = self._global_dir.parent
        for folder in (aiagent, self._global_dir):
            self._real_dir_or_absent(folder)
            folder.mkdir(mode=0o700, parents=True, exist_ok=True)
        target = self._global_dir / staged.name
        if (target.exists() or target.is_symlink()) and not replace:
            raise SkillImportError(f'A skill named "{staged.name}" already exists.')
        temp = self._global_dir / f".import-{secrets.token_hex(8)}"
        os.mkdir(temp, 0o700)
        try:
            for rel, data in staged.files.items():
                path = temp.joinpath(*safe_rel(rel).split("/"))
                os.makedirs(path.parent, mode=0o700, exist_ok=True)
                descriptor = os.open(path, os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW,
                                     0o600)
                with os.fdopen(descriptor, "wb") as handle:
                    handle.write(data)
            if target.exists() or target.is_symlink():
                self._to_trash(target)
            os.rename(temp, target)
        except BaseException:
            shutil.rmtree(temp, ignore_errors=True)
            raise
        self.invalidate()
        meta = next((r.meta for r in self.records() if r.meta.key == f"global:{staged.name}"),
                    None)
        if meta is None:
            raise SkillImportError("The skill was saved but can't be read back.")
        return meta

    def trash(self, meta: SkillMeta) -> None:
        folder = Path(meta.folder)
        if (meta.scope is not SkillScope.GLOBAL or folder.is_symlink()
                or os.path.realpath(folder.parent) != os.path.realpath(self._global_dir)
                or folder.name != meta.name):
            raise SkillImportError("Only skills in ~/.aiagent/skills can be removed here.")
        self._to_trash(folder)
        self.invalidate()

    def _to_trash(self, path: Path) -> None:
        """Move to the Trash (never a hard delete), keeping both if the name is taken."""
        self._trash_dir.mkdir(mode=0o700, parents=True, exist_ok=True)
        destination = self._trash_dir / path.name
        if destination.exists() or destination.is_symlink():
            destination = self._trash_dir / f"{path.name} {time.strftime('%Y-%m-%d %H.%M.%S')}"
            suffix = 2
            while destination.exists():
                destination = destination.with_name(f"{destination.name} {suffix}")
                suffix += 1
        try:
            os.rename(path, destination)
        except OSError:
            shutil.move(str(path), str(destination))
