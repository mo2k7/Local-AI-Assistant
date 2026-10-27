"""Rewind: undo the run's file changes after a checkpoint, cut the conversation back, resume."""

from __future__ import annotations

from typing import Any

import pytest
from google.genai import types

from agent_host.contracts.types.runs import RunEventKind
from agent_host.core.runs.rewind import changes_not_undoable, proposed_plans_after, undo_tokens_after
from tests.unit.runs_harness import ModelCall, RunHarness, call, text


def _call(name: str, **args: Any) -> types.Content:
    return types.Content(role="model", parts=[types.Part(
        function_call=types.FunctionCall(name=name, args=args))])


def _response(name: str, response: dict[str, Any]) -> types.Content:
    return types.Content(role="user", parts=[types.Part.from_function_response(
        name=name, response=response)])


def test_undo_tokens_after_the_checkpoint_newest_first():
    history = [
        types.Content(role="user", parts=[types.Part.from_text(text="task")]),
        _call("files", action="create_folder", path="/x/a"),
        _response("files", {"ok": True, "output": {"path": "/x/a", "undo_token": "t1"}}),
        _call("files", action="rename", path="/x/n.txt", new_name="m.txt"),
        _response("files", {"ok": True, "output": {"path": "/x/m.txt", "undo_token": "t2"}}),
        _call("shell", action="run", command="touch /x/z"),
        _response("shell", {"ok": True, "output": "done"}),
        _call("files", action="apply", plan_id="p1"),
        _response("files", {"ok": True, "output": {"results": [{"undo_token": "t3"}]}}),
    ]
    assert undo_tokens_after(history, 3) == ["t3", "t2"]
    assert undo_tokens_after(history, 1) == ["t3", "t2", "t1"]
    assert changes_not_undoable(history, 3) == 1  # the shell command (plans are undone now)
    assert changes_not_undoable(history, 9) == 0


def test_proposed_plans_after_the_checkpoint():
    history = [
        types.Content(role="user", parts=[types.Part.from_text(text="task")]),
        _call("files", action="propose", ops=[]),
        _response("files", {"ok": True, "output": {"plan_id": "plan-a", "approval_required": True}}),
        _call("files", action="propose", ops=[]),
        _response("files", {"ok": True, "output": {"plan_id": "plan-b", "approval_required": True}}),
        _call("shell", action="run", command="ls"),
        _response("shell", {"ok": True, "output": {"plan_id": "not-a-files-plan"}}),
    ]
    assert proposed_plans_after(history, 1) == ["plan-a", "plan-b"]
    assert proposed_plans_after(history, 3) == ["plan-b"]


def _files_script(tmp_path: Any) -> Any:
    def script(c: ModelCall) -> dict[str, Any]:
        done = len(c.function_responses())
        if done == 0:
            return call("files", action="create_folder", path=str(tmp_path / "alpha"))
        if done == 1:
            return call("files", action="rename", path=str(tmp_path / "notes.txt"),
                        new_name="renamed.txt")
        return text(f"finished after {done} steps")
    return script


async def _run_to_done(h: RunHarness, task: str) -> str:
    run_id = (await h.call("run.start", {"task": task}))["run"]["id"]
    await h.wait_for(lambda: h.run_manager.get(run_id).state.value == "done", timeout=10)
    return run_id


@pytest.mark.asyncio
async def test_rewind_restores_files_and_truncates_history(monkeypatch, tmp_path):
    (tmp_path / "notes.txt").write_text("hello", encoding="utf-8")
    async with RunHarness(monkeypatch, tmp_path, _files_script(tmp_path)) as h:
        run_id = await _run_to_done(h, "Summarize and tidy the notes")
        assert (tmp_path / "renamed.txt").exists() and (tmp_path / "alpha").is_dir()
        checkpoints = h.run_manager.get(run_id).checkpoints
        first = checkpoints[0]
        assert (first.step, first.label) == (1, "After files")
        calls_before = len(h.model_calls)
        reply = await h.call("run.rewind", {"id": run_id, "checkpoint": first.checkpoint})
        assert reply["undone"] == 1
        assert (tmp_path / "notes.txt").read_text(encoding="utf-8") == "hello"
        assert not (tmp_path / "renamed.txt").exists()
        assert (tmp_path / "alpha").is_dir()  # before the checkpoint: kept
        await h.wait_for(lambda: h.run_manager.get(run_id).state.value == "done", timeout=10)
        resumed = h.model_calls[calls_before]
        assert len(resumed.contents or []) == 3  # user task, files call, files response
        assert [c.checkpoint for c in h.run_manager.get(run_id).checkpoints][0] == first.checkpoint


@pytest.mark.asyncio
async def test_rewind_reports_changes_it_cannot_undo(monkeypatch, tmp_path):
    (tmp_path / "notes.txt").write_text("hello", encoding="utf-8")
    async with RunHarness(monkeypatch, tmp_path, _files_script(tmp_path)) as h:
        run_id = await _run_to_done(h, "Summarize and tidy the notes")
        (tmp_path / "renamed.txt").write_text("the owner edited this", encoding="utf-8")
        first = h.run_manager.get(run_id).checkpoints[0]
        reply = await h.call("run.rewind", {"id": run_id, "checkpoint": first.checkpoint})
        assert reply["undone"] == 0
        assert (tmp_path / "renamed.txt").read_text(encoding="utf-8") == "the owner edited this"
        errors = [e.payload["message"] async for e in h.run_manager.subscribe(run_id)
                  if e.kind is RunEventKind.ERROR]
        assert errors and errors[-1] == "Can't undo notes.txt: it changed since."


@pytest.mark.asyncio
async def test_rewind_unknown_checkpoint_is_refused(monkeypatch, tmp_path):
    async with RunHarness(monkeypatch, tmp_path, lambda c: text("ok")) as h:
        run_id = await _run_to_done(h, "Summarize it")
        reply = await h.call("run.rewind", {"id": run_id, "checkpoint": "ckpt-0042"})
        assert reply["error"]["data"] == {"reason": "not_found", "what": "checkpoint"}
