"""Bounded local scanner with the historical traversal priorities and exclusion rules."""

import asyncio
import os
import re
import stat
import threading
import time
from collections.abc import Callable, Sequence
from dataclasses import dataclass
from pathlib import Path
from typing import Any

from agent_host.adapters.tools._path_security import default_blocked_set, normalize_user_path
from agent_host.adapters.tools.files.protected import cloud_relative
from agent_host.adapters.tools.files.io import open_regular, stat_nofollow, walk_directory
from agent_host.adapters.tools.files.query import NO_MATCH, QueryMatcher, content_snippet
from agent_host.contracts.types.result import Success
from agent_host.contracts.ports.roots import BlockedSet

# st_flags bit for a file whose data is not on disk (evicted by iCloud/File Provider).
# Opening and reading it downloads the whole file and blocks; never read one.
SF_DATALESS = 0x40000000
# Content is matched only in local plain-text files; Spotlight covers indexed formats.
CONTENT_TYPES = frozenset({
    "txt", "md", "markdown", "csv", "tsv", "log", "py", "swift", "js", "ts", "jsx", "tsx",
    "json", "yaml", "yml", "toml", "xml", "html", "htm", "sh", "bash", "zsh", "c", "h",
    "cpp", "rs", "go", "java", "css", "sql", "ini", "cfg", "tex", "rst", "srt", "vtt",
    "org", "rtf",
})
_HEAD_BYTES = 65536
_CONTENT_BUDGET = 4 * 1024 * 1024


# Live scan threads (running, or abandoned after their caller's deadline while a
# read or folder listing hangs). Bounded so a stuck mount cannot pile up threads
# and descriptors: at the cap, no scan thread starts and find uses Spotlight only.
MAX_SCAN_THREADS = 8
_LIVE = [0]
_LIVE_LOCK = threading.Lock()
SCAN_SKIPPED_NOTE = (
    "Folder scan skipped: earlier scans are still stuck on a slow or unreachable "
    "folder; showing Spotlight results only."
)


def _live_scan_count() -> int:
    with _LIVE_LOCK:
        return _LIVE[0]


def _reserve_scan_slot() -> bool:
    with _LIVE_LOCK:
        if _LIVE[0] >= MAX_SCAN_THREADS:
            return False
        _LIVE[0] += 1
        return True


def _release_scan_slot() -> None:
    with _LIVE_LOCK:
        _LIVE[0] -= 1


@dataclass(frozen=True)
class ScanHit:
    path: Path
    snippet: str = ""
    content_match: bool = False


class ScanResult(list[ScanHit]):
    """The hits of one query, with that query's own note (never shared state)."""

    def __init__(self, hits: list[ScanHit] | None = None, note: str = "") -> None:
        super().__init__(hits or [])
        self.note = note


def _read_head(path: Path, size: int) -> bytes:
    """Read the start of one local regular file without following links."""
    with open_regular(path) as handle:
        opened = os.fstat(handle.fileno())
        # Re-check on the opened inode: the file may have been evicted meanwhile.
        if not stat.S_ISREG(opened.st_mode) or getattr(opened, "st_flags", 0) & SF_DATALESS:
            return b""
        return handle.read(size)


def _stat_file(path: str) -> os.stat_result:
    return stat_nofollow(Path(path))


