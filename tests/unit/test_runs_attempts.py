"""Each prompt a run starts has its own request id; Resume reopens a stopped or failed run.

A rewind or a resume starts the run's prompt again in the same conversation. The store keys
progress by request id and refuses a reused id with new content (an integrity guard), so
every start gets ``<run id>.<n>`` while the run keeps its id.
"""

from __future__ import annotations

import asyncio
from typing import Any

import pytest

from agent_host.contracts.types.runs import RunEventKind, RunId, run_id_of, run_prompt_id
from tests.unit.runs_harness import ModelCall, RunHarness, call, text

_RUN = "run-" + "a" * 32


def test_prompt_ids_name_their_run():
    assert run_prompt_id(RunId(_RUN), 1) == _RUN
    assert run_prompt_id(RunId(_RUN), 3) == _RUN + ".3"
    assert run_id_of(_RUN) == _RUN and run_id_of(_RUN + ".12") == _RUN
    for other in ("chat-1", _RUN + ".", _RUN + ".0", _RUN + ".x", _RUN + ".1234567", None, 7):
        assert run_id_of(other) is None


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


def _state(h: RunHarness, run_id: str) -> str:
    return str(h.run_manager.get(run_id).state.value)


def _errors(h: RunHarness, run_id: str) -> list[str]:
    run = h.run_manager._runs[RunId(run_id)]
    return [str(e.payload.get("message")) for e in run.events if e.kind is RunEventKind.ERROR]


def _progress_request_ids(h: RunHarness, session_id: str) -> set[str]:
    store = h.orchestrator._memory_manager.store
    with store._db_connection() as conn:
        rows = conn.execute("SELECT request_id FROM conversation_progress WHERE session_id = ?",
                            (store._canonical_session_id(session_id),)).fetchall()
    return {row["request_id"] for row in rows}


@pytest.mark.asyncio
async def test_rewinding_an_ended_run_twice_continues_under_fresh_request_ids(
        monkeypatch, tmp_path):
    (tmp_path / "notes.txt").write_text("hello", encoding="utf-8")
    async with RunHarness(monkeypatch, tmp_path, _files_script(tmp_path)) as h:
        run_id = (await h.call("run.start", {"task": "Summarize and tidy the notes"}))["run"]["id"]
        await h.wait_for(lambda: _state(h, run_id) == "done", timeout=10)
        for attempt in (2, 3):
            first = h.run_manager.get(run_id).checkpoints[0]
            await h.call("run.rewind", {"id": run_id, "checkpoint": first.checkpoint})
            await h.wait_for(lambda: _state(h, run_id) in {"done", "failed"}, timeout=10)
            assert (_state(h, run_id), _errors(h, run_id)) == ("done", [])
            assert h.run_manager._runs[RunId(run_id)].attempts == attempt
        session_id = h.run_manager._runs[RunId(run_id)].session_id
        assert _progress_request_ids(h, session_id) == {run_id, run_id + ".2", run_id + ".3"}


@pytest.mark.asyncio
async def test_rewinding_a_working_run_keeps_its_prompt_and_finishes(monkeypatch, tmp_path):
    (tmp_path / "notes.txt").write_text("hello", encoding="utf-8")
    entered, release = asyncio.Event(), asyncio.Event()

    class SlowNotes:
        async def execute(self, arguments: dict[str, Any], *, ctx: Any) -> Any:
            from agent_host.contracts.types.result import Success
            entered.set()
            await release.wait()
            return Success({"ok": True, "output": "saved"})

    def script(c: ModelCall) -> dict[str, Any]:
        done = len(c.function_responses())
        if done == 0:
            return call("files", action="create_folder", path=str(tmp_path / "alpha"))
        if done == 1:
            return call("manage_notes", action="create", content="x")
        return text("done")

    async with RunHarness(monkeypatch, tmp_path, script, plugins={"manage_notes": SlowNotes()}) as h:
        run_id = (await h.call("run.start", {"task": "Summarize into a note"}))["run"]["id"]
        await asyncio.wait_for(entered.wait(), 5)
        first = h.run_manager.get(run_id).checkpoints[0]
        await h.call("run.rewind", {"id": run_id, "checkpoint": first.checkpoint})
        release.set()
        await h.wait_for(lambda: _state(h, run_id) in {"done", "failed"}, timeout=10)
        assert (_state(h, run_id), _errors(h, run_id)) == ("done", [])


