"""The skill library: global skills in ``~/.aiagent/skills`` plus each granted folder's
``.aiagent/skills``.

Reads go through ``read_skill_file`` anchored at the real root (the home folder or the granted
folder), so every component of ``.aiagent/skills/<name>/<file>`` is opened with ``O_NOFOLLOW``:
replacing ``.aiagent`` with a link after a scan can't redirect a read.
"""

from __future__ import annotations

import hashlib
import os
import time
from collections.abc import Callable, Sequence
from pathlib import Path

from agent_host.adapters.skills.fs import (
    ScannedSkill, SkillPathError, read_skill_file, scan_skills_dir,
)
from agent_host.contracts.types.skills import (
    MAX_FILE_BYTES, SkillMeta, SkillRecord, SkillScope, StagedSkill,
)

_DUPLICATE = "Another skill already uses this name."


def project_key_prefix(real_root: str) -> str:
    return "project:" + hashlib.sha256(real_root.encode("utf-8")).hexdigest()[:16]


class FileSkillLibrary:
    def __init__(self, global_dir: Path, project_roots: Callable[[], Sequence[Path]], *,
                 cache_ttl_s: float = 2.0, clock: Callable[[], float] = time.monotonic) -> None:
        self._global_dir = global_dir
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
        records = self._scan_all()
        self._cached = (now, records)
        return list(records)

    def invalidate(self) -> None:
        self._cached = None

    def _scan_all(self) -> list[SkillRecord]:
        records: list[SkillRecord] = []
        locations: dict[str, tuple[str, str]] = {}
        seen: set[str] = set()
        aiagent = self._global_dir.parent
        global_anchor = os.path.realpath(aiagent.parent)
        prefix = f"{aiagent.name}/{self._global_dir.name}/"
        for scanned in scan_skills_dir(self._global_dir, guard=(aiagent,)):
            record = self._record(scanned, "global", SkillScope.GLOBAL, "Global", seen)
            records.append(record)
            locations[record.meta.key] = (global_anchor, prefix + scanned.name + "/")
        for root in self._project_roots():
            real_root = os.path.realpath(root)
            base = Path(real_root) / ".aiagent"
            label = Path(real_root).name or real_root
            for scanned in scan_skills_dir(base / "skills", guard=(base,)):
                record = self._record(scanned, project_key_prefix(real_root),
                                      SkillScope.PROJECT, label, seen)
                if record.meta.key in locations:
                    continue  # the same granted folder listed twice
                records.append(record)
                locations[record.meta.key] = (real_root, f".aiagent/skills/{scanned.name}/")
        self._locations = locations
        return records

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
        records = self._scan_all()
        self._cached = (self._clock(), records)
        return next((record for record in records if record.meta.key == meta.key), None)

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

    # ---- changes (Task 6) -----------------------------------------------------------

    def install(self, staged: StagedSkill, *, replace: bool) -> SkillMeta:
        raise NotImplementedError

    def trash(self, meta: SkillMeta) -> None:
        raise NotImplementedError

    def export_zip(self, meta: SkillMeta) -> bytes:
        raise NotImplementedError
