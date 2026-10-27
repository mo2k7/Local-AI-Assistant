"""Runs execute through the real prompt pipeline behind a translating client."""

from __future__ import annotations

import asyncio
import json
import time
from typing import Any

import pytest

from agent_host.contracts.types.result import Success
from agent_host.contracts.types.runs import EVENT_PAYLOAD_KEYS, RunEventKind, RunSpec, RunState
from agent_host.core.runs.prompt_executor import PromptRunExecutor
from agent_host.core.runs.run_manager import RunManager
from agent_host.core.tool_scheduler import ConcurrencyGovernor, GovernorConfig
from agent_host.ipc.protocol import IncomingRequest
from tests.unit.runs_harness import ModelCall, RunHarness, call, text


class _WallClock:
    def wall_ms(self) -> int:
        return time.time_ns() // 1_000_000

    def monotonic_ms(self) -> int:
        return time.monotonic_ns() // 1_000_000


def _wire(h: RunHarness, *, limit: float = 6, requeue_delay_ms: int = 50) -> RunManager:
    orchestrator = h.orchestrator
    executor = PromptRunExecutor(
        handle_prompt=h.server.handlers["prompt"], handle_cancel=h.server.handlers["cancel"],
        memory=orchestrator._memory_manager, active_tasks=orchestrator._active_prompt_tasks)
    manager = RunManager(
        executor=executor, clock=_WallClock(), requeue_delay_ms=requeue_delay_ms,
        governor=ConcurrencyGovernor(GovernorConfig(baseline=limit, floor=1, ceiling=limit)))
    orchestrator._run_hooks = manager.hooks_for
    return manager


async def _until(manager: RunManager, run_id: str, *states: RunState, timeout: float = 5) -> None:
    deadline = time.monotonic() + timeout
    while manager.get(run_id).state not in states:
        if time.monotonic() > deadline:
            raise AssertionError(f"{run_id}: {manager.get(run_id).state} not in {states}")
        await asyncio.sleep(0.01)


async def _events(manager: RunManager, run_id: str) -> list[Any]:
    return [event async for event in manager.subscribe(run_id)]


class _SlowNotes:
    def __init__(self, delay: float = 0.05, block: asyncio.Event | None = None) -> None:
        self.delay, self.block = delay, block
        self.active = self.peak = 0

    async def execute(self, arguments: dict[str, Any], *, ctx: Any) -> Any:
        self.active += 1
        self.peak = max(self.peak, self.active)
        try:
            if self.block is not None:
                await self.block.wait()
            await asyncio.sleep(self.delay)
        finally:
            self.active -= 1
        return Success({"ok": True, "output": f"Saved {arguments.get('content')}"})


def _notes_then_answer(c: ModelCall) -> dict[str, Any]:
    tag = "Alpha" if "Alpha" in c.task_text else "Beta"
    if not c.function_responses():
        return call("manage_notes", action="create", content=tag)
    return text(f"{tag} finished")


@pytest.mark.asyncio
async def test_two_runs_progress_concurrently(monkeypatch, tmp_path):
    notes = _SlowNotes(delay=0.2)
    async with RunHarness(monkeypatch, tmp_path, _notes_then_answer,
                          plugins={"manage_notes": notes}) as h:
        manager = _wire(h)
        seen: list[Any] = []

        async def watch() -> None:
            async for event in manager.watch_all():
                seen.append(event)

        watcher = asyncio.create_task(watch())
        await asyncio.sleep(0)
        alpha = await manager.start(RunSpec(task="Summarize Alpha into a note"), client=h.client)
        beta = await manager.start(RunSpec(task="Summarize Beta into a note"), client=h.client)
        await _until(manager, alpha, RunState.DONE)
        await _until(manager, beta, RunState.DONE)
        watcher.cancel()
        assert notes.peak == 2  # both runs were inside their tool step at the same time
        order = [e.id for e in seen if e.kind is RunEventKind.TOOL]
        assert {order[0], order[1]} == {alpha, beta}  # both started before either finished
        for run_id, tag in ((alpha, "Alpha"), (beta, "Beta")):
            events = await _events(manager, run_id)
            assert any(e.kind is RunEventKind.TEXT and e.payload["delta"] == f"{tag} finished"
                       for e in events)
            assert events[-1].payload["outcome"] == "done"
        assert manager.get(alpha).checkpoints[0].label == "After manage_notes"