@pytest.mark.asyncio
async def test_a_stopped_run_resumes_with_its_whole_history_and_finishes(monkeypatch, tmp_path):
    (tmp_path / "notes.txt").write_text("hello", encoding="utf-8")
    entered, release = asyncio.Event(), asyncio.Event()

    class SlowNotes:
        async def execute(self, arguments: dict[str, Any], *, ctx: Any) -> Any:
            from agent_host.contracts.types.result import Success
            entered.set()
            await release.wait()
            return Success({"ok": True, "output": "saved"})

    def script(c: ModelCall) -> dict[str, Any]:
        done = len(c.function_responses())
        if done == 0:
            return call("files", action="create_folder", path=str(tmp_path / "alpha"))
        if done == 1:
            return call("manage_notes", action="create", content="x")
        return text(f"finished after {done} steps")

    async with RunHarness(monkeypatch, tmp_path, script, plugins={"manage_notes": SlowNotes()}) as h:
        run_id = (await h.call("run.start", {"task": "Summarize into a note"}))["run"]["id"]
        await asyncio.wait_for(entered.wait(), 5)
        await h.call("run.stop", {"id": run_id})
        await h.wait_for(lambda: _state(h, run_id) == "stopped", timeout=10)
        release.set()
        calls_before = len(h.model_calls)
        reply = await h.call("run.resume", {"id": run_id})
        assert reply["run"]["id"] == run_id
        await h.wait_for(lambda: _state(h, run_id) in {"done", "failed"}, timeout=10)
        assert (_state(h, run_id), _errors(h, run_id)) == ("done", [])
        resumed = h.model_calls[calls_before]
        # The task, the folder step and its answer are kept (no undo); the stopped call is not.
        assert resumed.function_responses()[0]["ok"] is True
        assert resumed.user_texts()[-1] == "[Owner steering] Go on from where you stopped."
        assert (tmp_path / "alpha").is_dir()


@pytest.mark.asyncio
async def test_resume_refuses_runs_that_are_still_going_or_finished(monkeypatch, tmp_path):
    (tmp_path / "notes.txt").write_text("hello", encoding="utf-8")
    async with RunHarness(monkeypatch, tmp_path, _files_script(tmp_path)) as h:
        run_id = (await h.call("run.start", {"task": "Summarize and tidy the notes"}))["run"]["id"]
        await h.wait_for(lambda: _state(h, run_id) == "done", timeout=10)
        done = await h.call("run.resume", {"id": run_id})
        assert done["error"]["data"]["reason"] == "invalid_params"
        missing = await h.call("run.resume", {"id": "run-" + "b" * 32})
        assert missing["error"]["data"]["reason"] == "not_found"


@pytest.mark.asyncio
async def test_a_resumed_runs_approval_card_is_answered_by_its_new_prompt_id(
        monkeypatch, tmp_path):
    from agent_host.ipc.protocol import IncomingRequest

    entered, release = asyncio.Event(), asyncio.Event()
    resumed = False

    class SlowNotes:
        async def execute(self, arguments: dict[str, Any], *, ctx: Any) -> Any:
            from agent_host.contracts.types.result import Success
            entered.set()
            await release.wait()
            return Success({"ok": True, "output": "saved"})

    permission = {
        "tool": "manage_notes", "action": "create",
        "resource": {"kind": "note", "value": "fixture-note"},
        "purpose": "Create the note the owner asked for.",
        "consequence": "No note is created if denied.", "scope": "single",
    }

    def script(c: ModelCall) -> dict[str, Any]:
        done = len(c.function_responses())
        if done == 0:
            return call("files", action="create_folder", path=str(tmp_path / "alpha"))
        if done == 1:
            return call("request_permission", **permission) if resumed else call(
                "manage_notes", action="create", content="x")
        return text("finished")

    async with RunHarness(monkeypatch, tmp_path, script, plugins={"manage_notes": SlowNotes()}) as h:
        run_id = (await h.call("run.start", {"task": "Summarize into a note"}))["run"]["id"]
        await asyncio.wait_for(entered.wait(), 5)
        await h.call("run.stop", {"id": run_id})
        await h.wait_for(lambda: _state(h, run_id) == "stopped", timeout=10)
        release.set()
        resumed = True
        await h.call("run.resume", {"id": run_id})
        await h.wait_for(lambda: h.run_manager.get(run_id).approvals_waiting == 1, timeout=10)
        run = h.run_manager._runs[RunId(run_id)]
        card = [e.payload for e in run.events if e.kind is RunEventKind.APPROVAL][-1]
        assert card["approval_id"] == run_id + ".2"
        await h.server.handlers["tool.confirm"](IncomingRequest(
            id="ok", method="tool.confirm",
            params={"request_id": card["approval_id"], "approved": True}), h.client)
        await h.wait_for(lambda: _state(h, run_id) in {"done", "failed"}, timeout=10)
        assert (_state(h, run_id), _errors(h, run_id)) == ("done", [])
