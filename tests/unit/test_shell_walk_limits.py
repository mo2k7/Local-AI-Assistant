"""Ruling 49: the recursive-search walk is bounded by 60,000 entries and 300 ms.

Whichever limit trips first, the command is not read-only and not confident,
exactly as with the entry cap alone ("searches a folder tree too large to
check").
"""

from __future__ import annotations

import os
import time
from collections.abc import Iterator
from pathlib import Path

import pytest

from agent_host.adapters.tools.shell import classifier
from agent_host.adapters.tools.shell.classifier import CommandAssessment, classify

TOO_LARGE = "searches a folder tree too large to check"


def _package_tree(root: Path, packages: int, files_per_package: int) -> None:
    """node_modules-like layout: <pkg>/lib/<files> (empty files, clean names)."""
    for p in range(packages):
        lib = root / f"pkg-{p}" / "lib"
        lib.mkdir(parents=True)
        for f in range(files_per_package):
            os.close(os.open(lib / f"m{f}.js", os.O_WRONLY | os.O_CREAT, 0o644))


@pytest.fixture(scope="module")
def huge(tmp_path_factory: pytest.TempPathFactory) -> Path:
    """home/huge/a: ~40k entries; home/huge/b: ~21k more (huge itself: ~61k)."""
    home = tmp_path_factory.mktemp("walk-limits").resolve() / "home"
    _package_tree(home / "huge" / "a" / "node_modules", packages=400, files_per_package=98)
    _package_tree(home / "huge" / "b" / "node_modules", packages=210, files_per_package=98)
    return home


def _entries(root: Path) -> int:
    return sum(len(d) + len(f) for _, d, f in os.walk(root))


def _rg(home: Path, cwd: Path) -> CommandAssessment:
    return classify("rg foo", cwd=cwd, allowed_roots=[home], home=home)


def test_walk_limits_are_the_ruled_values() -> None:
    assert classifier._WALK_LIMIT == 60_000
    assert classifier._WALK_SECONDS == 0.300


def test_clean_40k_entry_tree_is_read_only(huge: Path,
                                           monkeypatch: pytest.MonkeyPatch) -> None:
    # The entry cap alone decides here (the clock is tested separately).
    monkeypatch.setattr(classifier, "_WALK_SECONDS", 60.0)
    tree = huge / "huge" / "a"
    assert 20_000 < _entries(tree) < 60_000
    result = _rg(huge, tree)
    assert result.read_only and result.confident, result


def test_tree_beyond_60k_entries_is_not_read_only(huge: Path,
                                                   monkeypatch: pytest.MonkeyPatch) -> None:
    monkeypatch.setattr(classifier, "_WALK_SECONDS", 60.0)
    tree = huge / "huge"
    assert _entries(tree) > 60_000
    result = _rg(huge, tree)
    assert not result.read_only and not result.confident
    assert TOO_LARGE in result.reasons


def test_entry_cap_is_shared_across_searched_folders(huge: Path,
                                                     monkeypatch: pytest.MonkeyPatch) -> None:
    monkeypatch.setattr(classifier, "_WALK_SECONDS", 60.0)
    result = classify("rg foo a a", cwd=huge / "huge", allowed_roots=[huge], home=huge)
    assert not result.read_only and TOO_LARGE in result.reasons


def _slow_tree(root: Path) -> Path:
    for i in range(40):
        (root / f"d{i}" / "sub").mkdir(parents=True)
        (root / f"d{i}" / "sub" / "f.txt").write_text("x")
    for i in range(40):
        (root / ".git" / "objects" / f"{i:02x}").mkdir(parents=True)
    return root


def _slow_scandir(delay: float):  # type: ignore[no-untyped-def]
    real = os.scandir

    def scandir(path: str) -> Iterator[os.DirEntry[str]]:
        time.sleep(delay)
        return real(path)

    return scandir


