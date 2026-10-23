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
