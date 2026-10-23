"""Bounded local scanner with the historical traversal priorities and exclusion rules."""

import asyncio
import os
import re
import stat
import time
from collections.abc import Sequence
from dataclasses import dataclass
from difflib import SequenceMatcher
from pathlib import Path

from agent_host.adapters.tools._path_security import normalize_user_path
from agent_host.contracts.types.result import Success


@dataclass(frozen=True)
class ScanHit:
    path: Path
    snippet: str = ""
    content_match: bool = False


class FileScanner:
    def __init__(self, roots: Sequence[Path], *, max_entries: int = 20000):
        self._allowed_roots = tuple(root.resolve() for root in roots)
        self._max_entries = max_entries

    async def query(self, text: str, *, limit: int, include_hidden: bool) -> list[ScanHit]:
        return await asyncio.to_thread(self._scan, text, limit, include_hidden)

    def _scan(self, text: str, limit: int, include_hidden: bool) -> list[ScanHit]:
        query = text.casefold()
        hits: list[ScanHit] = []
        visited: set[Path] = set()
        deadline = time.monotonic() + 2.0
        scanned = 0
        content_budget = 4 * 1024 * 1024
        for root in self._allowed_roots:
            for target, skip in self._ordered_walk_targets(root):
                for current, dirs, files in os.walk(target, followlinks=False):
                    parent = Path(current)
                    if time.monotonic() >= deadline:
                        return hits
                    dirs[:] = sorted(
                        (d for d in dirs if (include_hidden or not d.startswith("."))
                         and not (parent == target and d in skip)
                         and not self._path_is_excluded(parent / d)
                         and not (parent / d).is_symlink()),
                        key=lambda d: self._directory_sort_key(
                            d, query_tokens=query.split(), folder_hints=set()
                        ),
                    )
                    for name in files:
                        if scanned >= self._max_entries or time.monotonic() >= deadline:
                            return hits
                        scanned += 1
                        if not include_hidden and name.startswith("."):
                            continue
                        checked = normalize_user_path(
                            str(parent / name), allowed_roots=self._allowed_roots, must_exist=True
                        )
                        if not isinstance(checked, Success):
                            continue
                        path = checked.value
                        if path in visited or self._path_is_excluded(path):
                            continue
                        visited.add(path)
                        try:
                            if not stat.S_ISREG(path.stat().st_mode):
                                continue
                            matched = query in name.casefold()
                            snippet = ""
                            if not matched and content_budget > 0:
                                fd = os.open(path, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
                                with os.fdopen(fd, "rb") as handle:
                                    if not stat.S_ISREG(os.fstat(handle.fileno()).st_mode):
                                        continue
                                    raw = handle.read(min(65536, content_budget))
                                content_budget -= len(raw)
                                if b"\0" not in raw:
                                    content = raw.decode("utf-8", errors="replace")
                                    index = content.casefold().find(query)
                                    if index >= 0:
                                        snippet = content[max(0, index - 60):index + 180]
                            fuzzy = SequenceMatcher(None, query, path.stem.casefold()).ratio() >= .6
                            if matched or snippet or fuzzy:
                                hits.append(ScanHit(path, snippet, bool(snippet)))
                                if len(hits) >= limit:
                                    return hits
                        except OSError:
                            continue
        return hits


    _EXCLUDED_TOP_LEVEL_DIRS: frozenset[str] = frozenset({
        "System",
        "Library",
        "bin",
        "sbin",
        "usr",
        "var",
        "etc",
        "tmp",
        "opt",
        "private",
        "cores",
        "dev",
        "Volumes",
        "home",
        ".Trash",
        ".fseventsd",
        ".vol",
    })

    _HOME_PRIORITY_DIRS: tuple[str, ...] = (
        "Downloads",
        "Desktop",
        "Documents",
        "Pictures",
        "Movies",
        "Music",
    )

    _HOME_PRIORITY_DIRS_LOWER: frozenset[str] = frozenset(
        name.lower() for name in _HOME_PRIORITY_DIRS
    )

    _NOISY_COMPONENTS: frozenset[str] = frozenset({
        ".ds_store", ".fseventsd", ".git", ".hg", ".mypy_cache",
        ".pytest_cache", ".spotlight-v100", ".svn", ".trash",
        "__pycache__", "cache", "caches", "index.spotlightv3",
        "library", "node_modules", "spotlight",
    })

    _NOISY_SUFFIXES: frozenset[str] = frozenset({
        ".photoslibrary",
        ".photolibrary",
    })

    _NOISY_PATH_FRAGMENTS: tuple[str, ...] = (
        "/database/search/spotlight/",
        "/index.spotlightv3/",
        "/spotlight/",
    )

    _NOISY_FILENAME_PATTERNS: tuple[re.Pattern[str], ...] = (
        re.compile(r"live\.\d+\.directorystorefile$", re.IGNORECASE),
        re.compile(r"clientstatesmetafile$", re.IGNORECASE),
    )

    def _path_within_allowed_roots(self, path: Path) -> bool:
        for root in self._allowed_roots:
            if path == root or root in path.parents:
                return True
        return False

    def _is_excluded_relative_path(self, relative: Path) -> bool:
        if not relative.parts:
            return False
        if relative.parts[0] in self._EXCLUDED_TOP_LEVEL_DIRS:
            return True
        return self._path_has_noisy_components(relative)

    def _path_is_excluded(self, path: Path) -> bool:
        if self._path_has_noisy_components(path):
            return True
        for root in self._allowed_roots:
            if path == root or root in path.parents:
                rel = path.relative_to(root)
                return self._is_excluded_relative_path(rel)
        return False

    @classmethod
    def _path_has_noisy_components(cls, path: Path) -> bool:
        parts = [part.lower() for part in path.parts]
        if any(part in cls._NOISY_COMPONENTS for part in parts):
            return True
        if any(
            any(part.endswith(suffix) for suffix in cls._NOISY_SUFFIXES)
            for part in parts
        ):
            return True

        path_lower = str(path).lower()
        if any(fragment in path_lower for fragment in cls._NOISY_PATH_FRAGMENTS):
            return True

        filename_lower = path.name.lower()
        return any(pattern.search(filename_lower) for pattern in cls._NOISY_FILENAME_PATTERNS)

    def _ordered_walk_targets(self, root: Path) -> list[tuple[Path, set[str]]]:
        """Return prioritised walk targets for a root path."""
        home = Path.home().expanduser().resolve(strict=False)
        root_resolved = root.resolve(strict=False)

        if root_resolved == Path("/"):
            targets = self._ordered_walk_targets(home)
            apps = Path("/Applications")
            if apps.exists() and apps.is_dir():
                targets.append((apps, set()))
            return targets

        if root_resolved != home:
            return [(root, set())]

        prioritized_targets: list[tuple[Path, set[str]]] = []
        skipped_names: set[str] = set()
        for dir_name in self._HOME_PRIORITY_DIRS:
            candidate = (root / dir_name).resolve(strict=False)
            if not candidate.exists() or not candidate.is_dir():
                continue
            if not self._path_within_allowed_roots(candidate):
                continue
            if self._path_is_excluded(candidate):
                continue
            prioritized_targets.append((candidate, set()))
            skipped_names.add(dir_name)

        prioritized_targets.append((root, skipped_names))
        return prioritized_targets

    @classmethod
    def _directory_sort_key(
        cls,
        name: str,
        *,
        query_tokens: list[str],
        folder_hints: set[str],
    ) -> tuple[int, str]:
        """Sort directories so likely-relevant locations are visited earlier."""
        lowered = name.lower()
        score = 0
        if lowered in cls._HOME_PRIORITY_DIRS_LOWER:
            score -= 30
        if any(folder in lowered for folder in folder_hints):
            score -= 40
        for token in query_tokens:
            if token in lowered:
                score -= 16 if len(token) >= 4 else 8
        return score, lowered