@pytest.mark.asyncio
async def test_runs_never_share_shell_session(monkeypatch, tmp_path):
    def script(c: ModelCall) -> dict[str, Any]:
        return call("shell", action="run", command="pwd")

    async with RunHarness(monkeypatch, tmp_path, script) as h:
        await h.server.handlers["device.register"](IncomingRequest(
            id="req-dev", method="device.register",
            params={"device_id": "mac-1", "platform": "macOS", "device_name": "Mac",
                    "app_version": "1.0",
                    "capabilities": ["shell", "shell.install_protection.v1"]}), h.client)
        manager = _wire(h)
        first = await manager.start(RunSpec(task="Summarize the folder"), client=h.client)
        second = await manager.start(RunSpec(task="Summarize the folder"), client=h.client)

        def shell_runs() -> list[dict[str, Any]]:
            return [m for m in h.client.sent if m.get("type") == "system"
                    and m["system"].get("domain") == "shell" and m["system"].get("action") == "run"]

        await h.wait_for(lambda: len(shell_runs()) >= 2)
        sessions = {m["id"]: m["system"]["payload"]["session_id"] for m in shell_runs()}
        assert set(sessions) == {first, second}  # forwarded raw to the app, one per run
        assert sessions[first] != sessions[second]
        await manager.stop(first)
        await manager.stop(second)
        await _until(manager, first, RunState.STOPPED)
        await _until(manager, second, RunState.STOPPED)


@pytest.mark.asyncio
async def test_run_result_becomes_text_and_finished(monkeypatch, tmp_path):
    async with RunHarness(monkeypatch, tmp_path, lambda c: text("Here is the table.")) as h:
        manager = _wire(h)
        run_id = await manager.start(RunSpec(task="Summarize the prices"), client=h.client)
        await _until(manager, run_id, RunState.DONE)
        events = await _events(manager, run_id)
        assert [e.payload["delta"] for e in events if e.kind is RunEventKind.TEXT] == [
            "Here is the table."]
        assert events[-1].kind is RunEventKind.FINISHED and events[-1].payload["outcome"] == "done"
        statuses = [e.payload["text"] for e in events if e.kind is RunEventKind.STATUS]
        assert statuses  # the orchestrator's progress lines
        # The run's own messages never reach the owner's chat stream.
        assert not [m for m in h.client.sent if m.get("id") == run_id
                    and m.get("type") in {"stream", "result", "status"}]
        snapshot = manager.get(run_id)
        assert snapshot.tokens == 0 and snapshot.step == "Done"


@pytest.mark.asyncio
async def test_busy_reply_requeues_the_run(monkeypatch, tmp_path):
    from agent_host.core.handlers.infrastructure import InfrastructureHandlers
    monkeypatch.setattr(InfrastructureHandlers, "MAX_ACTIVE_PROMPTS", 1)
    hold = asyncio.Event()
    notes = _SlowNotes(delay=0, block=hold)

    def script(c: ModelCall) -> dict[str, Any]:
        if "chat" in c.task_text and not c.function_responses():
            return call("manage_notes", action="create", content="chat")
        return text("ok")

    async with RunHarness(monkeypatch, tmp_path, script, plugins={"manage_notes": notes}) as h:
        manager = _wire(h)
        await h.prompt("chat-1", "Summarize the chat into a note")
        await h.wait_for(lambda: notes.active == 1)
        run_id = await manager.start(RunSpec(task="Summarize later"), client=h.client)
        await asyncio.sleep(0.3)
        hold.set()
        await _until(manager, run_id, RunState.DONE)
        requeued = [e for e in await _events(manager, run_id) if e.kind is RunEventKind.STATE
                    and e.payload == {"state": "queued", "reason": "Waiting for a free slot"}]
        assert requeued  # busy → back in the queue, never failed