@pytest.mark.parametrize("folder", [".", ".git"])
def test_slow_walk_stops_at_the_time_cap(tmp_path: Path, monkeypatch: pytest.MonkeyPatch,
                                         folder: str) -> None:
    home = tmp_path.resolve()
    tree = _slow_tree(home / "repo")
    monkeypatch.setattr(classifier, "_scandir", _slow_scandir(0.02))
    start = time.monotonic()
    result = classify(f"rg foo {folder}", cwd=tree, allowed_roots=[home], home=home)
    elapsed = time.monotonic() - start
    assert not result.read_only and not result.confident, result
    assert TOO_LARGE in result.reasons
    # 300 ms cap plus one slow listing in flight, with headroom for a loaded
    # machine (uncapped, ~120 listings x 20 ms take ~2.4 s).
    assert elapsed < 0.6, elapsed


def test_fast_walk_is_unaffected_by_the_time_cap(tmp_path: Path) -> None:
    home = tmp_path.resolve()
    tree = _slow_tree(home / "repo")
    result = classify("rg foo", cwd=tree, allowed_roots=[home], home=home)
    assert result.read_only, result


@pytest.mark.skipif(os.environ.get("AI_AGENT_SKIP_PERF") == "1", reason="AI_AGENT_SKIP_PERF=1")
def test_clean_40k_entry_tree_fits_the_real_time_cap(huge: Path,
                                                     monkeypatch: pytest.MonkeyPatch) -> None:
    # Real limits: a clean ~40k-entry node_modules walk costs less than the 300 ms cap. Measured
    # as the walk's own CPU time (the fastest of 3, with the clock cap lifted so a loaded
    # machine's scheduler can't end it early); the entry cap still applies. The cap stopping a
    # slow walk is test_slow_walk_stops_at_the_time_cap.
    import time

    tree = huge / "huge" / "a"
    _rg(huge, tree)  # warm the OS caches the fixture build may not have
    cap = classifier._WALK_SECONDS
    monkeypatch.setattr(classifier, "_WALK_SECONDS", 60.0)
    best = float("inf")
    for _ in range(3):
        start = time.process_time()
        result = _rg(huge, tree)
        best = min(best, time.process_time() - start)
        assert result.read_only, result
    assert best < cap, f"{best * 1000:.0f} ms of CPU for a clean 40k-entry walk"


@pytest.fixture(scope="module")
def flat_70k(tmp_path_factory: pytest.TempPathFactory) -> Path:
    home = tmp_path_factory.mktemp("flat").resolve() / "home"
    flat = home / "flat"
    flat.mkdir(parents=True)
    for i in range(70_000):
        os.close(os.open(flat / f"f{i}.txt", os.O_WRONLY | os.O_CREAT, 0o644))
    return home


class _SlowListing:
    """os.scandir that takes 0.2 ms per entry (a huge folder on a slow disk)."""

    def __init__(self, path: str) -> None:
        self._listing = os.scandir(path)

    def __enter__(self) -> _SlowListing:
        return self

    def __exit__(self, *exc: object) -> None:
        self._listing.close()

    def __iter__(self) -> Iterator[os.DirEntry[str]]:
        for entry in self._listing:
            time.sleep(0.0002)
            yield entry


def test_clock_is_checked_while_listing_one_huge_folder(
    flat_70k: Path, monkeypatch: pytest.MonkeyPatch,
) -> None:
    monkeypatch.setattr(classifier, "_WALK_SECONDS", 0.05)
    monkeypatch.setattr(classifier, "_scandir", _SlowListing)
    start = time.monotonic()
    result = _rg(flat_70k, flat_70k / "flat")
    elapsed = time.monotonic() - start
    # Uncapped, listing 70k entries at 0.2 ms each takes > 14 s.
    assert elapsed < 1.0, elapsed
    assert not result.read_only and not result.confident and TOO_LARGE in result.reasons


def test_huge_flat_folder_beyond_the_entry_cap_is_not_read_only(
    flat_70k: Path, monkeypatch: pytest.MonkeyPatch,
) -> None:
    monkeypatch.setattr(classifier, "_WALK_SECONDS", 60.0)
    result = _rg(flat_70k, flat_70k / "flat")
    assert not result.read_only and TOO_LARGE in result.reasons