class FileScanner:
    def __init__(
        self,
        roots: Sequence[Path],
        *,
        max_entries: int = 20000,
        deadline_seconds: float = 2.0,
        lstat: Callable[[str], Any] = _stat_file,
        read_head: Callable[[Path, int], bytes] = _read_head,
        home: Path | None = None,
        blocked: BlockedSet | None = None,
    ):
        self._blocked = blocked if blocked is not None else default_blocked_set()
        self._allowed_roots = tuple(root.resolve() for root in roots)
        self._home = (home if home is not None else Path.home()).expanduser().resolve()
        self._max_entries = max_entries
        self._deadline = deadline_seconds
        self._lstat = lstat
        self._read_head = read_head

    async def query(self, text: str, *, limit: int, include_hidden: bool) -> ScanResult:
        """Hits found within the deadline, however long a read or listing blocks.

        The scan runs on its own daemon thread, never the loop's default executor
        (asyncio.run joins that on shutdown). A scan still running at the deadline is
        abandoned: it stops before its next file and finishes in the background. At
        most MAX_SCAN_THREADS scan threads exist; at the cap the scan is skipped.
        """
        if not _reserve_scan_slot():
            return ScanResult([], SCAN_SKIPPED_NOTE)
        hits: list[ScanHit] = []
        stop = threading.Event()
        loop = asyncio.get_running_loop()
        done = asyncio.Event()

        def notify() -> None:
            try:
                loop.call_soon_threadsafe(done.set)
            except RuntimeError:
                pass  # The caller's loop is already closed; nobody is waiting.

        def run() -> None:
            try:
                self._scan(text, limit, include_hidden, hits, stop)
            except Exception:
                pass  # Partial hits are still returned; errors never escape a thread.
            finally:
                _release_scan_slot()
                notify()

        try:
            threading.Thread(target=run, name="files-scan", daemon=True).start()
        except RuntimeError:
            _release_scan_slot()
            return ScanResult([], SCAN_SKIPPED_NOTE)
        try:
            await asyncio.wait_for(done.wait(), self._deadline + 0.2)
        except TimeoutError:
            pass
        finally:
            stop.set()
        return ScanResult(list(hits))

    def _scan(
        self, text: str, limit: int, include_hidden: bool, hits: list[ScanHit],
        stop: threading.Event,
    ) -> None:
        matcher = QueryMatcher(text)
        tokens = matcher.tokens
        if not tokens:
            return
        visited: set[str] = set()
        deadline = time.monotonic() + self._deadline

        def expired() -> bool:
            return stop.is_set() or time.monotonic() >= deadline

        scanned = 0
        budget = _CONTENT_BUDGET
        for root in self._allowed_roots:
            if not self._traversable(root):
                continue
            root_text = str(root)
            for target, skip in self._ordered_walk_targets(root):
                if not self._traversable(target):
                    continue
                for current, dirs, files, directory in walk_directory(target):
                    if expired():
                        return
                    parent = Path(current)
                    dirs[:] = sorted(
                        (d for d in dirs if (include_hidden or not d.startswith("."))
                         and not (parent == target and d in skip)
                         and not self._path_is_excluded(parent / d)
                         and self._traversable(parent / d)
                         and not (parent / d).is_symlink()),
                        key=lambda d: self._directory_sort_key(
                            d, query_tokens=tokens, folder_hints=set()
                        ),
                    )
                    # The walk starts at resolved roots and never enters a linked
                    # folder, so `current` is canonical; only file links need resolving.
                    relative = os.path.relpath(current, root_text)
                    relative = "" if relative == "." else relative
                    at_root = current == root_text
                    for name in files:
                        if scanned >= self._max_entries or expired():
                            return
                        scanned += 1
                        if not include_hidden and name.startswith("."):
                            continue
                        if self._file_name_is_noisy(name, at_root=at_root):
                            continue
                        full = os.path.join(current, name)
                        if self._blocked.match(full) is not None:
                            continue
                        try:
                            # Reuse the held walk directory for ordinary entries.
                            # Reopening every ancestor per file exhausts the scan
                            # deadline on large trees; this is also race-safe.
                            status = (os.stat(name, dir_fd=directory, follow_symlinks=False)
                                      if self._lstat is _stat_file else self._lstat(full))
                        except OSError:
                            continue
                        match_name_text, match_parent = name, relative
                        if stat.S_ISLNK(status.st_mode):
                            checked = normalize_user_path(
                                full, allowed_roots=self._allowed_roots, must_exist=True,
                                blocked=self._blocked,
                            )
                            if not isinstance(checked, Success):
                                continue
                            if self._path_is_excluded(checked.value):
                                continue
                            full = str(checked.value)
                            try:
                                status = self._lstat(full)
                            except OSError:
                                continue
                            match_name_text = checked.value.name
                            match_parent = self._relative_parent(checked.value)
                        if full in visited or not stat.S_ISREG(status.st_mode):
                            continue
                        visited.add(full)
                        matched = matcher.match(match_name_text, match_parent)
                        snippet = ""
                        if (
                            matched is NO_MATCH
                            and budget > 0
                            and match_name_text.rpartition(".")[2].lower() in CONTENT_TYPES
                            and "." in match_name_text
                            and not getattr(status, "st_flags", 0) & SF_DATALESS
                            and status.st_size > 0
                            and not expired()
                        ):
                            try:
                                raw = self._read_head(Path(full), min(_HEAD_BYTES, budget))
                            except OSError:
                                continue
                            budget -= len(raw)
                            if raw and b"\0" not in raw:
                                content = raw.decode("utf-8", errors="replace")
                                snippet = content_snippet(tokens, content)
                        if matched is not NO_MATCH or snippet:
                            hits.append(ScanHit(Path(full), snippet, bool(snippet)))
                            if len(hits) >= limit:
                                return

    @classmethod
    def _file_name_is_noisy(cls, name: str, *, at_root: bool) -> bool:
        """File-level exclusions; every folder above was already checked when walked."""
        lowered = name.lower()
        if lowered in cls._NOISY_COMPONENTS or (at_root and name in cls._EXCLUDED_TOP_LEVEL_DIRS):
            return True
        if any(lowered.endswith(suffix) for suffix in cls._NOISY_SUFFIXES):
            return True
        return any(pattern.search(lowered) for pattern in cls._NOISY_FILENAME_PATTERNS)

    def _relative_parent(self, path: Path) -> str:
        for root in self._allowed_roots:
            if path.is_relative_to(root):
                relative = str(path.parent.relative_to(root))
                return "" if relative == "." else relative
        return str(path.parent)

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

    #: Rulings 83h and 84c addendum: iCloud Drive and the inside of each CloudStorage
    #: provider folder are searched (``protected.cloud_relative``); the rest of
    #: ~/Library (other apps' iCloud containers, the bare CloudStorage level) is not.
    _ICLOUD_DRIVE: tuple[str, ...] = ("Mobile Documents", "com~apple~CloudDocs")
    _CLOUD_STORAGE: str = "CloudStorage"

    def _is_excluded_relative_path(self, relative: Path) -> bool:
        if not relative.parts:
            return False
        if relative.parts[0] in self._EXCLUDED_TOP_LEVEL_DIRS and not (
            relative.parts[0] == "Library"
            and cloud_relative([part.lower() for part in relative.parts])
        ):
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
        if any(part in cls._NOISY_COMPONENTS and not (
            part == "library" and cloud_relative(parts[index:])
        ) for index, part in enumerate(parts)):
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
        home = self._home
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
            if not self._traversable(candidate):
                continue
            if not candidate.exists() or not candidate.is_dir():
                continue
            if not self._path_within_allowed_roots(candidate):
                continue
            if self._path_is_excluded(candidate):
                continue
            prioritized_targets.append((candidate, set()))
            skipped_names.add(dir_name)

        prioritized_targets.append((root, skipped_names))
        return prioritized_targets + self._cloud_targets()

    def _cloud_targets(self) -> list[tuple[Path, set[str]]]:
        """Rulings 83h and 84c addendum: the iCloud Drive folder
        (``~/Library/Mobile Documents/com~apple~CloudDocs``) and each provider folder of
        ``~/Library/CloudStorage``, walked on their own (the walk of home never enters
        ``Library``), and only when each resolves to exactly that place inside the
        allowed folders: a ``Library``, ``CloudStorage`` or provider folder that is (or
        sits under) a symlink adds nothing. Other apps' iCloud containers and files
        loose in ``CloudStorage`` are never walked."""
        library = self._home / "Library"
        candidates = [library.joinpath(*self._ICLOUD_DRIVE)]
        storage = library / self._CLOUD_STORAGE
        if Path(os.path.realpath(storage)) == storage:
            try:
                providers = sorted(os.listdir(storage))
            except OSError:
                providers = []
            candidates += [storage / name for name in providers if not name.startswith(".")]
        targets: list[tuple[Path, set[str]]] = []
        for expected in candidates:
            resolved = Path(os.path.realpath(expected))
            if resolved != expected or not resolved.is_dir():
                continue
            # A provider folder itself is not "inside" one (``cloud_relative``), so judge the
            # target by an entry directly inside it; the walk checks everything below.
            if (self._path_within_allowed_roots(resolved)
                    and self._blocked.match(str(resolved / "entry")) is None
                    and not self._path_is_excluded(resolved / "entry")):
                targets.append((resolved, set()))
        return targets

    def _traversable(self, path: Path) -> bool:
        # A-21: provider roots themselves are Library, but their contents are
        # ordinary files. Never grant this exception to another blocked entry.
        return (self._blocked.match(str(path)) is None
                or self._blocked.match(str(path / "entry")) is None)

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