@pytest.mark.asyncio
async def test_runs_do_not_count_against_the_owners_chat_limit(monkeypatch, tmp_path):
    hold = asyncio.Event()
    notes = _SlowNotes(delay=0, block=hold)

    def script(c: ModelCall) -> dict[str, Any]:
        if "run" in c.task_text and not c.function_responses():
            return call("manage_notes", action="create", content="run")
        return text("ok")

    async with RunHarness(monkeypatch, tmp_path, script, plugins={"manage_notes": notes}) as h:
        manager = _wire(h)
        runs = [await manager.start(RunSpec(task=f"Summarize run {i}"), client=h.client)
                for i in range(3)]
        await h.wait_for(lambda: notes.active == 3)
        await h.prompt("chat-1", "Summarize hello")
        await h.wait_for(lambda: h.completed("chat-1"))
        assert not h.sent_for("chat-1", "error")
        hold.set()
        for run_id in runs:
            await _until(manager, run_id, RunState.DONE)


@pytest.mark.asyncio
async def test_chat_cancel_all_never_stops_runs(monkeypatch, tmp_path):
    hold = asyncio.Event()
    notes = _SlowNotes(delay=0, block=hold)

    def script(c: ModelCall) -> dict[str, Any]:
        if not c.function_responses():
            return call("manage_notes", action="create", content="x")
        return text("ok")

    async with RunHarness(monkeypatch, tmp_path, script, plugins={"manage_notes": notes}) as h:
        manager = _wire(h)
        run_id = await manager.start(RunSpec(task="Summarize slowly"), client=h.client)
        await h.wait_for(lambda: notes.active == 1)
        await h.server.handlers["cancel"](IncomingRequest(id="c1", method="cancel", params={}),
                                          h.client)
        await asyncio.sleep(0.05)
        assert manager.get(run_id).state is RunState.WORKING
        hold.set()
        await _until(manager, run_id, RunState.DONE)


@pytest.mark.asyncio
async def test_owner_stop_ends_the_run_stopped(monkeypatch, tmp_path):
    hold = asyncio.Event()
    notes = _SlowNotes(delay=0, block=hold)

    def script(c: ModelCall) -> dict[str, Any]:
        return call("manage_notes", action="create", content="x")

    async with RunHarness(monkeypatch, tmp_path, script, plugins={"manage_notes": notes}) as h:
        manager = _wire(h)
        run_id = await manager.start(RunSpec(task="Summarize forever"), client=h.client)
        await h.wait_for(lambda: notes.active == 1)
        await manager.stop(run_id)
        await _until(manager, run_id, RunState.STOPPED)
        snapshot = manager.get(run_id)
        assert snapshot.reason == "Stopped by you" and snapshot.error is None
        assert (await _events(manager, run_id))[-1].payload["outcome"] == "stopped"


@pytest.mark.asyncio
async def test_run_approval_card_is_forwarded_and_mirrored(monkeypatch, tmp_path):
    permission = {
        "tool": "manage_notes", "action": "create",
        "resource": {"kind": "note", "value": "fixture-note"},
        "purpose": "Create the note the owner asked for.",
        "consequence": "No note is created if denied.", "scope": "single",
    }

    def script(c: ModelCall) -> dict[str, Any]:
        if not c.function_responses():
            return call("request_permission", **permission)
        return text("Permission handled")

    async with RunHarness(monkeypatch, tmp_path, script) as h:
        manager = _wire(h)
        run_id = await manager.start(RunSpec(task="Summarize into a note"), client=h.client)

        def cards() -> list[dict[str, Any]]:
            return [m for m in h.client.sent if m.get("id") == run_id
                    and m.get("type") == "tool_call" and m["tool"].get("status") == "pending"]

        await h.wait_for(lambda: bool(cards()))
        await _until(manager, run_id, RunState.NEEDS_YOU)
        assert manager.get(run_id).approvals_waiting == 1
        events = [e async for e in _first(manager.subscribe(run_id), RunEventKind.APPROVAL)]
        approval = events[-1].payload
        assert set(approval) == EVENT_PAYLOAD_KEYS[RunEventKind.APPROVAL][0]
        assert approval["approval_id"] == run_id and approval["tool"] == "request_permission"
        await h.server.handlers["tool.confirm"](IncomingRequest(
            id="confirm", method="tool.confirm",
            params={"request_id": approval["approval_id"], "approved": True}), h.client)
        await _until(manager, run_id, RunState.DONE)
        resolved = [e.payload for e in await _events(manager, run_id)
                    if e.kind is RunEventKind.APPROVAL_RESOLVED]
        assert resolved == [{"approval_id": run_id, "decision": "approved"}]
        assert manager.get(run_id).approvals_waiting == 0


