"""A run's attached files (``RunSpec.input_paths``) reach its prompt, under the chat's checks.

The run contract only shapes the list (at most 100 non-empty strings, like ``prompt``); the
prompt handler's own checks (always-blocked paths, allowed roots, existence) decide every path
at prompt time, so a run can never attach what the chat couldn't.
"""

from __future__ import annotations

from pathlib import Path
from typing import Any

import pytest

from agent_host.contracts.types.runs import (
    MAX_INPUT_PATH_CHARS, MAX_INPUT_PATHS, RunEventKind, RunId, RunSpec,
)
from agent_host.core.runs.prompt_executor import PromptRunExecutor
from tests.unit.runs_harness import ModelCall, RunHarness, text


def test_input_paths_round_trip_and_are_omitted_when_empty() -> None:
    spec = RunSpec.from_wire({"task": "Summarize these", "input_paths": ["/tmp/a.pdf", "/tmp/b.txt"]})
    assert spec.input_paths == ("/tmp/a.pdf", "/tmp/b.txt")
    assert spec.to_wire()["input_paths"] == ["/tmp/a.pdf", "/tmp/b.txt"]
    assert "input_paths" not in RunSpec(task="Summarize").to_wire()  # fixtures stay as they were
    assert RunSpec.from_wire(spec.to_wire()) == spec


@pytest.mark.parametrize(("raw", "message"), [
    ("/tmp/a.pdf", "input_paths must be a list of paths"),
    (["/tmp/a"] * (MAX_INPUT_PATHS + 1), f"input_paths has more than {MAX_INPUT_PATHS} paths"),
    (["/tmp/a", "  "], "input_paths[1] must be a non-empty path"),
    (["/tmp/a", 7], "input_paths[1] must be a non-empty path"),
    (["/tmp/a\x00b"], "input_paths[0] must be a non-empty path"),
    (["/" + "a" * MAX_INPUT_PATH_CHARS], f"input_paths[0] is longer than {MAX_INPUT_PATH_CHARS} characters"),
])
def test_run_start_refuses_a_malformed_list(raw: object, message: str) -> None:
    with pytest.raises(ValueError, match=message.replace("[", r"\[").replace("]", r"\]")):
        RunSpec.from_wire({"task": "Summarize", "input_paths": raw})


def test_exactly_the_cap_is_accepted() -> None:
    paths = tuple(f"/tmp/{i}.txt" for i in range(MAX_INPUT_PATHS))
    assert RunSpec(task="Summarize", input_paths=paths).input_paths == paths


@pytest.mark.asyncio
async def test_the_run_prompt_carries_its_input_paths() -> None:
    seen: list[dict[str, Any]] = []

    async def handle_prompt(request: Any, client: Any) -> None:
        seen.append(dict(request.params))

    class Memory:
        def create_session(self, **_kw: Any) -> Any:
            return type("S", (), {"session_id": "s-1"})()

        def get_session(self, _sid: str) -> Any:
            return object()

    class Handle:
        run_id = RunId("run-" + "f" * 32)
        prompt_id = run_id
        spec = RunSpec(task="Summarize these", input_paths=("/tmp/a.pdf",))
        client = None
        background = True
        stopping = False
        session_id = None

        def begin_invocation(self) -> None:
            pass

    executor = PromptRunExecutor(handle_prompt=handle_prompt, handle_cancel=handle_prompt,
                                 memory=Memory(), active_tasks={})
    await executor.execute(Handle())  # type: ignore[arg-type]
    assert seen[0]["input_paths"] == ["/tmp/a.pdf"]


def _state(h: RunHarness, run_id: str) -> str:
    return str(h.run_manager.get(run_id).state.value)


def _errors(h: RunHarness, run_id: str) -> list[str]:
    run = h.run_manager._runs[RunId(run_id)]
    return [str(e.payload.get("message")) for e in run.events if e.kind is RunEventKind.ERROR]


@pytest.mark.asyncio
async def test_an_attached_file_reaches_the_runs_prompt(monkeypatch, tmp_path: Path) -> None:
    report = tmp_path / "report.txt"
    report.write_text("Q3 numbers", encoding="utf-8")

    def script(_c: ModelCall) -> dict[str, Any]:
        return text("Summarized.")

    async with RunHarness(monkeypatch, tmp_path, script) as h:
        run_id = (await h.call("run.start", {"task": "Summarize the attached report",
                                             "input_paths": [str(report)]}))["run"]["id"]
        await h.wait_for(lambda: _state(h, run_id) in {"done", "failed"}, timeout=10)
        assert (_state(h, run_id), _errors(h, run_id)) == ("done", [])
        first = h.model_calls[0].task_text
        assert f"- {report.resolve()}" in first and "Summarize the attached report" in first


@pytest.mark.asyncio
async def test_an_always_blocked_attachment_fails_the_run_before_any_model_call(
        monkeypatch, tmp_path: Path) -> None:
    def script(_c: ModelCall) -> dict[str, Any]:
        return text("must not be reached")

    async with RunHarness(monkeypatch, tmp_path, script) as h:
        run_id = (await h.call("run.start", {"task": "Read my key",
                                             "input_paths": [str(Path.home() / ".ssh" / "id_rsa")]}))["run"]["id"]
        await h.wait_for(lambda: _state(h, run_id) in {"done", "failed"}, timeout=10)
        assert _state(h, run_id) == "failed"
        assert h.model_calls == []
        error = h.run_manager.get(run_id).error or ""  # what the card shows
        assert error.startswith("Invalid request: Invalid input_paths[0]: Path '"), error
        assert ".ssh/id_rsa' is in an always-blocked location (~/.ssh)" in error


@pytest.mark.asyncio
async def test_an_attachment_outside_the_allowed_folders_fails_the_run(monkeypatch, tmp_path: Path) -> None:
    outside = tmp_path.parent / f"{tmp_path.name}-outside.txt"
    outside.write_text("not granted", encoding="utf-8")

    def script(_c: ModelCall) -> dict[str, Any]:
        return text("must not be reached")

    try:
        async with RunHarness(monkeypatch, tmp_path, script) as h:
            run_id = (await h.call("run.start", {"task": "Summarize it",
                                                 "input_paths": [str(outside)]}))["run"]["id"]
            await h.wait_for(lambda: _state(h, run_id) in {"done", "failed"}, timeout=10)
            assert (_state(h, run_id), h.model_calls) == ("failed", [])
            error = h.run_manager.get(run_id).error or ""
            assert error == (f"Invalid request: Invalid input_paths[0]: Path '{outside.resolve()}' "
                             f"is outside allowed roots: {tmp_path.resolve()}"), error
    finally:
        outside.unlink()
