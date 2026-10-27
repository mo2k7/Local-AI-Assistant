"""Change detection for apply and undo (Lane B files M4, M5).

M4: any folder over 5,000 items (a photo export, node_modules) could not be moved or
deleted at all. M5: undo of a created folder failed once Finder wrote .DS_Store.
Detection of real changes (added, removed or edited files) must still hold.
"""

import asyncio
import os
import time
from pathlib import Path
from types import SimpleNamespace

import pytest

from agent_host.adapters.storage.in_memory_plan_store import InMemoryPlanStore
from agent_host.adapters.tools.files import FilesPlugin
from agent_host.adapters.tools.files.undo import fingerprint
from agent_host.contracts.types.errors import ToolExecutionError
from agent_host.tools.executor import ToolExecutor


@pytest.fixture
def files(tmp_path: Path, monkeypatch: pytest.MonkeyPatch):
    plugin = FilesPlugin(plan_store=InMemoryPlanStore(), allowed_roots=[tmp_path])
    monkeypatch.setattr(plugin, "trash_directory", tmp_path / ".trash-test", raising=False)
    return plugin, ToolExecutor(plugins=[plugin])


def call(files, action, **arguments):
    return files[1].execute("files", {"action": action, **arguments})["output"]


async def approve_and_apply(files, plan_id):
    async def approve(_request):
        return "once"

    async def execute(arguments):
        return await asyncio.to_thread(files[1].execute, "files", arguments)

    return await files[0].execute_scoped(
        {"action": "apply", "plan_id": plan_id},
        ctx=SimpleNamespace(request_approval=approve, execute=execute),
    )


def _export(folder: Path, count: int) -> Path:
    for index in range(count):
        sub = folder / f"Roll {index // 500:02}"
        if index % 500 == 0:
            sub.mkdir(parents=True, exist_ok=True)
        (sub / f"IMG_{index:05}.HEIC").write_bytes(b"h" * 16)
    return folder


def test_large_folder_can_be_proposed_and_moved(files, tmp_path: Path) -> None:
    export = _export(tmp_path / "Photos Export", 7000)
    (tmp_path / "Archive").mkdir()
    # A performance gate on the proposal's own work: process CPU time (every thread, system time
    # for the 7000 lstat calls included), so a loaded machine's scheduler waits don't count; the
    # fastest of 3, so another test's leftover thread can't decide it.
    best = float("inf")
    for _ in range(3):
        started = time.process_time()
        plan = call(files, "propose", ops=[
            {"op": "move", "from": str(export), "to": str(tmp_path / "Archive/Photos Export")}
        ])
        best = min(best, time.process_time() - started)
    assert best < 3, f"{best:.2f} s of CPU to propose moving 7000 files"
    result = asyncio.run(approve_and_apply(files, plan["plan_id"]))
    assert result["output"]["ok"], result
    assert len(list((tmp_path / "Archive/Photos Export").rglob("*.HEIC"))) == 7000


@pytest.mark.parametrize("change", ["add", "remove", "edit", "rename"])
def test_large_folder_changes_after_proposal_are_refused(files, tmp_path: Path, change) -> None:
    export = _export(tmp_path / "Export", 6000)
    plan = call(files, "propose", ops=[{"op": "delete", "from": str(export)}])
    target = export / "Roll 03" / "IMG_01600.HEIC"
    if change == "add":
        (export / "Roll 03" / "new.HEIC").write_bytes(b"n")
    elif change == "remove":
        target.unlink()
    elif change == "edit":
        time.sleep(0.01)
        target.write_bytes(b"edited by owner")
    else:
        target.rename(export / "Roll 03" / "IMG_renamed.HEIC")
    with pytest.raises(ToolExecutionError, match="changed after proposal"):
        asyncio.run(approve_and_apply(files, plan["plan_id"]))
    assert export.is_dir()


def test_ds_store_written_after_proposal_does_not_block_apply(files, tmp_path: Path) -> None:
    folder = tmp_path / "Invoices"
    folder.mkdir()
    (folder / "march.pdf").write_bytes(b"%PDF")
    (tmp_path / "Archive").mkdir()
    plan = call(files, "propose", ops=[
        {"op": "move", "from": str(folder), "to": str(tmp_path / "Archive/Invoices")}
    ])
    (folder / ".DS_Store").write_bytes(b"Bud1" + os.urandom(64))  # Finder opened it
    result = asyncio.run(approve_and_apply(files, plan["plan_id"]))
    assert result["output"]["ok"]


def test_undo_created_folder_after_finder_writes_ds_store(files, tmp_path: Path) -> None:
    created = call(files, "create_folder", path=str(tmp_path / "Taxes 2026"))
    (tmp_path / "Taxes 2026" / ".DS_Store").write_bytes(b"Bud1" + os.urandom(64))
    assert call(files, "undo", undo_token=created["undo_token"])["ok"]
    assert not (tmp_path / "Taxes 2026").exists()


def test_undo_created_folder_refused_once_it_holds_owner_files(files, tmp_path: Path) -> None:
    created = call(files, "create_folder", path=str(tmp_path / "Taxes 2026"))
    (tmp_path / "Taxes 2026" / "return.pdf").write_bytes(b"%PDF")
    with pytest.raises(ToolExecutionError, match="changed after"):
        call(files, "undo", undo_token=created["undo_token"])
    assert (tmp_path / "Taxes 2026" / "return.pdf").exists()


def test_fingerprint_is_compact_for_large_trees(tmp_path: Path) -> None:
    export = _export(tmp_path / "Export", 6000)
    value = fingerprint(export)
    assert value is not None and len(repr(value)) < 1000
    assert fingerprint(export) == value