async def _first(stream: Any, kind: RunEventKind) -> Any:
    async for event in stream:
        yield event
        if event.kind is kind:
            return


@pytest.mark.asyncio
async def test_worker_capacity_errors_requeue_instead_of_failing(monkeypatch, tmp_path):
    from agent_host.core.services.blocking_workers import WorkerCapacityError

    async with RunHarness(monkeypatch, tmp_path, lambda c: text("ok")) as h:
        manager = _wire(h)
        real_prompt = h.server.handlers["prompt"]
        calls: list[int] = []

        async def flaky(request: Any, client: Any) -> None:
            calls.append(1)
            if len(calls) == 1:
                raise WorkerCapacityError("db workers are busy")
            await real_prompt(request, client)

        manager._executor._handle_prompt = flaky
        run_id = await manager.start(RunSpec(task="Summarize later"), client=h.client)
        await _until(manager, run_id, RunState.DONE)
        assert len(calls) == 2


@pytest.mark.asyncio
async def test_the_run_prompt_carries_its_skills_and_workspace():
    from agent_host.contracts.types.runs import RunId
    seen: list[dict[str, Any]] = []

    async def handle_prompt(request: Any, client: Any) -> None:
        seen.append(dict(request.params))

    class Memory:
        def create_session(self, **_kw: Any) -> Any:
            return type("S", (), {"session_id": "s-1"})()

        def get_session(self, _sid: str) -> Any:
            return object()

    class Handle:
        run_id = RunId("run-" + "e" * 32)
        prompt_id = run_id
        spec = RunSpec(task="Summarize", workspace_id="laptops", skills=("pdf", "charts"),
                       skill_mode="research")
        client = None
        background = False
        stopping = False
        session_id = None

        def begin_invocation(self) -> None:
            pass

    executor = PromptRunExecutor(handle_prompt=handle_prompt, handle_cancel=handle_prompt,
                                 memory=Memory(), active_tasks={})
    await executor.execute(Handle())  # type: ignore[arg-type]
    assert seen[0]["skill_mode"] == "research" and seen[0]["skills"] == ["pdf", "charts"]
    assert seen[0]["workspace_id"] == "laptops" and seen[0]["session_id"] == "s-1"


@pytest.mark.asyncio
async def test_the_run_mirror_never_fails_the_prompt():
    from agent_host.core.runs.run_client import RunClient

    class Handle:
        run_id = "run-" + "f" * 32
        prompt_id = run_id
        client = None
        background = False
        stopping = False

        def emit(self, kind: Any, payload: Any) -> None:
            raise ValueError("payload keys do not match the protocol")

        def set_step(self, text: str) -> None:
            raise RuntimeError("boom")

    client = RunClient(Handle())  # type: ignore[arg-type]
    for message in (
        {"id": Handle.run_id, "type": "status", "status": "thinking", "detail": "x"},
        {"id": Handle.run_id, "type": "tool_call", "tool": "not-a-dict"},
        {"id": Handle.run_id, "type": "stream", "delta": "hi"},
        {"id": Handle.run_id, "type": "result", "result": {"content": "done", "usage": "bad"}},
    ):
        await client.send(json.dumps(message).encode())  # must not raise
    assert client.outcome().state.value in {"done", "failed"}
