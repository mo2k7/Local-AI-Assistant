"""RunManager: admission, the event log, budgets, steering and the lifecycle of runs."""

from __future__ import annotations

import asyncio
import hashlib
from collections.abc import Awaitable, Callable
from typing import Any

import pytest

from agent_host.contracts.ports.runs import RunEndedError, RunNotFoundError, TooManyRunsError
from agent_host.contracts.types.runs import (
    RunBudget, RunEventKind, RunId, RunSpec, RunState, SteerHow,
)
from agent_host.contracts.types.usage import ModelCallUsage, bind_usage_sink, reset_usage_sink
from agent_host.core.runs.executor import RESTARTED_REASON, RunOutcome
from agent_host.core.runs.run_manager import RunHandle, RunManager
from agent_host.core.services.usage_meter import UsageMeter
from agent_host.core.tool_scheduler import ConcurrencyGovernor, GovernorConfig


class _Clock:
    def __init__(self) -> None:
        self.mono = 0
        self.wall = 1_700_000_000_000

    def wall_ms(self) -> int:
        return self.wall + self.mono

    def monotonic_ms(self) -> int:
        return self.mono


Body = Callable[[RunHandle], Awaitable[RunOutcome]]


class _Executor:
    """Runs a per-task body; ``stop`` cancels the body like the prompt's Stop path does."""

    def __init__(self, body: Body | None = None) -> None:
        self.body = body or (lambda run: _done(run))
        self.tasks: dict[str, asyncio.Task[RunOutcome]] = {}
        self.started: list[str] = []

    async def execute(self, run: RunHandle) -> RunOutcome:
        self.started.append(run.spec.task)
        task = asyncio.ensure_future(self.body(run))
        self.tasks[run.run_id] = task
        try:
            return await task
        except asyncio.CancelledError:  # like RunClient: a stop someone asked for keeps its reason
            return RunOutcome(RunState.STOPPED, reason="" if run.stopping else RESTARTED_REASON)

    async def stop(self, run: RunHandle) -> None:
        if task := self.tasks.get(run.run_id):
            task.cancel()


async def _done(run: RunHandle) -> RunOutcome:
    await asyncio.sleep(0)
    return RunOutcome(RunState.DONE, sentence=f"Finished {run.spec.task}")


def _gate(release: asyncio.Event) -> Body:
    async def body(run: RunHandle) -> RunOutcome:
        await release.wait()
        return RunOutcome(RunState.DONE)
    return body


def _manager(executor: _Executor, *, limit: float = 6, clock: _Clock | None = None,
             audit: list[tuple[str, dict[str, Any]]] | None = None,
             **kwargs: Any) -> RunManager:
    governor = ConcurrencyGovernor(GovernorConfig(baseline=limit, floor=1, ceiling=limit))

    async def record(name: str, data: dict[str, Any]) -> None:
        if audit is not None:
            audit.append((name, data))

    return RunManager(executor=executor, governor=governor, clock=clock or _Clock(),
                      audit=record, **kwargs)


async def _settle(manager: RunManager, run_id: RunId, *states: RunState) -> None:
    for _ in range(500):
        if manager.get(run_id).state in states:
            return
        await asyncio.sleep(0.005)
    raise AssertionError(f"{run_id} stayed {manager.get(run_id).state}")


def _kinds(events: list[Any]) -> list[str]:
    return [e.kind.value for e in events]


@pytest.mark.asyncio
async def test_runs_start_list_stop():
    release = asyncio.Event()
    manager = _manager(_Executor(_gate(release)))
    first = await manager.start(RunSpec(task="One"))
    second = await manager.start(RunSpec(task="Two"))
    assert first.startswith("run-") and len(first) == 36 and first != second
    await _settle(manager, first, RunState.WORKING)
    assert [s.spec.task for s in manager.list()] == ["One", "Two"]
    stopped = await manager.stop(first)
    await _settle(manager, first, RunState.STOPPED)
    assert manager.get(first).ended_ms is not None
    assert (await manager.stop(first)).state is RunState.STOPPED  # idempotent
    assert stopped.id == first
    release.set()
    await _settle(manager, second, RunState.DONE)
    with pytest.raises(RunNotFoundError):
        manager.get(RunId("run-" + "0" * 32))


@pytest.mark.asyncio
async def test_admission_respects_the_governor_limit():
    release = asyncio.Event()
    executor = _Executor(_gate(release))
    manager = _manager(executor, limit=2)
    ids = [await manager.start(RunSpec(task=f"T{i}")) for i in range(3)]
    await _settle(manager, ids[1], RunState.WORKING)
    await asyncio.sleep(0.02)
    assert manager.get(ids[2]).state is RunState.QUEUED
    assert executor.started == ["T0", "T1"]
    await manager.stop(ids[0])
    await _settle(manager, ids[2], RunState.WORKING)
    release.set()
    await _settle(manager, ids[2], RunState.DONE)


