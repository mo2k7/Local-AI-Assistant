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


class _HeldTail:
    """Holds a prompt's tail after its answer (its ``request_closed`` save) on an explicit
    gate, and marks when the server starts holding a follow-up for that chat."""

    def __init__(self, monkeypatch, held_request: str) -> None:
        import threading

        from agent_host.core.handlers.infrastructure import InfrastructureHandlers
        from agent_host.memory.manager import MemoryManager

        self.entered = threading.Event()   # the held prompt reached its tail
        self.gate = threading.Event()      # the test lets the tail finish
        self.order: list[str] = []
        self.waiting = asyncio.Event()     # the server holds the follow-up
        record_progress = MemoryManager.record_progress
        handoff = InfrastructureHandlers._await_chat_handoff

        def held_record_progress(manager, **kwargs):
            if kwargs.get("event_id") == "request_closed" and kwargs.get("request_id") == held_request:
                self.entered.set()
                self.gate.wait(30)
                self.order.append("tail finished")
            return record_progress(manager, **kwargs)

        async def observed_handoff(handlers, session_id, request_id):
            self.waiting.set()
            return await handoff(handlers, session_id, request_id)

        monkeypatch.setattr(MemoryManager, "record_progress", held_record_progress)
        monkeypatch.setattr(InfrastructureHandlers, "_await_chat_handoff", observed_handoff)


async def _reply(reader, request_id: str, *, timeout: float = 30) -> dict:
    """The request's first result or error frame."""
    import json as _json

    async with asyncio.timeout(timeout):
        while True:
            message = _json.loads((await reader.readline()).decode("utf-8"))
            if message.get("id") == request_id and message.get("type") in ("result", "error"):
                return message


async def _complete(reader, request_id: str) -> None:
    """Reads through the request's ``status: complete`` (sent after its result)."""
    import json as _json

    async with asyncio.timeout(30):
        while True:
            message = _json.loads((await reader.readline()).decode("utf-8"))
            if message.get("id") != request_id:
                continue
            assert message.get("type") != "error", message
            if message.get("type") == "status" and message.get("status") == "complete":
                return


def _prompt_request(request_id: str, session_id: str, text: str) -> dict:
    return {"jsonrpc": "2.0", "id": request_id, "method": "prompt",
            "params": {"prompt": text, "model": "gemini-3-flash-preview", "session_id": session_id}}


@pytest.mark.anyio
async def test_a_follow_up_waits_out_a_slow_tail_and_runs_after_it(monkeypatch, tmp_path):
    """Regression (Session 1, on a busy Mac): the previous prompt's tail after its answer
    (saving and closing its request) can outlast any short wait. A follow-up sent the moment
    the answer is complete is held until that tail finishes, then runs with the turn in its
    context; it is never refused as busy. The tail is held 6 s after the server starts
    holding the follow-up, longer than the old 5 s cap."""
    from tests.unit.test_ipc_regression_flows import (
        _create_session_via_socket,
        _running_server,
        _send_request,
    )

    held = _HeldTail(monkeypatch, "req-first")
    prompts: list[str] = []

    class _Model:
        def __init__(self, **_kwargs: object) -> None:
            pass

        def send_prompt_with_tools(self, **kwargs: object) -> dict[str, object]:
            if "prompt" in kwargs:
                prompts.append(str(kwargs["prompt"]))
                held.order.append(f"model call {len(prompts)}")
            return {"text": f"Answer {len(prompts)}."}

    async with _running_server(monkeypatch, tmp_path, _Model) as (reader, writer, _):
        session_id = await _create_session_via_socket(reader, writer)
        await _send_request(writer, _prompt_request("req-first", session_id, "First question"))
        await _complete(reader, "req-first")
        await asyncio.to_thread(held.entered.wait, 10)
        assert held.entered.is_set(), "the first prompt's tail runs after its answer"

        await _send_request(writer, _prompt_request("req-follow", session_id, "Follow-up question"))
        await asyncio.wait_for(held.waiting.wait(), 10)
        await asyncio.sleep(6)  # longer than any short cap on the wait
        held.gate.set()
        reply = await _reply(reader, "req-follow")

    assert reply["type"] == "result", f"the follow-up was refused: {reply}"
    assert held.order == ["model call 1", "tail finished", "model call 2"], held.order
    assert "First question" in prompts[1] and "Answer 1." in prompts[1], \
        "the follow-up's context has the previous turn"


