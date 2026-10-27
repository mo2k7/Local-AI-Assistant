"""Rewind undoes an approved plan the run applied after the checkpoint (the files engine's
owner-side undo, each op re-checked), on the real backend."""

from __future__ import annotations

from pathlib import Path
from typing import Any

import pytest

from agent_host.contracts.types.ipc_messages import IncomingRequest
from agent_host.contracts.types.runs import RunEventKind, RunId
from tests.unit.runs_harness import ModelCall, RunHarness, call, text


def _state(h: RunHarness, run_id: str) -> str:
    return str(h.run_manager.get(run_id).state.value)


def _errors(h: RunHarness, run_id: str) -> list[str]:
    run = h.run_manager._runs[RunId(run_id)]
    return [str(e.payload.get("message")) for e in run.events if e.kind is RunEventKind.ERROR]


def _find(value: Any, key: str) -> Any:
    if isinstance(value, dict):
        if key in value:
            return value[key]
        for child in value.values():
            if (found := _find(child, key)) is not None:
                return found
    if isinstance(value, list):
        for child in value:
            if (found := _find(child, key)) is not None:
                return found
    return None


def _plan_script(tmp_path: Path) -> Any:
    """Step 1 makes a folder (the checkpoint follows it); then a plan moves notes.txt into
    it, the owner approves, and the run answers."""
    def script(c: ModelCall) -> dict[str, Any]:
        responses = c.function_responses()
        if not responses:
            return call("files", action="create_folder", path=str(tmp_path / "alpha"))
        if len(responses) == 1:
            return call("files", action="propose", ops=[
                {"op": "move", "from": str(tmp_path / "notes.txt"), "to": str(tmp_path / "alpha/notes.txt")}])
        if len(responses) == 2:
            return call("files", action="apply", plan_id=_find(responses[1], "plan_id"))
        return text("Moved the notes.")
    return script


async def _run_and_approve(h: RunHarness) -> str:
    run_id = (await h.call("run.start", {"task": "Put the notes in alpha"}))["run"]["id"]

    def card() -> str | None:
        run = h.run_manager._runs[RunId(run_id)]
        ids = [e.payload.get("approval_id") for e in run.events if e.kind is RunEventKind.APPROVAL]
        return ids[-1] if ids else None

    await h.wait_for(lambda: card() is not None, timeout=10)
    await h.server.handlers["tool.confirm"](IncomingRequest(
        id="approve", method="tool.confirm", params={"request_id": card(), "approved": True}), h.client)
    await h.wait_for(lambda: _state(h, run_id) in {"done", "failed"}, timeout=10)
    assert (_state(h, run_id), _errors(h, run_id)) == ("done", [])
    return run_id


@pytest.mark.asyncio
async def test_rewind_puts_an_approved_plans_files_back(monkeypatch, tmp_path: Path) -> None:
    (tmp_path / "notes.txt").write_text("hello", encoding="utf-8")
    async with RunHarness(monkeypatch, tmp_path, _plan_script(tmp_path)) as h:
        run_id = await _run_and_approve(h)
        assert (tmp_path / "alpha/notes.txt").exists() and not (tmp_path / "notes.txt").exists()
        first = h.run_manager.get(run_id).checkpoints[0]
        reply = await h.call("run.rewind", {"id": run_id, "checkpoint": first.checkpoint})
        assert reply["undone"] == 1
        assert (tmp_path / "notes.txt").read_text(encoding="utf-8") == "hello"
        assert not (tmp_path / "alpha/notes.txt").exists()
        assert (tmp_path / "alpha").is_dir()  # made before the checkpoint: kept
        assert not any("approved plan" in e for e in _errors(h, run_id))


@pytest.mark.asyncio
async def test_rewind_says_why_an_approved_change_stays(monkeypatch, tmp_path: Path) -> None:
    (tmp_path / "notes.txt").write_text("hello", encoding="utf-8")
    async with RunHarness(monkeypatch, tmp_path, _plan_script(tmp_path)) as h:
        run_id = await _run_and_approve(h)
        (tmp_path / "alpha/notes.txt").write_text("the owner's edit", encoding="utf-8")
        first = h.run_manager.get(run_id).checkpoints[0]
        reply = await h.call("run.rewind", {"id": run_id, "checkpoint": first.checkpoint})
        assert reply["undone"] == 0
        assert (tmp_path / "alpha/notes.txt").read_text(encoding="utf-8") == "the owner's edit"
        assert "Can't undo notes.txt: it changed since." in _errors(h, run_id)