@pytest.mark.asyncio
async def test_a_stopped_queued_run_never_starts():
    release = asyncio.Event()
    executor = _Executor(_gate(release))
    manager = _manager(executor, limit=1)
    busy = await manager.start(RunSpec(task="Busy"))
    waiting = await manager.start(RunSpec(task="Waiting"))
    await manager.stop(waiting)
    release.set()
    await _settle(manager, busy, RunState.DONE)
    assert manager.get(waiting).state is RunState.STOPPED and executor.started == ["Busy"]


@pytest.mark.asyncio
async def test_events_have_gapless_seq_and_replay_from_seq():
    async def body(run: RunHandle) -> RunOutcome:
        run.emit(RunEventKind.TEXT, {"delta": "Hello"})
        run.emit(RunEventKind.TEXT, {"delta": " world"})
        return RunOutcome(RunState.DONE, sentence="Said hello.")

    manager = _manager(_Executor(body))
    run_id = await manager.start(RunSpec(task="Greet"))
    await _settle(manager, run_id, RunState.DONE)
    events = [e async for e in manager.subscribe(run_id)]
    assert [e.seq for e in events] == list(range(1, len(events) + 1))
    assert _kinds(events)[-1] == "finished"
    assert events[-1].payload == {"outcome": "done", "task_id": None, "sentence": "Said hello."}
    later = [e async for e in manager.subscribe(run_id, from_seq=events[1].seq)]
    assert [e.seq for e in later] == [e.seq for e in events[2:]]
    assert manager.get(run_id).last_seq == events[-1].seq


@pytest.mark.asyncio
async def test_subscribe_follows_live_and_watch_all_sees_every_run():
    release = asyncio.Event()
    manager = _manager(_Executor(_gate(release)))
    watched: list[Any] = []

    async def watch() -> None:
        async for event in manager.watch_all():
            watched.append(event)

    watcher = asyncio.create_task(watch())
    await asyncio.sleep(0)
    a = await manager.start(RunSpec(task="A"))
    b = await manager.start(RunSpec(task="B"))
    live: list[Any] = []

    async def follow() -> None:
        async for event in manager.subscribe(a):
            live.append(event)

    follower = asyncio.create_task(follow())
    await _settle(manager, a, RunState.WORKING)
    release.set()
    await asyncio.wait_for(follower, 2)
    assert _kinds(live)[0] == "state" and _kinds(live)[-1] == "finished"
    await _settle(manager, b, RunState.DONE)
    await asyncio.sleep(0.01)
    assert {e.id for e in watched} == {a, b}
    watcher.cancel()


@pytest.mark.asyncio
async def test_run_budget_moves_to_needs_you():
    clock = _Clock()

    async def body(run: RunHandle) -> RunOutcome:
        meter = UsageMeter(key=run.run_id, mode="direct", deep_think=False)
        token = bind_usage_sink(meter)
        try:
            meter.record(ModelCallUsage("gemini-2.5-flash", prompt_tokens=900, candidates_tokens=200))
            await run.control.before_model_call(step=2, history=[])
            meter.record(ModelCallUsage("gemini-2.5-flash", prompt_tokens=1000, candidates_tokens=200))
            await run.control.before_model_call(step=3, history=[])
            return RunOutcome(RunState.DONE)
        finally:
            reset_usage_sink(token)

    manager = _manager(_Executor(body), clock=clock)
    run_id = await manager.start(RunSpec(task="Big job", budget=RunBudget(max_tokens=1000)))
    await _settle(manager, run_id, RunState.NEEDS_YOU)
    snapshot = manager.get(run_id)
    assert (snapshot.reason, snapshot.tokens) == ("Budget reached", 1100)
    events = [e async for e in _take(manager.subscribe(run_id), 50, stop_kind="question")]
    budget = next(e for e in events if e.kind is RunEventKind.BUDGET)
    assert budget.payload == {"limit": "tokens", "used": 1100, "cap": 1000}
    question = events[-1]
    assert question.payload["choices"] == ["Continue", "Stop"]
    assert question.payload["text"] == "Budget reached: 1,100 of 1,000 tokens."
    await manager.answer(run_id, question.payload["question_id"], "Continue")
    await _settle(manager, run_id, RunState.NEEDS_YOU, RunState.DONE)
    # Continue doubled the cap to 2,000; the run then used 2,300 and asks again.
    assert manager.get(run_id).spec.budget.max_tokens == 2000
    await _settle(manager, run_id, RunState.NEEDS_YOU)
    second = [e async for e in _take(manager.subscribe(run_id, from_seq=question.seq), 50,
                                     stop_kind="question")][-1]
    await manager.answer(run_id, second.payload["question_id"], "Stop")
    await _settle(manager, run_id, RunState.STOPPED)
    assert manager.get(run_id).reason == "Stopped at the budget"


