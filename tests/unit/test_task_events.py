"""Task receipts R1a (docs/backend-plan/03 WP2.1/2.2): every prompt is a task with a sealed
receipt. On the real backend: `task.started` → `task.finished` carry one task id in a strictly
increasing `task_seq`, the final result names the task, the receipt is saved sealed (0600), and
no event or receipt byte carries the owner's text. Outcomes come from host facts only."""

from __future__ import annotations

import asyncio
import json
import os
import stat
from pathlib import Path
from typing import Any

import pytest

from agent_host.contracts.types.ipc_messages import IncomingRequest
from agent_host.contracts.types.result import Success
from tests.unit.runs_harness import ModelCall, RunHarness, call, text

_RID = "prompt-task-1"


def _task_events(h: RunHarness, request_id: str = _RID) -> list[dict[str, Any]]:
    return [m["system"] for m in h.client.sent if m.get("id") == request_id and m.get("type") == "system"
            and m["system"].get("domain") == "task"]


def _result(h: RunHarness, request_id: str = _RID) -> dict[str, Any] | None:
    return next((m["result"] for m in h.client.sent if m.get("id") == request_id and m.get("type") == "result"), None)


def _folder_then_answer(tmp_path: Path):
    def script(c: ModelCall) -> dict[str, Any]:
        if not c.function_responses():
            return call("files", action="create_folder", path=str(tmp_path / "alpha"))
        return text("Made the folder.")
    return script


async def _finished(h: RunHarness, request_id: str = _RID) -> dict[str, Any]:
    await h.wait_for(lambda: any(e["action"] == "finished" for e in _task_events(h, request_id)), timeout=15)
    return next(e for e in _task_events(h, request_id) if e["action"] == "finished")["payload"]


@pytest.mark.asyncio
async def test_a_prompt_is_one_task_from_started_to_finished(monkeypatch, tmp_path: Path) -> None:
    async with RunHarness(monkeypatch, tmp_path, _folder_then_answer(tmp_path)) as h:
        assert "system.task_events" in h.server.features
        await h.prompt(_RID, "Make a folder called alpha")
        finished = await _finished(h)
        events = _task_events(h)
        assert events[0]["action"] == "started" and events[-1]["action"] == "finished"
        task_ids = {e["payload"]["task_id"] for e in events}
        assert len(task_ids) == 1 and next(iter(task_ids)).startswith("task-")
        seqs = [e["payload"].get("task_seq", e.get("task_seq")) for e in events]
        assert all(isinstance(s, int) for s in seqs) and seqs == sorted(set(seqs))
        assert finished["outcome"] == "succeeded" and finished["ending"] == "completed"
        assert isinstance(finished.get("usage"), dict)  # Session 7's frozen per-prompt snapshot
        result = _result(h)
        assert result is not None and result.get("task_id") == next(iter(task_ids))


@pytest.mark.asyncio
async def test_no_task_event_or_receipt_byte_carries_the_owners_text(monkeypatch, tmp_path: Path) -> None:
    secret = "secret plan /Users/owner/private-folder"

    def broken(c: ModelCall) -> dict[str, Any]:  # a problem makes the task worth a receipt
        raise RuntimeError("the model call failed")

    async with RunHarness(monkeypatch, tmp_path, broken) as h:
        await h.prompt(_RID, secret)
        await _finished(h)
        assert all(secret not in json.dumps(e) and "/Users/owner" not in json.dumps(e) for e in _task_events(h))
        receipts = tmp_path / "receipts"
        files = [p for p in receipts.iterdir() if p.name.startswith("task-")]
        assert files, "the receipt is saved"
        for path in files:
            assert stat.S_IMODE(os.stat(path).st_mode) == 0o600
            assert b"secret" not in path.read_bytes()  # sealed, not plaintext
        assert stat.S_IMODE(os.stat(receipts).st_mode) == 0o700


class _Holds:
    def __init__(self) -> None:
        self.entered, self.release = asyncio.Event(), asyncio.Event()

    async def execute(self, arguments: dict[str, Any], *, ctx: Any) -> Any:
        self.entered.set()
        await self.release.wait()
        return Success({"ok": True, "output": "saved"})


@pytest.mark.asyncio
async def test_the_owners_stop_finishes_stopped_by_you(monkeypatch, tmp_path: Path) -> None:
    notes = _Holds()

    def script(c: ModelCall) -> dict[str, Any]:
        return call("manage_notes", action="create", content="x") if not c.function_responses() else text("ok")

    async with RunHarness(monkeypatch, tmp_path, script, plugins={"manage_notes": notes}) as h:
        await h.prompt(_RID, "Write a note")
        await asyncio.wait_for(notes.entered.wait(), 10)
        await h.server.handlers["cancel"](
            IncomingRequest(id="cancel-1", method="cancel", params={"request_id": _RID}), h.client)
        finished = await _finished(h)
        assert (finished["outcome"], finished["ending"]) == ("stoppedByYou", "cancelled")


@pytest.mark.asyncio
async def test_a_failed_model_call_finishes_failed_with_its_problem(monkeypatch, tmp_path: Path) -> None:
    def broken(c: ModelCall) -> dict[str, Any]:
        raise RuntimeError("the model call failed")

    async with RunHarness(monkeypatch, tmp_path, broken) as h:
        await h.prompt(_RID, "Do something")
        finished = await _finished(h)
        assert finished["outcome"] == "failed" and finished["problem_codes"] == ["internal"]


@pytest.mark.asyncio
async def test_a_model_claiming_work_leaves_no_receipt_but_a_failed_task_is_listed(monkeypatch, tmp_path: Path) -> None:
    """Host facts only: the model saying "Moved 900 files" while calling nothing counts zero and
    leaves no receipt; a task with a problem is listed with its title and outcome."""
    def script(c: ModelCall) -> dict[str, Any]:
        if "Sort my Photos" in c.task_text:
            raise RuntimeError("the model call failed")
        return text("Moved 900 files.")

    async with RunHarness(monkeypatch, tmp_path, script) as h:
        await h.prompt(_RID, "Tidy my Downloads")
        finished = await _finished(h)
        assert finished["outcome"] == "succeeded" and all(v == 0 for v in finished["counts"].values())
        journal = h.orchestrator._task_journal
        assert (await journal.list_summaries(session_id=None, before_ms=None, limit=10))[0] == []
        await h.prompt("prompt-task-2", "Sort my Photos")
        await _finished(h, "prompt-task-2")
        summaries, _ = await journal.list_summaries(session_id=None, before_ms=None, limit=10)
        assert [(s.title, s.outcome, s.first_problem) for s in summaries] == [("Sort my Photos", "failed", "internal")]
