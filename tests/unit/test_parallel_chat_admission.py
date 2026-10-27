"""Parallel chats: several chats answer at once on the runs' governor; one prompt per chat."""
from __future__ import annotations

import asyncio
from types import SimpleNamespace

import pytest

from agent_host.contracts.types.domain import MemoryMode
from agent_host.core.services.chat_admission import ChatAdmission
from agent_host.core.tool_scheduler import ConcurrencyGovernor, GovernorConfig
from tests.unit.test_cu_live_ipc import Model, make


def test_owner_chats_fill_the_governor_limit_plus_the_owner_reserve():
    config = GovernorConfig()
    admission = ChatAdmission(ConcurrencyGovernor(config))
    allowed = int(config.baseline + config.owner_reserve)
    assert [admission.admit_owner() for _ in range(allowed)] == [True] * allowed
    assert admission.admit_owner() is False
    assert admission.load() == allowed
    admission.release_owner()
    assert admission.admit_owner() is True


def test_one_prompt_per_chat_and_release_frees_only_the_holder():
    admission = ChatAdmission()
    assert admission.claim_session("chat-a", "r1")
    assert not admission.claim_session("chat-a", "r2")
    assert admission.claim_session("chat-b", "r2")
    admission.release_session("chat-a", "r2")  # not the holder: nothing changes
    assert admission.answering("chat-a")
    admission.release_session("chat-a", "r1")
    assert not admission.answering("chat-a")
    assert admission.claim_session("chat-a", "r3")


def test_release_tells_the_run_manager_a_slot_freed():
    pumped: list[int] = []
    admission = ChatAdmission(on_release=lambda: pumped.append(1))
    assert admission.admit_owner()
    admission.release_owner()
    assert pumped == [1]


def _wire(infra, processing: dict[str, asyncio.Event], finish: dict[str, asyncio.Event]):
    tracked: list[asyncio.Task] = []

    async def lookup(**kwargs):
        return SimpleNamespace(memory_mode=MemoryMode.ON)

    async def process(request, client, prompt, model, session_id, *rest):
        processing[session_id].set()
        await finish[session_id].wait()

    infra._runtime = SimpleNamespace(
        extract_correlation_id=lambda _: "correlation", run_blocking_with_timeout=lookup,
        track_prompt_task=lambda request_id, client, task, **kwargs: tracked.append(task),
    )
    infra._memory_manager = SimpleNamespace(get_session=lambda _: None)
    infra._orchestrator = SimpleNamespace(process_prompt=process)
    return tracked


def _prompt(ident: str, session: str):
    return SimpleNamespace(id=ident, method="prompt",
                           params={"prompt": "hello", "session_id": session})


@pytest.mark.anyio
async def test_three_chats_on_one_connection_answer_at_the_same_time():
    infra, _, _, client = make(Model([]))
    sessions = ["chat-one", "chat-two", "chat-three"]
    processing = {s: asyncio.Event() for s in sessions}
    finish = {s: asyncio.Event() for s in sessions}
    tracked = _wire(infra, processing, finish)
    try:
        for index, session in enumerate(sessions):
            await infra.handle_prompt(_prompt(f"req-{index}", session), client)
        await asyncio.wait_for(asyncio.gather(*(e.wait() for e in processing.values())), 1)
        assert client.errors() == []
        assert all(infra.chat_admission.answering(s) for s in sessions)
    finally:
        for event in finish.values():
            event.set()
        await asyncio.gather(*tracked, return_exceptions=True)
    await asyncio.sleep(0)
    assert infra._prompt_admissions == {}
    assert infra.chat_admission.load() == 0
    assert not any(infra.chat_admission.answering(s) for s in sessions)


