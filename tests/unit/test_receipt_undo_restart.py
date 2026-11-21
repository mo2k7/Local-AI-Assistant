"""Receipt undo must work with a fresh plugin, journal and sealed store after a restart."""

from __future__ import annotations

import json
import os
import time
from contextlib import asynccontextmanager
from pathlib import Path
from types import SimpleNamespace

import pytest

from agent_host.adapters.storage.in_memory_plan_store import InMemoryPlanStore
from agent_host.adapters.storage.receipt_store import SealedReceiptStore
from agent_host.adapters.tools.files.plugin import FilesPlugin
from agent_host.contracts.ports.access import bind_workspace, reset_workspace
from agent_host.contracts.ports.receipt_retention import FixedReceiptRetention
from agent_host.contracts.types.agent_environment import AccessMode
from agent_host.contracts.types.receipts import UNDO_WINDOW_MS
from agent_host.contracts.types.task_context import bind_task, reset_task
from agent_host.core.services.task_journal import TaskJournal
from agent_host.core.use_cases.manage_tasks import TaskUseCases
from agent_host.tools.executor import ToolExecutor
from tests.support.clock import ManualClock
from tests.unit.test_access_enforcement import Modes
from tests.unit.test_files_plan_undo import _apply
from tests.unit.test_task_journal import Audit, Bridge


@asynccontextmanager
async def _host(root: Path, clock: ManualClock, *, access: Modes | None = None):
    home = root / "home"
    home.mkdir(exist_ok=True)
    files = FilesPlugin(plan_store=InMemoryPlanStore(), allowed_roots=[home], home=home)
    files.access = access
    files.changes.engine._trash_override = lambda: root / "Trash"
    store = SealedReceiptStore(root / "receipts", bytes(range(32)))
    audit = Audit()
    retention = FixedReceiptRetention()
    journal = TaskJournal(ipc_bridge=Bridge(), clock=clock, audit_logger=audit, store=store,
                          retention=retention, undo_reporting=True)
    await journal.start()
    try:
        await journal.wait_ready()
        methods = TaskUseCases(journal=journal, retention=retention, clock=clock,
                               undo=files.changes.undo_engine, audit_logger=audit).handlers()
        yield journal, (files, ToolExecutor(plugins=[files])), methods
    finally:
        await journal.shutdown()


class _Client:
    is_local_owner = True

    async def send(self, raw: bytes):
        self.reply = json.loads(raw)


async def _rpc(methods, method: str, task_id: str, **params):
    client = _Client()
    request = SimpleNamespace(id="owner-action", method=method, params={"task_id": task_id, **params})
    await methods[method](request, client)
    assert client.reply["type"] == "result", client.reply
    return json.loads(client.reply["result"]["content"])


def _begin(journal: TaskJournal):
    return journal.begin(request_id="r", session_id="s", client=None,
                         prompt="Organize the folder", mode="direct", deep_think=False)