@pytest.mark.asyncio
async def test_raising_the_budget_resumes_a_waiting_run():
    async def body(run: RunHandle) -> RunOutcome:
        meter = UsageMeter(key=run.run_id, mode="direct", deep_think=False)
        token = bind_usage_sink(meter)
        try:
            meter.record(ModelCallUsage("gemini-2.5-flash", prompt_tokens=50))
            await run.control.before_model_call(step=2, history=[])
            return RunOutcome(RunState.DONE)
        finally:
            reset_usage_sink(token)

    manager = _manager(_Executor(body))
    run_id = await manager.start(RunSpec(task="Job", budget=RunBudget(max_tokens=10)))
    await _settle(manager, run_id, RunState.NEEDS_YOU)
    await manager.set_budget(run_id, RunBudget(max_tokens=100))
    await _settle(manager, run_id, RunState.DONE)


@pytest.mark.asyncio
async def test_answer_rejects_unknown_questions_and_choices():
    manager = _manager(_Executor())
    run_id = await manager.start(RunSpec(task="Quick"))
    await _settle(manager, run_id, RunState.DONE)
    with pytest.raises(RunEndedError):
        await manager.answer(run_id, "q-1", "Continue")


@pytest.mark.asyncio
async def test_an_ended_run_still_takes_the_background_flag():
    """Background pressed as the run's last step lands: the Inbox files its ending (Session 2;
    tests/unit/fake_run_manager.py mirrors this)."""
    manager = _manager(_Executor())
    run_id = await manager.start(RunSpec(task="Quick"))
    await _settle(manager, run_id, RunState.DONE)
    snapshot = await manager.set_background(run_id, True)
    assert snapshot.background is True and snapshot.state is RunState.DONE
    assert manager.get(run_id).background is True


@pytest.mark.asyncio
async def test_steer_after_run_end_reports_dropped():
    release = asyncio.Event()
    manager = _manager(_Executor(_gate(release)))
    run_id = await manager.start(RunSpec(task="Job"))
    await _settle(manager, run_id, RunState.WORKING)
    steer_id = await manager.steer(run_id, "Also check the docs", SteerHow.QUEUE)
    release.set()
    await _settle(manager, run_id, RunState.DONE)
    statuses = [e.payload["status"] for e in [e async for e in manager.subscribe(run_id)]
                if e.kind is RunEventKind.STEER_STATUS and e.payload["steer_id"] == steer_id]
    assert statuses == ["sent", "queued", "dropped"]
    with pytest.raises(RunEndedError):
        await manager.steer(run_id, "too late", SteerHow.NEXT_STEP)


@pytest.mark.asyncio
async def test_disconnect_stops_runs_unless_background():
    release = asyncio.Event()
    manager = _manager(_Executor(_gate(release)))
    owner, other = object(), object()
    plain = await manager.start(RunSpec(task="Plain"), client=owner)
    kept = await manager.start(RunSpec(task="Kept"), client=owner)
    elsewhere = await manager.start(RunSpec(task="Elsewhere"), client=other)
    await _settle(manager, kept, RunState.WORKING)
    assert (await manager.set_background(kept)).background is True
    await manager.client_disconnected(owner)
    await _settle(manager, plain, RunState.STOPPED)
    assert manager.get(kept).state is RunState.WORKING
    assert manager.get(elsewhere).state is RunState.WORKING
    assert manager.get(plain).reason == "The app disconnected"
    release.set()


@pytest.mark.asyncio
async def test_too_many_live_runs_refused():
    release = asyncio.Event()
    manager = _manager(_Executor(_gate(release)), limit=1, max_live=2)
    await manager.start(RunSpec(task="A"))
    await manager.start(RunSpec(task="B"))
    with pytest.raises(TooManyRunsError):
        await manager.start(RunSpec(task="C"))
    release.set()


@pytest.mark.asyncio
async def test_ended_runs_are_evicted_oldest_first():
    manager = _manager(_Executor(), max_ended=2)
    ids = []
    for name in ("A", "B", "C"):
        ids.append(await manager.start(RunSpec(task=name)))
        await _settle(manager, ids[-1], RunState.DONE)
    assert [s.spec.task for s in manager.list()] == ["B", "C"]
    with pytest.raises(RunNotFoundError):
        manager.get(ids[0])