@pytest.mark.anyio
async def test_a_second_prompt_to_a_working_chat_is_refused_until_it_finishes():
    infra, _, _, client = make(Model([]))
    processing = {"chat-a": asyncio.Event()}
    finish = {"chat-a": asyncio.Event()}
    tracked = _wire(infra, processing, finish)
    try:
        await infra.handle_prompt(_prompt("first", "chat-a"), client)
        await asyncio.wait_for(processing["chat-a"].wait(), 1)
        await infra.handle_prompt(_prompt("second", "chat-a"), client)
        refusal = client.errors()[-1]
        assert refusal["id"] == "second"
        assert refusal["error"]["data"]["reason"] == "chat_busy"
        assert infra.chat_admission.load() == 1  # the refusal gave its slot back
        finish["chat-a"].set()
        await asyncio.gather(*tracked)
        await asyncio.sleep(0)
        processing["chat-a"].clear()
        finish["chat-a"].clear()
        await infra.handle_prompt(_prompt("third", "chat-a"), client)
        await asyncio.wait_for(processing["chat-a"].wait(), 1)
        assert client.errors()[-1]["id"] == "second"  # nothing new refused
    finally:
        finish["chat-a"].set()
        await asyncio.gather(*tracked, return_exceptions=True)


@pytest.mark.asyncio
async def test_runs_queue_behind_the_owners_working_chats_and_start_when_one_ends():
    """One governor for both: two owner chats fill a limit-2 governor, so a new run queues;
    a chat finishing pumps the run manager and the run starts."""
    from agent_host.contracts.types.runs import RunSpec, RunState
    from agent_host.core.runs.run_manager import RunManager
    from tests.unit.test_run_manager import _Clock, _Executor, _gate, _settle

    release = asyncio.Event()
    executor = _Executor(_gate(release))
    governor = ConcurrencyGovernor(GovernorConfig(baseline=2, floor=1, ceiling=2))
    admission = ChatAdmission()
    manager = RunManager(executor=executor, governor=governor, clock=_Clock(),
                         external_load=admission.load)
    admission.bind(manager.governor, on_release=manager.capacity_changed)
    assert admission.admit_owner() and admission.admit_owner()
    run_id = await manager.start(RunSpec(task="Background report"))
    await asyncio.sleep(0.02)
    assert manager.get(run_id).state is RunState.QUEUED
    assert executor.started == []
    admission.release_owner()  # one chat finished
    await _settle(manager, run_id, RunState.WORKING)
    assert executor.started == ["Background report"]
    release.set()
    await _settle(manager, run_id, RunState.DONE)


@pytest.mark.anyio
async def test_a_follow_up_sent_the_moment_the_answer_lands_is_never_refused(monkeypatch, tmp_path):
    """Regression: a chat's answer reaches the app before its prompt finishes saving the turn.
    A follow-up sent at once waits for that tail (so its context has the turn) instead of
    being refused as busy, and every turn is in the next prompt's context."""
    import json as _json

    from tests.unit.test_ipc_regression_flows import (
        _create_session_via_socket,
        _running_server,
        _send_request,
    )

    seen_prompts: list[str] = []

    class _Model:
        def __init__(self, **_kwargs: object) -> None:
            pass

        def send_prompt_with_tools(self, **kwargs: object) -> dict[str, object]:
            if "prompt" in kwargs:
                seen_prompts.append(str(kwargs["prompt"]))
            return {"text": f"Answer {len(seen_prompts)}."}

    async with _running_server(monkeypatch, tmp_path, _Model) as (reader, writer, _):
        session_id = await _create_session_via_socket(reader, writer)
        for index in range(5):
            request_id = f"req-follow-{index}"
            await _send_request(writer, {
                "jsonrpc": "2.0", "id": request_id, "method": "prompt",
                "params": {"prompt": f"Question number {index}", "model": "gemini-3-flash-preview",
                           "session_id": session_id},
            })
            async with asyncio.timeout(10):
                while True:
                    message = _json.loads((await reader.readline()).decode("utf-8"))
                    if message.get("id") != request_id:
                        continue
                    if message.get("type") in ("result", "error"):
                        assert message["type"] == "result", message
                        break
    assert len(seen_prompts) == 5
    assert "Question number 3" in seen_prompts[4] and "Answer 4." in seen_prompts[4], \
        "the previous turn is in the follow-up's context"