@pytest.mark.asyncio
async def test_approved_plan_and_direct_copy_undo_after_restart(tmp_path):
    clock = ManualClock(wall_ms=int(time.time() * 1000))
    home = tmp_path / "home"
    source = home / "report.txt"
    moved = home / "archive.txt"
    copied = home / "copy.txt"
    async with _host(tmp_path, clock) as (journal, files, _):
        source.write_text("quarterly figures")
        ctx = _begin(journal)
        token = bind_task(ctx)
        try:
            _apply(files, [{"op": "move", "from": str(source), "to": str(moved)}])
            result = files[1].execute("files", {"action": "copy", "path": str(moved),
                                               "to": str(copied)})
            assert result["ok"], result
        finally:
            reset_task(token)
        await journal.finish(ctx.task_id, ending="completed")
        assert moved.is_file() and copied.is_file() and not source.exists()

    async with _host(tmp_path, clock) as (_, _, methods):
        receipt = await _rpc(methods, "task.receipt", ctx.task_id, check_undo=True)
        operations = receipt["operations"]
        assert [op["kind"] for op in operations] == ["move", "copy"]
        assert [op["undo"]["state"] for op in operations] == ["available", "available"]
        ids = [op["op_id"] for op in operations]
        reply = await _rpc(methods, "files.undo", ctx.task_id, op_ids=ids)
        assert [(r["op_id"], r["status"]) for r in reply["results"]] == [
            (ids[1], "undone"), (ids[0], "undone")]
        assert reply["outcome"] == "undone" and reply["counts"]["undone"] == 2
        assert source.read_text() == "quarterly figures"
        assert (tmp_path / "Trash" / copied.name).read_text() == "quarterly figures"
        assert not copied.exists() and not moved.exists()

    async with _host(tmp_path, clock) as (_, _, methods):
        receipt = await _rpc(methods, "task.receipt", ctx.task_id, check_undo=True)
        assert [op["status"] for op in receipt["operations"]] == ["undone", "undone"]
        repeat = await _rpc(methods, "files.undo", ctx.task_id, op_ids=ids)
        assert [r["status"] for r in repeat["results"]] == ["already_undone", "already_undone"]
        assert len(list((tmp_path / "Trash").iterdir())) == 1


@pytest.mark.asyncio
@pytest.mark.parametrize("reason", ["changed", "expired"])
async def test_restarted_undo_preserves_edited_or_expired_tree(tmp_path, reason):
    clock = ManualClock(wall_ms=int(time.time() * 1000))
    source = tmp_path / "home" / "documents"
    moved = tmp_path / "home" / "archive"
    async with _host(tmp_path, clock) as (journal, files, _):
        (source / "nested").mkdir(parents=True)
        (source / "nested" / "report.txt").write_text("old")
        ctx = _begin(journal)
        token = bind_task(ctx)
        try:
            _apply(files, [{"op": "move", "from": str(source), "to": str(moved)}])
        finally:
            reset_task(token)
        await journal.finish(ctx.task_id, ending="completed")

    child = moved / "nested" / "report.txt"
    if reason == "changed":
        original_stat = child.stat()
        child.write_text("new")
        os.utime(child, ns=(original_stat.st_atime_ns, original_stat.st_mtime_ns))
    else:
        clock.set_wall(int(time.time() * 1000) + UNDO_WINDOW_MS + 1000)
    async with _host(tmp_path, clock) as (_, _, methods):
        result = await _rpc(methods, "files.undo", ctx.task_id, op_ids="all")
        [attempt] = result["results"]
        assert attempt["status"] == "cant_undo", attempt
        assert attempt["reason"] == reason
        assert child.read_text() == ("new" if reason == "changed" else "old")
        assert not source.exists()


@pytest.mark.asyncio
async def test_restart_honours_the_recorded_workspaces_current_read_only_mode(tmp_path):
    clock = ManualClock(wall_ms=int(time.time() * 1000))
    home = tmp_path / "home"
    path = home / "summary.txt"
    renamed = home / "final.txt"
    async with _host(tmp_path, clock, access=Modes(AccessMode.EDIT, str(home))) as (journal, files, _):
        path.write_text("notes")
        ctx = _begin(journal)
        task = bind_task(ctx)
        workspace = bind_workspace("site")
        try:
            result = files[1].execute("files", {"action": "rename", "path": str(path),
                                               "new_name": renamed.name})
            assert result["ok"], result
        finally:
            reset_workspace(workspace)
            reset_task(task)
        await journal.finish(ctx.task_id, ending="completed")

    # The project no longer lists its folder. A path-only check under the RPC's
    # unbound context would miss that the owner set the originating project read-only.
    async with _host(tmp_path, clock, access=Modes(AccessMode.READ_ONLY)) as (_, _, methods):
        reply = await _rpc(methods, "files.undo", ctx.task_id, op_ids="all")
        [attempt] = reply["results"]
        assert attempt["status"] == "cant_undo", attempt
        assert attempt["reason"] in {"blocked", "outside_roots"}
        assert renamed.read_text() == "notes"
        assert not path.exists()
