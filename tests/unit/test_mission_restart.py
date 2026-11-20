"""Session 3 (item 1), end to end: a run's report and a comparison survive a backend restart.

Two real backends (RunHarness) over the same state and memory folders: the first runs two
tasks; the second, which holds no runs in memory, still reports and compares them from the
text-free run index (`mission/runs.json`) and the run's own conversation in the encrypted
store.
"""

from __future__ import annotations

import asyncio
import json
from typing import Any

import pytest

from tests.unit.runs_harness import ModelCall, RunHarness, call, text
from tests.unit.test_memory_session_history_rpc_regression import _FakeServer

TASKS = {"Make the alpha folder": ("alpha", "Alpha is ready."),
         "Make the beta folder": ("beta", "Beta is ready.\nIt is empty.")}


def _task(model_call: ModelCall) -> str:
    """The prompt's own request. Session 7 keeps it whole in [CURRENT_USER_REQUEST] (and no
    longer repeats it as an unfinished request); the older anchor is still understood."""
    task = model_call.task_text
    start, end = "[CURRENT_USER_REQUEST]\n", "\n[/CURRENT_USER_REQUEST]"
    if start in task:
        return task[task.index(start) + len(start):].split(end, 1)[0]
    marker = "event=request: "
    return task[task.index(marker) + len(marker):].split("\n", 1)[0] if marker in task else task


def _script(tmp_path: Any) -> Any:
    def script(model_call: ModelCall) -> dict[str, Any]:
        folder, answer = next(v for k, v in TASKS.items() if _task(model_call).startswith(k))
        if not model_call.function_responses():
            return call("files", action="create_folder", path=str(tmp_path / folder))
        return text(answer)
    return script


def _state(h: RunHarness, run_id: str) -> str:
    return str(h.run_manager.get(run_id).state.value)


def _table(markdown: str) -> str:
    return markdown[:markdown.index("\n## ")]


def _section(markdown: str, heading: str) -> str:
    start = markdown.index(f"## {heading}\n")
    end = markdown.find("\n## ", start + 1)
    return markdown[start:end if end != -1 else markdown.index("\n---\n")]


@pytest.mark.asyncio
async def test_report_and_compare_survive_a_backend_restart(monkeypatch, tmp_path):
    # The harness hands over the server once its handlers exist; main starts the mission
    # services (which load the run index) just before it starts the server, so wait for that.
    started = asyncio.Event()
    original_start = _FakeServer.start

    async def start(server: _FakeServer) -> None:
        started.set()
        await original_start(server)

    monkeypatch.setattr(_FakeServer, "start", start)
    async with RunHarness(monkeypatch, tmp_path, _script(tmp_path)) as h:
        ids = []
        for task in TASKS:
            run_id = (await h.call("run.start", {"task": task}))["run"]["id"]
            await h.wait_for(lambda run_id=run_id: _state(h, run_id) == "done", timeout=10)
            ids.append(run_id)
        a, b = ids
        live = (await h.call("run.report", {"run_id": a}))["markdown"]
        assert isinstance(h.run_manager.session_of(a), str)
        assert h.run_manager.session_of("run-" + "0" * 32) is None

    index = json.loads((tmp_path / "mission" / "runs.json").read_text())
    assert [entry["run_id"] for entry in index["runs"]] == [a, b]
    assert "alpha" not in json.dumps(index) and "Alpha" not in json.dumps(index)

    started.clear()
    async with RunHarness(monkeypatch, tmp_path, _script(tmp_path)) as h2:
        await asyncio.wait_for(started.wait(), 10)
        assert h2.run_manager.list() == []          # a real restart: no run is in memory
        report = await h2.call("run.report", {"run_id": a})
        md = report["markdown"]
        assert report["title"] == "Make the alpha folder"
        assert _table(md) == _table(live)           # state, times, model, tokens, approvals
        assert "| State | Done |" in md
        assert _section(md, "Steps") == "## Steps\n\n1. files\n"
        assert _section(md, "Result") == "## Result\n\nAlpha is ready.\n"

        compared = await h2.call("run.compare", {"a": a, "b": b})
        assert (compared["a"]["answer"], compared["b"]["answer"]) == (
            "Alpha is ready.", "Beta is ready.\nIt is empty.")
        assert [(d["op"], d["text"]) for d in compared["answer_diff"]] == [
            ("removed", "Alpha is ready."), ("added", "Beta is ready."), ("added", "It is empty.")]
        assert compared["a"]["steps"] == 1 and compared["b"]["state"] == "done"

        unknown = await h2.call("run.report", {"run_id": "run-" + "0" * 32})
        assert unknown["error"]["data"]["reason"] == "not_found"


@pytest.mark.asyncio
async def test_a_run_still_working_at_shutdown_is_indexed_as_stopped(monkeypatch, tmp_path):
    # Session 2's soak gate: a run working when the backend stopped never reached the index,
    # so after a restart it was gone from reports instead of reading as stopped.
    import threading

    held = threading.Event()

    def hold(model_call: ModelCall) -> dict[str, Any]:
        held.wait(20)
        return text("Too late.")

    try:
        async with RunHarness(monkeypatch, tmp_path, hold) as h:
            run_id = (await h.call("run.start", {"task": "Hold the line"}))["run"]["id"]
            await h.wait_for(lambda: _state(h, run_id) == "working", timeout=20)
    finally:
        held.set()
    index = json.loads((tmp_path / "mission" / "runs.json").read_text())
    assert [(entry["run_id"], entry["state"], entry["interrupted"])
            for entry in index["runs"]] == [(run_id, "stopped", True)]