@pytest.mark.anyio
async def test_stopping_a_held_follow_up_ends_it_at_once_and_frees_the_chat(monkeypatch, tmp_path):
    """Stop on a follow-up still waiting for the previous tail cancels only that follow-up,
    at once; the previous prompt still finishes, and the chat then takes the next prompt."""
    from tests.unit.test_ipc_regression_flows import (
        _create_session_via_socket,
        _running_server,
        _send_request,
    )

    held = _HeldTail(monkeypatch, "req-first")

    class _Model:
        def __init__(self, **_kwargs: object) -> None:
            pass

        def send_prompt_with_tools(self, **kwargs: object) -> dict[str, object]:
            return {"text": "Done."}

    async with _running_server(monkeypatch, tmp_path, _Model) as (reader, writer, _):
        session_id = await _create_session_via_socket(reader, writer)
        await _send_request(writer, _prompt_request("req-first", session_id, "First question"))
        await _complete(reader, "req-first")
        await asyncio.to_thread(held.entered.wait, 10)
        await _send_request(writer, _prompt_request("req-follow", session_id, "Never mind"))
        await asyncio.wait_for(held.waiting.wait(), 10)
        await _send_request(writer, {"jsonrpc": "2.0", "id": "stop-1", "method": "cancel",
                                     "params": {"request_id": "req-follow"}})
        stopped = await _reply(reader, "req-follow", timeout=10)
        assert stopped["type"] == "error" and stopped["error"]["code"] == -32800, stopped
        assert not held.gate.is_set(), "stopped while the previous tail was still held"
        held.gate.set()
        await _send_request(writer, _prompt_request("req-next", session_id, "Next question"))
        assert (await _reply(reader, "req-next"))["type"] == "result"


@pytest.mark.anyio
async def test_only_a_wedged_tail_refuses_the_follow_up_in_plain_words(monkeypatch, tmp_path):
    """A previous prompt whose tail never finishes is refused after the handoff deadline, saying
    the last answer is still being saved (not that the chat is still answering)."""
    from agent_host.core.handlers.infrastructure import InfrastructureHandlers
    from tests.unit.test_ipc_regression_flows import (
        _create_session_via_socket,
        _running_server,
        _send_request,
    )

    held = _HeldTail(monkeypatch, "req-first")
    monkeypatch.setattr(InfrastructureHandlers, "CHAT_HANDOFF_DEADLINE_S", 0.5)

    class _Model:
        def __init__(self, **_kwargs: object) -> None:
            pass

        def send_prompt_with_tools(self, **kwargs: object) -> dict[str, object]:
            return {"text": "Done."}

    async with _running_server(monkeypatch, tmp_path, _Model) as (reader, writer, _):
        try:
            session_id = await _create_session_via_socket(reader, writer)
            await _send_request(writer, _prompt_request("req-first", session_id, "First question"))
            await _complete(reader, "req-first")
            await asyncio.to_thread(held.entered.wait, 10)
            await _send_request(writer, _prompt_request("req-follow", session_id, "Follow-up"))
            refused = await _reply(reader, "req-follow", timeout=10)
        finally:
            held.gate.set()
    assert refused["type"] == "error" and refused["error"]["data"]["reason"] == "chat_busy", refused
    assert "saving its last answer" in refused["error"]["message"], refused


@pytest.mark.anyio
async def test_a_follow_up_in_the_gap_after_the_holder_finished_is_admitted():
    """Regression (runtime evidence, shell workloads at load ~90): the previous prompt's task
    had finished but its done-callback had not yet released the chat when the follow-up
    arrived, and the follow-up was refused within 1-3 ms as still answering. A holder whose
    task is done can't answer again: the follow-up waits for the release, then runs."""
    infra, _, _, _ = make(Model([]))
    admission = infra.chat_admission
    finished = asyncio.create_task(asyncio.sleep(0))
    await finished
    assert admission.claim_session("chat-a", "holder")
    admission.bind_task("chat-a", "holder", finished)  # no answer frame: it ended anyway
    asyncio.get_running_loop().call_soon(admission.release_session, "chat-a", "holder")

    assert await infra._await_chat_handoff("chat-a", "follow-up") is None
    assert admission.holder("chat-a") == "follow-up"


@pytest.mark.anyio
async def test_a_follow_up_after_the_answer_waits_for_the_chat_even_untracked(monkeypatch):
    """The holder already sent its answer and left the task table, but still holds the chat
    for a moment: the follow-up waits for the release instead of being refused."""
    infra, _, _, _ = make(Model([]))
    admission = infra.chat_admission
    monkeypatch.setattr(infra, "_ipc_bridge_finished", lambda request_id: request_id == "holder")
    assert admission.claim_session("chat-a", "holder")
    asyncio.get_running_loop().call_later(0.05, admission.release_session, "chat-a", "holder")

    assert await infra._await_chat_handoff("chat-a", "follow-up") is None
    assert admission.holder("chat-a") == "follow-up"


@pytest.mark.anyio
async def test_a_holder_that_has_not_answered_refuses_the_second_prompt_at_once():
    """Two prompts racing in one chat: the first is still preparing or running and has sent no
    answer, so the second is refused at once, in plain words."""
    infra, _, _, _ = make(Model([]))
    admission = infra.chat_admission
    preparing = asyncio.create_task(asyncio.sleep(30))
    try:
        assert admission.claim_session("chat-a", "first")  # preparing: no task bound yet
        assert await asyncio.wait_for(infra._await_chat_handoff("chat-a", "second"), 1) \
            == infra.CHAT_STILL_ANSWERING
        admission.bind_task("chat-a", "first", preparing)  # now running, still no answer
        assert await asyncio.wait_for(infra._await_chat_handoff("chat-a", "second"), 1) \
            == infra.CHAT_STILL_ANSWERING
        assert admission.holder("chat-a") == "first"
    finally:
        preparing.cancel()
