"""The scanner never reads evicted iCloud files and honours its deadline (Lane B I6).

On the owner's Mac most of ~/Documents is dataless (SF_DATALESS, evicted by iCloud).
Reading even 64 KiB of such a file downloads the whole file and blocks, and the 2 s
deadline was only checked between files. Content matching is now limited to local
text files, checked before every open, and `query` returns within the deadline.
These tests use seams and temporary trees; they never touch the real ~/Documents.
"""

import asyncio
import os
import stat
import threading
import time
from dataclasses import dataclass
from pathlib import Path

import pytest

from agent_host.adapters.tools.files.scan import SF_DATALESS, FileScanner


@dataclass(frozen=True)
class FakeStat:
    st_mode: int
    st_size: int
    st_mtime: float
    st_flags: int


def _tree(root: Path, count: int, *, suffix: str = ".txt", text: str = "nothing here\n") -> None:
    for index in range(count):
        folder = root / f"folder{index % 10}"
        folder.mkdir(parents=True, exist_ok=True)
        (folder / f"file{index:05}{suffix}").write_text(text)


@pytest.mark.asyncio
async def test_dataless_files_are_never_opened(tmp_path: Path) -> None:
    root = tmp_path / "Documents"
    _tree(root, 200, text="quarterly budget inside\n")
    evicted = {path.resolve() for path in root.rglob("file*") if int(path.stem[4:]) % 2 == 0}
    opened: list[Path] = []

    def fake_lstat(path):
        real = os.lstat(path)
        flags = SF_DATALESS if Path(path) in evicted else 0
        return FakeStat(real.st_mode, real.st_size, real.st_mtime, flags)

    def read_head(path: Path, size: int) -> bytes:
        opened.append(Path(path))
        return Path(path).read_bytes()[:size]

    scanner = FileScanner([root], lstat=fake_lstat, read_head=read_head)
    hits = await scanner.query("quarterly budget", limit=500, include_hidden=False)
    assert opened, "local files must still be content-matched"
    assert not (set(opened) & evicted)
    assert {hit.path for hit in hits} == {p.resolve() for p in root.rglob("file*")} - evicted


@pytest.mark.asyncio
async def test_dataless_file_still_matches_by_name(tmp_path: Path) -> None:
    root = tmp_path / "Documents"
    target = root / "Lane B handoff.pages"
    target.parent.mkdir(parents=True)
    target.write_text("x")

    def fake_lstat(path):
        real = os.lstat(path)
        return FakeStat(real.st_mode, real.st_size, real.st_mtime, SF_DATALESS)

    def read_head(path, size):
        raise AssertionError("a dataless file was opened")

    scanner = FileScanner([root], lstat=fake_lstat, read_head=read_head)
    hits = await scanner.query("handoff lane b", limit=10, include_hidden=False)
    assert [hit.path for hit in hits] == [target.resolve()]


@pytest.mark.asyncio
async def test_slow_reads_cannot_overrun_the_deadline(tmp_path: Path) -> None:
    root = tmp_path / "Documents"
    _tree(root, 60)
    reads: list[float] = []

    def slow_read(path: Path, size: int) -> bytes:
        reads.append(time.monotonic())
        time.sleep(0.4)  # A network volume or a file being materialised.
        return b"nothing"

    scanner = FileScanner([root], read_head=slow_read, deadline_seconds=0.5)
    started = time.monotonic()
    await scanner.query("needle", limit=10, include_hidden=False)
    elapsed = time.monotonic() - started
    assert elapsed < 0.5 + 0.3, elapsed
    # No read starts after the deadline has passed.
    assert all(at - started < 0.5 for at in reads)
    await asyncio.sleep(0.5)  # The worker thread notices the stop and exits.
    assert len(reads) <= 3