@pytest.mark.asyncio
async def test_steer_and_pin_are_audited_by_hash_only():
    release = asyncio.Event()
    audit: list[tuple[str, dict[str, Any]]] = []
    manager = _manager(_Executor(_gate(release)), audit=audit)
    run_id = await manager.start(RunSpec(task="Job"))
    await manager.steer(run_id, "secret plan B", SteerHow.INTERRUPT)
    rule = await manager.pin(run_id, "never touch prod")
    await manager.unpin(run_id, rule.rule_id)
    assert [name for name, _ in audit] == ["run.steer", "run.pin", "run.unpin"]
    steer = audit[0][1]
    assert steer == {"run_id": run_id, "how": "interrupt",
                     "text_sha256": hashlib.sha256(b"secret plan B").hexdigest()}
    assert "secret" not in repr(audit) and "prod" not in repr(audit)
    assert manager.get(run_id).pinned_rules == ()
    release.set()


@pytest.mark.asyncio
async def test_requeue_outcome_puts_the_run_back_in_queue():
    attempts: list[int] = []

    async def body(run: RunHandle) -> RunOutcome:
        attempts.append(1)
        if len(attempts) == 1:
            return RunOutcome(RunState.QUEUED, requeue=True)
        return RunOutcome(RunState.DONE)

    manager = _manager(_Executor(body), requeue_delay_ms=10)
    run_id = await manager.start(RunSpec(task="Busy backend"))
    await _settle(manager, run_id, RunState.DONE)
    assert len(attempts) == 2


@pytest.mark.asyncio
async def test_a_crashing_executor_fails_the_run_with_its_message():
    async def body(run: RunHandle) -> RunOutcome:
        raise RuntimeError("model unavailable")

    manager = _manager(_Executor(body))
    run_id = await manager.start(RunSpec(task="Job"))
    await _settle(manager, run_id, RunState.FAILED)
    snapshot = manager.get(run_id)
    assert snapshot.error == "model unavailable" and snapshot.ended_ms is not None


@pytest.mark.asyncio
async def test_hooks_are_offered_only_for_live_runs():
    release = asyncio.Event()
    manager = _manager(_Executor(_gate(release)))
    run_id = await manager.start(RunSpec(task="Job"))
    assert manager.hooks_for(run_id) is not None
    assert manager.hooks_for("chat-request-1") is None
    release.set()
    await _settle(manager, run_id, RunState.DONE)
    assert manager.hooks_for(run_id) is None


async def _take(stream: Any, limit: int, *, stop_kind: str) -> Any:
    count = 0
    async for event in stream:
        yield event
        count += 1
        if event.kind.value == stop_kind or count >= limit:
            return


@pytest.mark.asyncio
async def test_repeated_requeues_back_off():
    attempts: list[float] = []

    async def body(run: RunHandle) -> RunOutcome:
        attempts.append(asyncio.get_running_loop().time())
        if len(attempts) < 4:
            return RunOutcome(RunState.QUEUED, requeue=True)
        return RunOutcome(RunState.DONE)

    manager = _manager(_Executor(body), requeue_delay_ms=20)
    run_id = await manager.start(RunSpec(task="Busy backend"))
    await _settle(manager, run_id, RunState.DONE)
    gaps = [b - a for a, b in zip(attempts, attempts[1:])]
    assert gaps[0] >= 0.019 and gaps[1] >= 0.039 and gaps[2] >= 0.079  # 20, 40, 80 ms


class _SpendGate:
    def __init__(self) -> None:
        self.allowed = False
        self.checks = 0

    def check(self) -> Any:
        self.checks += 1
        return type("SpendCheck", (), {"allowed": self.allowed})()


@pytest.mark.asyncio
async def test_spend_gate_stops_work_at_the_next_model_call_until_raised():
    gate = _SpendGate()

    async def body(run: RunHandle) -> RunOutcome:
        await run.control.before_model_call(step=2, history=[])
        return RunOutcome(RunState.DONE)

    manager = _manager(_Executor(body), spend_gate=gate)
    run_id = await manager.start(RunSpec(task="Job"))
    await _settle(manager, run_id, RunState.NEEDS_YOU)
    assert manager.get(run_id).reason == "Daily limit reached"
    question = [e async for e in _take(manager.subscribe(run_id), 50, stop_kind="question")][-1]
    assert question.payload["choices"] == ["Continue", "Stop"]
    await manager.answer(run_id, question.payload["question_id"], "Continue")  # still blocked
    await asyncio.sleep(0.02)
    assert manager.get(run_id).state is RunState.NEEDS_YOU
    gate.allowed = True
    again = [e async for e in _take(manager.subscribe(run_id, from_seq=question.seq), 50,
                                    stop_kind="question")][-1]
    await manager.answer(run_id, again.payload["question_id"], "Continue")
    await _settle(manager, run_id, RunState.DONE)
