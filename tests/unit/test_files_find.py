"""Bounded, concurrent file discovery without weakening the path sandbox."""

import asyncio
import os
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


# --- Rulings 83h and 84c addendum: iCloud Drive and the inside of each CloudStorage ---------
# --- provider folder are searched; the rest of Mobile Documents and ~/Library are not ------


def _library_home(tmp_path):
    home = (tmp_path / "home").resolve()
    icloud = make_file(home, "Library/Mobile Documents/com~apple~CloudDocs/budget-plan.txt")
    drive = make_file(home, "Library/CloudStorage/GoogleDrive-x/My Drive/budget-notes.txt")
    prefs = make_file(home, "Library/Preferences/budget-app.plist")
    caches = make_file(home, "Library/Application Support/App/budget-cache.txt")
    desk = make_file(home, "Desktop/budget.txt")
    return home, icloud, drive, prefs, caches, desk


@pytest.mark.asyncio
async def test_the_scan_finds_icloud_and_cloud_storage_files_but_not_the_rest_of_library(
    tmp_path,
):
    home, icloud, drive, prefs, caches, desk = _library_home(tmp_path)
    result = await FileFinder([home], spotlight=Spotlight(), home=home).find({"query": "budget"})
    found = {row["path"] for row in result["results"]}
    assert {str(icloud), str(drive), str(desk)} <= found
    assert str(prefs) not in found and str(caches) not in found


def _other_icloud_and_loose_cloud_files(home):
    pages = make_file(home, "Library/Mobile Documents/com~apple~Pages/budget-draft.txt")
    notes = make_file(home, "Library/Mobile Documents/iCloud~md~obsidian/Documents/budget.md")
    loose = make_file(home, "Library/CloudStorage/budget-loose.txt")
    return pages, notes, loose


@pytest.mark.asyncio
async def test_the_scan_skips_other_icloud_containers_and_the_bare_cloud_storage_level(
    tmp_path,
):
    home, icloud, drive, *_rest = _library_home(tmp_path)
    pages, notes, loose = _other_icloud_and_loose_cloud_files(home)
    result = await FileFinder([home], spotlight=Spotlight(), home=home).find({"query": "budget"})
    found = {row["path"] for row in result["results"]}
    assert {str(icloud), str(drive)} <= found
    assert not {str(pages), str(notes), str(loose)} & found


def test_the_walk_targets_are_only_icloud_drive_and_each_provider_folder(tmp_path):
    home, *_rest = _library_home(tmp_path)
    make_file(home, "Library/CloudStorage/Dropbox/budget-dropbox.txt")
    _other_icloud_and_loose_cloud_files(home)
    targets = [t for t, _skip in FileScanner([home], home=home)._ordered_walk_targets(home)]
    cloud = [t for t in targets if "Library" in t.parts]
    assert cloud == [
        home / "Library/Mobile Documents/com~apple~CloudDocs",
        home / "Library/CloudStorage/Dropbox",
        home / "Library/CloudStorage/GoogleDrive-x",
    ]
    for target in cloud:  # exactly realpath(home)/Library/...
        assert os.path.realpath(target) == str(target)


@pytest.mark.asyncio
async def test_spotlight_hits_outside_the_narrowed_places_are_dropped(tmp_path):
    home, icloud, drive, *_rest = _library_home(tmp_path)
    pages, notes, loose = _other_icloud_and_loose_cloud_files(home)
    spotlight = Spotlight([icloud, drive, pages, notes, loose])
    result = await FileFinder([home], spotlight=spotlight, home=home).find({"query": "budget"})
    found = {row["path"] for row in result["results"]}
    assert {str(icloud), str(drive)} <= found
    assert not {str(pages), str(notes), str(loose)} & found


def test_a_symlinked_provider_folder_adds_no_target(tmp_path):
    home = (tmp_path / "home").resolve()
    other = (tmp_path / "elsewhere").resolve()
    make_file(other, "budget-moved.txt")
    (home / "Library/CloudStorage").mkdir(parents=True)
    (home / "Library/CloudStorage/Linked").symlink_to(other)
    make_file(home, "Library/CloudStorage/Real/budget-real.txt")
    scanner = FileScanner([home], home=home)
    targets = [target for target, _skip in scanner._ordered_walk_targets(home)]
    assert home / "Library/CloudStorage/Real" in targets
    assert not any("Linked" in str(target) or target == other for target in targets)


@pytest.mark.asyncio
async def test_spotlight_hits_in_cloud_folders_are_kept(tmp_path):
    home, icloud, drive, prefs, caches, _desk = _library_home(tmp_path)
    spotlight = Spotlight([icloud, drive, prefs, caches])
    result = await FileFinder([home], spotlight=spotlight, home=home).find({"query": "budget"})
    found = {row["path"] for row in result["results"]}
    assert {str(icloud), str(drive)} <= found
    assert str(prefs) not in found and str(caches) not in found


@pytest.mark.asyncio
async def test_a_root_inside_icloud_drive_is_searched(tmp_path):
    home, icloud, *_rest = _library_home(tmp_path)
    root = icloud.parent
    result = await FileFinder([root], spotlight=Spotlight(), home=home).find({"query": "budget"})
    assert [row["path"] for row in result["results"]] == [str(icloud)]


@pytest.mark.asyncio
async def test_a_symlinked_library_adds_no_cloud_target(tmp_path):
    """Ruling 83h (security review): only ~/Library/<cloud> that resolves to exactly that
    place is walked; a Library that is a link to elsewhere adds nothing."""
    home = (tmp_path / "home").resolve()
    home.mkdir()
    outside = (tmp_path / "outside").resolve()
    secret = make_file(outside, "Mobile Documents/com~apple~CloudDocs/budget-secret.txt")
    (home / "Library").symlink_to(outside)
    make_file(home, "Desktop/budget.txt")
    scanner = FileScanner([home], home=home)
    targets = [target for target, _skip in scanner._ordered_walk_targets(home)]
    assert all(target.is_relative_to(home) for target in targets), targets
    assert not any("Mobile Documents" in str(target) for target in targets)
    result = await FileFinder([home], spotlight=Spotlight(), home=home).find({"query": "budget"})
    assert str(secret) not in {row["path"] for row in result["results"]}


@pytest.mark.asyncio
async def test_a_symlinked_cloud_folder_adds_no_target(tmp_path):
    home = (tmp_path / "home").resolve()
    (home / "Library").mkdir(parents=True)
    other = (tmp_path / "home" / "elsewhere").resolve()
    make_file(other, "budget-moved.txt")
    (home / "Library" / "CloudStorage").symlink_to(other)
    scanner = FileScanner([home], home=home)
    targets = [target for target, _skip in scanner._ordered_walk_targets(home)]
    assert not any("CloudStorage" in str(target) or target == other for target in targets)