@pytest.mark.asyncio
async def test_only_text_files_are_content_sniffed(tmp_path: Path) -> None:
    root = tmp_path / "Movies"
    _tree(root, 20, suffix=".mov", text="needle")
    _tree(root / "text", 5, suffix=".md", text="needle")
    opened: list[str] = []

    def read_head(path: Path, size: int) -> bytes:
        opened.append(Path(path).suffix)
        return Path(path).read_bytes()[:size]

    hits = await FileScanner([root], read_head=read_head).query(
        "needle", limit=100, include_hidden=False
    )
    assert set(opened) == {".md"}
    assert len(hits) == 5


@pytest.mark.asyncio
async def test_twenty_thousand_file_tree_scans_within_the_deadline(tmp_path: Path) -> None:
    root = tmp_path / "Archive"
    for index in range(20000):
        folder = root / f"year{index % 20}" / f"month{index % 12}"
        if index < 240:
            folder.mkdir(parents=True, exist_ok=True)
        (folder / f"scan-{index:05}.jpg").write_bytes(b"\xff\xd8")
    (root / "year3/month3/Lane B handoff.md").write_text("x")
    started = time.monotonic()
    hits = await FileScanner([root]).query("handoff lane b", limit=20, include_hidden=False)
    assert time.monotonic() - started < 2.5
    assert [hit.path.name for hit in hits] == ["Lane B handoff.md"]


def test_default_scanner_reads_real_st_flags(tmp_path: Path) -> None:
    """Without seams the scanner uses os.lstat, whose st_flags carries SF_DATALESS."""
    path = tmp_path / "local.txt"
    path.write_text("x")
    scanner = FileScanner([tmp_path])
    status = scanner._lstat(path)
    assert stat.S_ISREG(status.st_mode)
    assert status.st_flags & SF_DATALESS == 0
    assert SF_DATALESS == 0x40000000


class _NoSpotlight:
    async def query(self, text, roots, limit):
        return []


def _hung_plugin(root: Path, release: threading.Event, calls: list, limit: float = 0.5):
    from agent_host.adapters.storage.in_memory_plan_store import InMemoryPlanStore
    from agent_host.adapters.tools.files import FilesPlugin

    def hung_read(path: Path, size: int) -> bytes:
        calls.append(path)
        release.wait(4.0)  # A read on a hung network volume or a file being fetched.
        return b"nothing"

    scanner = FileScanner([root], read_head=hung_read, deadline_seconds=limit)
    return FilesPlugin(allowed_roots=[root], plan_store=InMemoryPlanStore(),
                       spotlight=_NoSpotlight(), scanner=scanner)


def test_find_through_the_plugin_returns_within_the_deadline(tmp_path: Path) -> None:
    """Re-review N1: asyncio.run joined the default executor, so FilesPlugin.execute
    waited for the stuck read (4 s) even though query() had given up."""
    root = tmp_path / "Documents"
    _tree(root, 20)
    (root / "folder3" / "zebra report.txt").write_text("x")
    release, calls = threading.Event(), []
    plugin = _hung_plugin(root, release, calls)
    try:
        started = time.monotonic()
        result = plugin.execute({"action": "find", "query": "zebra"})
        elapsed = time.monotonic() - started
        assert elapsed < 0.5 + 0.3, elapsed
        assert calls, "the hung read was reached"
        names = [Path(row["path"]).name for row in result.unwrap()["results"]]
        assert "zebra report.txt" in names or names == []
    finally:
        release.set()


def _scan_threads() -> int:
    return sum(1 for thread in threading.enumerate() if thread.name == "files-scan")


