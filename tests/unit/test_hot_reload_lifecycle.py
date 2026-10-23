"""Editor rename races must not terminate the watcher or shutdown cleanup."""

import asyncio
import os
from pathlib import Path

import pytest

from agent_host.ipc.hot_reload import HotReloadManager


@pytest.mark.parametrize("tracked", [False, True])
def test_file_vanishing_after_inventory_does_not_kill_the_next_scan(tmp_path, monkeypatch, tracked):
    source = tmp_path / "fixture.py"
    source.write_text("# fixture")
    watcher = HotReloadManager(watch_dir=tmp_path, auto_watch=False)
    if tracked:
        assert watcher._update_file_states() == [source]
    scan = watcher._scan_files

    def race():
        files = scan()
        source.unlink()
        return files

    monkeypatch.setattr(watcher, "_scan_files", race)
    assert watcher._update_file_states() == ([source] if tracked else [])
    assert source not in watcher._file_states
    monkeypatch.setattr(watcher, "_scan_files", scan)
    assert watcher._update_file_states() == []
    source.write_text("# recreated")
    assert watcher._update_file_states() == [source]


@pytest.mark.parametrize("tracked", [False, True])
def test_transient_stat_failure_is_retried_without_losing_prior_state(
    tmp_path, monkeypatch, tracked
):
    source = tmp_path / "fixture.py"
    source.write_text("# fixture")
    watcher = HotReloadManager(watch_dir=tmp_path, auto_watch=False)
    if tracked:
        watcher._update_file_states()
    old = watcher._file_states.get(source)
    stat = Path.stat

    def unreadable(path, *args, **kwargs):
        if path == source:
            raise PermissionError("fixture temporary read failure")
        return stat(path, *args, **kwargs)

    with monkeypatch.context() as patch:
        patch.setattr(Path, "stat", unreadable)
        assert watcher._update_file_states() == []
    assert watcher._file_states.get(source) is old
    previous = source.stat().st_mtime
    os.utime(source, (previous + 2, previous + 2))
    assert watcher._update_file_states() == [source]
    assert watcher._update_file_states() == []


@pytest.mark.asyncio
async def test_stop_contains_a_failed_watcher_and_clears_its_task(tmp_path, caplog):
    watcher = HotReloadManager(watch_dir=tmp_path, auto_watch=False)

    async def failed():
        raise OSError("fixture watcher failure")

    watcher._watch_task = asyncio.create_task(failed())
    await asyncio.sleep(0)
    assert watcher._watch_task.done()
    await watcher.stop()
    assert watcher._watch_task is None and not watcher._running
    assert "fixture watcher failure" in caplog.text
    await watcher.stop()


def test_existing_file_snapshot_is_read_once_per_scan(tmp_path, monkeypatch):
    source = tmp_path / "fixture.py"
    source.write_text("# fixture")
    watcher = HotReloadManager(watch_dir=tmp_path, auto_watch=False)
    watcher._update_file_states()
    previous = source.stat().st_mtime
    os.utime(source, (previous + 2, previous + 2))
    stat, calls = Path.stat, []

    def counted(path, *args, **kwargs):
        if path == source:
            calls.append(path)
        return stat(path, *args, **kwargs)

    monkeypatch.setattr(Path, "stat", counted)
    assert watcher._update_file_states() == [source]
    assert calls == [source]
