"""Bounded, concurrent file discovery without weakening the path sandbox."""

import asyncio
import time

import pytest

from agent_host.adapters.tools.files.find import FileFinder
from agent_host.adapters.tools.files.scan import FileScanner, ScanHit
from agent_host.contracts.types.errors import AdapterError


class Spotlight:
    def __init__(self, paths=(), *, fail=False, delay=0):
        self.paths, self.fail, self.delay = paths, fail, delay

    async def query(self, text, roots, limit):
        await asyncio.sleep(self.delay)
        if self.fail:
            raise AdapterError("unavailable", source="spotlight")
        return list(self.paths)


def make_file(root, name, text="content"):
    path = root / name
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(text)
    return path.resolve()


@pytest.mark.asyncio
async def test_merges_both_sources_deduped(tmp_path):
    first = make_file(tmp_path, "report.txt")
    second = make_file(tmp_path, "report-two.txt")
    finder = FileFinder([tmp_path], spotlight=Spotlight([first, first]))
    result = await finder.find({"query": "report"})
    assert {row["path"] for row in result["results"]} == {str(first), str(second)}
    assert len(result["results"]) == 2


@pytest.mark.asyncio
async def test_spotlight_failure_still_returns_scan_results_and_note(tmp_path):
    path = make_file(tmp_path, "report.txt")
    result = await FileFinder([tmp_path], spotlight=Spotlight(fail=True)).find({"query": "report"})
    assert result["results"][0]["path"] == str(path)
    assert "Spotlight" in " ".join(result["notes"])


@pytest.mark.asyncio
async def test_paths_outside_allowed_roots_dropped(tmp_path):
    root = tmp_path / "allowed"
    root.mkdir()
    outside = make_file(tmp_path, "report-secret.txt")
    (root / "report-link.txt").symlink_to(outside)
    result = await FileFinder([root], spotlight=Spotlight([outside, root / "report-link.txt"])).find(
        {"query": "report"}
    )
    assert result["results"] == []


@pytest.mark.asyncio
async def test_rank_exact_name_first(tmp_path):
    prefix = make_file(tmp_path, "report-new.txt")
    content = make_file(tmp_path, "meeting.txt", "report from yesterday")
    exact = make_file(tmp_path, "report.txt")
    result = await FileFinder([tmp_path], spotlight=Spotlight([content, prefix])).find(
        {"query": "report"}
    )
    assert [row["path"] for row in result["results"]][:3] == [
        str(exact), str(prefix), str(content)
    ]


@pytest.mark.asyncio
async def test_compact_rows(tmp_path):
    make_file(tmp_path, "report.txt")
    result = await FileFinder([tmp_path], spotlight=Spotlight()).find({"query": "report"})
    row = result["results"][0]
    assert {"path", "kind", "size", "modified"} <= row.keys()
    assert row.keys() <= {"path", "kind", "size", "modified", "snippet"}


@pytest.mark.asyncio
async def test_concurrent_not_sequential(tmp_path):
    path = make_file(tmp_path, "report.txt")

    class SlowScanner:
        async def query(self, text, *, limit, include_hidden):
            await asyncio.sleep(0.2)
            return [ScanHit(path)]

    finder = FileFinder([tmp_path], spotlight=Spotlight([path], delay=0.2), scanner=SlowScanner())
    started = time.monotonic()
    assert (await finder.find({"query": "report"}))["results"]
    assert time.monotonic() - started < 0.35


@pytest.mark.asyncio
async def test_filters_apply_to_both_sources(tmp_path):
    visible = make_file(tmp_path, "report.txt")
    hidden = make_file(tmp_path, ".hidden/report.txt")
    other = make_file(tmp_path, "report.csv")
    finder = FileFinder([tmp_path], spotlight=Spotlight([visible, hidden, other]))
    rows = (await finder.find({"query": "report", "extensions": ["txt"]}))["results"]
    assert [r["path"] for r in rows] == [str(visible)]
    assert not (await finder.find({"query": "report", "modified_after": "2999-01-01"}))["results"]


@pytest.mark.asyncio
async def test_scan_is_bounded_and_does_not_follow_directory_links(tmp_path):
    root = tmp_path / "allowed"
    root.mkdir()
    outside = tmp_path / "outside"
    make_file(outside, "report.txt")
    (root / "link").symlink_to(outside, target_is_directory=True)
    assert await FileScanner([root], max_entries=2).query(
        "report", limit=20, include_hidden=False
    ) == []