def test_stuck_scans_are_capped_and_later_finds_skip_the_scan(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    """Hung reads: at the cap no new scan thread starts; finds say so honestly."""
    from agent_host.adapters.tools.files import scan as scan_module

    monkeypatch.setattr(scan_module, "MAX_SCAN_THREADS", 2)
    root = tmp_path / "Documents"
    _tree(root, 20)
    (root / "folder1" / "zebra notes.md").write_text("x")
    release, calls = threading.Event(), []
    plugin = _hung_plugin(root, release, calls, limit=0.3)
    try:
        for _ in range(2):  # Two finds leave two scans stuck in reads.
            plugin.execute({"action": "find", "query": "zebra"})
        reads_before = len(calls)
        started = time.monotonic()
        result = plugin.execute({"action": "find", "query": "zebra"}).unwrap()
        assert time.monotonic() - started < 0.3 + 0.3
        assert len(calls) == reads_before and _scan_threads() <= 2
        assert result["results"] == []  # Spotlight only (none here); no folder scan.
        assert any("folder scan skipped" in note.lower() for note in result["notes"])
    finally:
        release.set()
    deadline = time.monotonic() + 5
    while scan_module._live_scan_count() and time.monotonic() < deadline:
        time.sleep(0.05)
    assert scan_module._live_scan_count() == 0  # Finished scans release their slots.
    after = plugin.execute({"action": "find", "query": "zebra"}).unwrap()
    assert [Path(row["path"]).name for row in after["results"]] == ["zebra notes.md"]


def test_forty_finds_on_a_hung_folder_listing_keep_at_most_eight_threads(
    tmp_path: Path,
) -> None:
    """Re-review N1-b: a hung lstat/scandir (stale SMB/NFS mount) left one more
    thread per find (40 finds -> 40 threads). Now at most MAX_SCAN_THREADS exist."""
    from concurrent.futures import ThreadPoolExecutor

    from agent_host.adapters.storage.in_memory_plan_store import InMemoryPlanStore
    from agent_host.adapters.tools.files import FilesPlugin
    from agent_host.adapters.tools.files import scan as scan_module

    root = tmp_path / "Mount"
    _tree(root, 10)
    release = threading.Event()

    def hung_lstat(path):
        release.wait(60)          # hung until the test lets go: a stale SMB/NFS mount
        return os.lstat(path)

    scanner = FileScanner([root], lstat=hung_lstat, deadline_seconds=0.3)
    plugin = FilesPlugin(allowed_roots=[root], plan_store=InMemoryPlanStore(),
                         spotlight=_NoSpotlight(), scanner=scanner)
    peak = [0]
    stop_sampling = threading.Event()

    def sample() -> None:
        while not stop_sampling.is_set():
            peak[0] = max(peak[0], _scan_threads())
            time.sleep(0.005)

    sampler = threading.Thread(target=sample, daemon=True)
    sampler.start()

    def one_find(_index: int) -> tuple[float, list[str]]:
        started = time.monotonic()
        result = plugin.execute({"action": "find", "query": "file00001"}).unwrap()
        return time.monotonic() - started, result["notes"]

    callers = ThreadPoolExecutor(max_workers=8)
    try:
        futures = [callers.submit(one_find, index) for index in range(40)]
        # Every find returns while the listing is still hung (its 0.3 s scan deadline), never by
        # waiting for it: the hang lasts until `release` below. A condition, not a wall-clock
        # bound, so a loaded machine can't fail it; a find that waited would time out here.
        outcomes = [future.result(timeout=20) for future in futures]
        assert not release.is_set()
        assert peak[0] <= scan_module.MAX_SCAN_THREADS == 8, peak[0]
        skipped = [notes for _elapsed, notes in outcomes
                   if any("folder scan skipped" in note.lower() for note in notes)]
        assert len(skipped) >= 40 - 8
    finally:
        release.set()
        stop_sampling.set()
        callers.shutdown(wait=True)
    deadline = time.monotonic() + 20
    while (_scan_threads() or scan_module._live_scan_count()) and time.monotonic() < deadline:
        time.sleep(0.05)
    assert _scan_threads() == 0 and scan_module._live_scan_count() == 0


def test_scan_notes_are_per_call_not_shared(tmp_path: Path) -> None:
    """Re-review n5: the skipped/paused state is returned with each result."""
    from agent_host.adapters.tools.files import scan as scan_module

    root = tmp_path / "Docs"
    _tree(root, 5)
    result = asyncio.run(FileScanner([root]).query("file00001", limit=5, include_hidden=False))
    assert isinstance(result, scan_module.ScanResult) and result.note == ""
    assert not hasattr(FileScanner([root]), "content_paused")
