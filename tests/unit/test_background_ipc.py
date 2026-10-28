"""run.background and inbox.* IPC over a BackgroundService and a fake run manager."""

from __future__ import annotations

import asyncio
import json
from dataclasses import replace
from pathlib import Path
from types import SimpleNamespace
from typing import Any

import pytest
import pytest_asyncio

from agent_host.adapters.background.inbox_store import JsonInboxStore
from agent_host.contracts.types.runs import RunBudget, RunEventKind, RunId, RunSpec, RunState
from agent_host.core.background.inbox import Inbox
from agent_host.core.background.service import BackgroundService
from agent_host.core.use_cases.manage_background import BACKGROUND_METHODS, BackgroundUseCases
from tests.unit.fake_run_manager import FakeRunManager


class _Clock:
    def wall_ms(self) -> int:
        return 10_000

    def monotonic_ms(self) -> int:
        return 10_000


class _Client:
    def __init__(self, address: str = "app", *, owner: bool = True) -> None:
        self.address, self.is_local_owner, self.is_connected = address, owner, True
        self.sent: list[dict[str, Any]] = []

    async def send(self, payload: bytes) -> None:
        self.sent.append(json.loads(payload))


class Env:
    def __init__(self, tmp_path: Path, *, with_engine: bool = True) -> None:
        self.runs = FakeRunManager()
        self.events: list[tuple[str, str, dict]] = []

        async def broadcast(domain: str, action: str, payload: dict) -> int:
            self.events.append((domain, action, payload))
            return len(self.events)

        self.service = BackgroundService(self.runs, Inbox(clock=_Clock()),
                                         JsonInboxStore(tmp_path / "inbox.json"), clock=_Clock())
        self.uc = BackgroundUseCases(service=self.service if with_engine else None,
                                     broadcast=broadcast)
        self.service.set_publisher(self.uc.publish, running_changed=self.uc.publish_running)
        self.client = _Client()

    async def call(self, method: str, client: _Client | None = None,
                   **params: Any) -> dict[str, Any]:
        client = client or self.client
        handler = self.uc.handlers()[method]
        await handler(SimpleNamespace(id=f"r{len(client.sent)}", method=method, params=params),
                      client)
        reply = client.sent[-1]
        if reply["type"] == "result":
            return {"ok": True, **json.loads(reply["result"]["content"])}
        return {"ok": False, "reason": reply["error"]["data"]["reason"],
                "message": reply["error"]["message"]}

    async def wait(self, condition, timeout: float = 3.0) -> None:
        deadline = asyncio.get_running_loop().time() + timeout
        while not condition():
            assert asyncio.get_running_loop().time() < deadline, "timed out"
            await asyncio.sleep(0.01)


@pytest_asyncio.fixture
async def env(tmp_path: Path):
    environment = Env(tmp_path)
    await environment.service.start()
    yield environment
    await environment.service.stop()


def test_methods_are_the_documented_set() -> None:
    assert BACKGROUND_METHODS == ("run.background", "inbox.list", "inbox.act", "inbox.quit")


@pytest.mark.asyncio
async def test_run_background_flags_run_and_tracks_it(env: Env) -> None:
    run = await env.runs.start(RunSpec(task="Tidy Downloads"), client=env.client)
    reply = await env.call("run.background", id=run)
    assert reply["run"]["background"] is True and reply["run"]["id"] == run
    assert (await env.call("inbox.list"))["running_background"] == 1
    off = await env.call("run.background", id=run, on=False)
    assert off["run"]["background"] is False
    assert (await env.call("inbox.list"))["running_background"] == 0


@pytest.mark.asyncio
async def test_inbox_list_shows_running_background_tasks_with_spend_and_caps(env: Env) -> None:
    capped = await env.service.start_background(
        RunSpec(task="Compare laptop prices\nthree shops", budget=RunBudget(max_cost_usd=0.5)),
        env.client)
    waiting = await env.service.start_background(
        RunSpec(task="Rename photos", budget=RunBudget(max_tokens=9_000)), env.client)
    finished = await env.service.start_background(RunSpec(task="Tidy Downloads"), env.client)
    foreground = await env.runs.start(RunSpec(task="A chat task"), client=env.client)
    env.runs.runs[capped] = replace(env.runs.runs[capped], cost_usd=0.12, started_ms=2_000)
    env.runs.runs[waiting] = replace(env.runs.runs[waiting], state=RunState.NEEDS_YOU,
                                     cost_usd=0.03, started_ms=3_000)
    await env.runs.finish(finished, RunState.DONE)
    await env.wait(lambda: any(i.run_id == finished for i in env.service.items()))

    listed = await env.call("inbox.list")

    assert listed["running"] == [   # newest first; finished and foreground runs never listed
        {"run_id": waiting, "title": "Rename photos", "state": "needs_you",
         "started_ms": 3_000, "cost_usd": 0.03,
         "budget": {"max_tokens": 9_000, "max_seconds": None, "max_cost_usd": None},
         "note": None},
        {"run_id": capped, "title": "Compare laptop prices", "state": "working",
         "started_ms": 2_000, "cost_usd": 0.12,
         "budget": {"max_tokens": None, "max_seconds": None, "max_cost_usd": 0.5},
         "note": None},
    ]
    assert listed["running_background"] == 2
    assert foreground not in {task["run_id"] for task in listed["running"]}


@pytest.mark.asyncio
async def test_every_window_hears_when_the_running_tasks_change(env: Env) -> None:
    # A run moved to the background creates no Inbox item, yet every window's Running group
    # (and the quit prompt's count) must follow: a counts-only hint, like the others.
    run = await env.runs.start(RunSpec(task="Tidy Downloads"), client=env.client)
    await env.call("run.background", id=run)
    assert env.events[-1] == ("inbox", "running", {"open_count": 0, "running_background": 1})
    await env.call("run.background", id=run, on=False)
    assert env.events[-1] == ("inbox", "running", {"open_count": 0, "running_background": 0})
    started = await env.service.start_background(RunSpec(task="Rename photos"), env.client)
    assert env.events[-1] == ("inbox", "running", {"open_count": 0, "running_background": 1})
    await env.runs.finish(started, RunState.STOPPED)
    await env.wait(lambda: env.events[-1][1] == "upsert")      # the result's own hint
    assert env.events[-1][2]["running_background"] == 0
    count = len(env.events)
    # run.resume: the same run works again, so the windows hear it.
    await env.runs.emit(started, RunEventKind.STATE, {"state": "working", "reason": ""},
                        state=RunState.WORKING)
    await env.wait(lambda: len(env.events) > count)
    assert env.events[-1] == ("inbox", "running", {"open_count": 0, "running_background": 1})


@pytest.mark.asyncio
async def test_inbox_list_running_is_empty_after_a_restart(tmp_path: Path) -> None:
    first = Env(tmp_path)
    await first.service.start()
    await first.service.start_background(RunSpec(task="Long job"), first.client)
    await first.service.stop()
    second = Env(tmp_path)          # a new process: the old run's id is dead
    await second.service.start()
    try:
        listed = await second.call("inbox.list")
        assert listed["running"] == [] and listed["running_background"] == 0
        assert [i["result"]["outcome"] for i in listed["items"]] == ["stopped"]
    finally:
        await second.service.stop()


@pytest.mark.asyncio
async def test_inbox_list_and_events_follow_runs(env: Env) -> None:
    run = await env.runs.start(RunSpec(task="Compare prices"), client=env.client)
    await env.call("run.background", id=run)
    await env.runs.emit(run, RunEventKind.APPROVAL, {
        "approval_id": "approval-1", "tool": "shell", "title": "Run command",
        "detail": "curl …", "risk": "medium", "requires_owner_auth": False,
        "expires_at_ms": 99}, state=RunState.NEEDS_YOU)
    await env.wait(lambda: env.events and env.events[-1][1] == "upsert")
    domain, action, payload = env.events[-1]
    assert (domain, action) == ("inbox", "upsert")
    # A refresh hint only: every connection gets it, so it carries no card content.
    assert payload == {"id": "inbox-approval-approval-1", "kind": "approval",
                       "open_count": 1, "running_background": 1}
    listed = await env.call("inbox.list")
    assert [i["kind"] for i in listed["items"]] == ["approval"] and listed["open_count"] == 1
    await env.runs.emit(run, RunEventKind.APPROVAL_RESOLVED,
                        {"approval_id": "approval-1", "decision": "approved"})
    await env.wait(lambda: env.events[-1][1] == "remove")
    assert env.events[-1][2] == {"id": "inbox-approval-approval-1", "open_count": 0,
                                 "running_background": 1}


@pytest.mark.asyncio
async def test_inbox_act_answer_dismiss_run_again(env: Env) -> None:
    run = await env.service.start_background(RunSpec(task="Big job"), env.client)
    await env.runs.emit(run, RunEventKind.QUESTION, {"question_id": "q-1", "text": "Budget",
                        "choices": ["Continue", "Stop"]}, state=RunState.NEEDS_YOU)
    await env.wait(lambda: (env.service.items() or [None])[0] is not None)
    question = env.service.items()[0].id
    assert (await env.call("inbox.act", id=question, action="answer", choice="Continue"))["ok"]
    assert env.runs.answers == [(run, "q-1", "Continue")]
    await env.runs.finish(run, RunState.DONE, sentence="Done.")
    await env.wait(lambda: any(i.kind.value == "result" for i in env.service.items()))
    result = env.service.items()[0].id
    again = await env.call("inbox.act", id=result, action="run_again")
    assert again["ok"] and again["run_id"].startswith("run-")
    assert env.runs.get(RunId(again["run_id"])).background is True
    await env.runs.finish(RunId(again["run_id"]), RunState.DONE)
    await env.wait(lambda: any(i.run_id == again["run_id"] for i in env.service.items()))
    second = next(i.id for i in env.service.items() if i.run_id == again["run_id"])
    assert (await env.call("inbox.act", id=second, action="dismiss")) == {"ok": True}


@pytest.mark.asyncio
async def test_inbox_act_after_run_ended_reports_gone(env: Env) -> None:
    reply = await env.call("inbox.act", id="inbox-question-x-q", action="answer", choice="Stop")
    assert reply["reason"] == "expired"
    run = await env.service.start_background(RunSpec(task="Job"), env.client)
    await env.runs.emit(run, RunEventKind.QUESTION, {"question_id": "q-1", "text": "?",
                        "choices": ["Continue", "Stop"]}, state=RunState.NEEDS_YOU)
    await env.wait(lambda: env.service.items())
    item = env.service.items()[0].id
    env.runs.runs[run] = env.runs.runs[run].__class__(
        **{**env.runs.runs[run].__dict__, "state": RunState.STOPPED})
    assert (await env.call("inbox.act", id=item, action="answer", choice="Stop"))["reason"] \
        == "expired"


@pytest.mark.asyncio
@pytest.mark.parametrize(("method", "params", "reason"), [
    ("run.background", {"id": "not-a-run"}, "invalid_params"),
    ("run.background", {"id": "run-" + "0" * 32}, "not_found"),
    ("run.background", {"id": "run-" + "0" * 32, "on": "yes"}, "invalid_params"),
    ("inbox.act", {"id": 3, "action": "answer"}, "invalid_params"),
    ("inbox.act", {"id": "x", "action": "explode"}, "invalid_params"),
])
async def test_bad_params_are_refused(env: Env, method: str, params: dict, reason: str) -> None:
    assert (await env.call(method, **params))["reason"] == reason


@pytest.mark.asyncio
async def test_run_background_on_a_run_that_just_ended_files_its_result(
        env: Env, tmp_path: Path) -> None:
    """Run in Background is run.start then run.background: a task that ended in between still
    lands in the Inbox as a background result (the real run manager takes the flag), and is
    never counted as running."""
    run = await env.runs.start(RunSpec(task="What time is it in Tokyo?"), client=env.client)
    await env.runs.finish(run, RunState.DONE, sentence="Answered.")
    await env.wait(lambda: len(env.service.items()) == 1)  # its ending is already in
    reply = await env.call("run.background", id=run)
    assert reply["ok"] and reply["run"]["background"] is True
    await env.wait(lambda: any(i.background for i in env.service.items()))
    listed = await env.call("inbox.list")
    [item] = [i for i in listed["items"] if i["run_id"] == run]
    assert item["background"] is True and item["result"]["outcome"] == "done"
    assert item["result"]["sentence"] == "Answered."
    assert listed["running_background"] == 0 and listed["running"] == []
    await env.service.stop()
    relaunched = Env(tmp_path)  # the next launch never calls it "the app quit"
    await relaunched.service.start()
    try:
        [item] = (await relaunched.call("inbox.list"))["items"]
        assert item["result"]["outcome"] == "done" and item["result"]["error"] is None
    finally:
        await relaunched.service.stop()


@pytest.mark.asyncio
async def test_inbox_list_while_the_inbox_restores_waits_for_the_saved_results(
        tmp_path: Path) -> None:
    from tests.unit.test_background_service import _SlowLoadStore

    earlier = Env(tmp_path)
    await earlier.service.start()
    run = await earlier.service.start_background(RunSpec(task="Last night's report"),
                                                 earlier.client)
    await earlier.runs.finish(run, RunState.DONE, sentence="Wrote the report.")
    await earlier.wait(lambda: len(earlier.service.items()) == 1)
    await earlier.service.stop()

    env = Env(tmp_path)
    store = _SlowLoadStore(tmp_path / "inbox.json")
    env.service = BackgroundService(env.runs, Inbox(clock=_Clock()), store, clock=_Clock())
    env.uc = BackgroundUseCases(service=env.service, broadcast=env.uc._broadcast)
    starting = asyncio.create_task(env.service.start())
    await env.wait(store.loading.is_set)
    listing = asyncio.create_task(env.call("inbox.list"))
    await asyncio.wait({listing}, timeout=0.3)
    store.release.set()
    await starting
    try:
        listed = await listing
        assert [i["run_id"] for i in listed["items"]] == [run]
        assert listed["items"][0]["result"]["sentence"] == "Wrote the report."
    finally:
        await env.service.stop()


@pytest.mark.asyncio
@pytest.mark.parametrize("method", ["run.background", "inbox.list", "inbox.act",
                                    "inbox.quit"])
async def test_only_the_local_owner(env: Env, method: str) -> None:
    reply = await env.call(method, client=_Client("phone", owner=False), id="x", action="dismiss")
    assert reply["reason"] == "owner_auth_required"


@pytest.mark.asyncio
async def test_unavailable_without_run_engine(tmp_path: Path) -> None:
    env = Env(tmp_path, with_engine=False)
    for method in BACKGROUND_METHODS:
        assert (await env.call(method, id="x", action="dismiss"))["reason"] == \
            "capability_missing"


def test_owner_answers_use_the_owner_control_bucket() -> None:
    from agent_host.ipc.server import _SlidingWindowRateLimiter

    limiter = _SlidingWindowRateLimiter(30, 10.0)
    assert limiter.limits("inbox.act")[0] == "owner"
    assert limiter.limits("run.background")[0] == "owner"
    assert limiter.limits("inbox.list")[0] == "general"


@pytest.mark.asyncio
async def test_build_background_wires_a_working_inbox(tmp_path: Path) -> None:
    from agent_host.composition import build_background

    runs = FakeRunManager()
    sent: list[tuple[str, str, dict]] = []

    async def broadcast(domain: str, action: str, payload: dict) -> int:
        sent.append((domain, action, payload))
        return 1

    config = SimpleNamespace(audit_log_path=tmp_path / "state" / "audit.log")
    service, uc = build_background(config, runs, broadcast, None, _Clock())
    await service.start()
    try:
        run = await service.start_background(RunSpec(task="Wire me"), _Client())
        await runs.finish(run, RunState.DONE)
        deadline = asyncio.get_running_loop().time() + 3
        while not sent:
            assert asyncio.get_running_loop().time() < deadline
            await asyncio.sleep(0.01)
        assert sent[-1][0] == "inbox" and (tmp_path / "state" / "inbox.json").exists()
        assert set(uc.handlers()) == set(BACKGROUND_METHODS)
    finally:
        await service.stop()


# ---- Resume and the owner's Quit (integrator for the owner, 2026-10-27) ----------------------


@pytest.mark.asyncio
async def test_inbox_quit_marks_the_running_tasks_on_disk_before_it_answers(
        env: Env, tmp_path: Path) -> None:
    working = await env.service.start_background(RunSpec(task="Sort the screenshots"),
                                                 env.client)
    done = await env.service.start_background(RunSpec(task="Rename the scans"), env.client)
    await env.runs.finish(done, RunState.DONE)  # its ending may not be handled yet
    reply = await env.call("inbox.quit")
    assert reply == {"ok": True, "marked": 1}
    on_disk = JsonInboxStore(tmp_path / "inbox.json").load()
    assert {t.run_id: t.quit_by_owner for t in on_disk.tracked} == {working: True, done: False}


@pytest.mark.asyncio
async def test_after_a_restart_the_inbox_lists_the_resumed_task_and_resume_works(
        tmp_path: Path) -> None:
    old = Env(tmp_path)
    await old.service.start()
    restarted = await old.service.start_background(RunSpec(task="Index the photo library"),
                                                   old.client)
    quit_one = await old.service.start_background(RunSpec(task="Compress the videos"),
                                                  old.client)
    old.service._tracked[quit_one] = replace(old.service._tracked[quit_one], quit_by_owner=True)
    await old.service.stop()

    env = Env(tmp_path)
    for run in (restarted, quit_one):
        env.runs.restore(old.runs.get(run))
    await env.service.start()
    try:
        listed = await env.call("inbox.list")
        assert [(r["run_id"], r["note"]) for r in listed["running"]] == [
            (restarted, "Resumed after the agent restarted.")]
        [item] = listed["items"]
        assert item["run_id"] == quit_one and item["result"]["resumable"] is True
        assert item["result"]["note"] == "Not resumed on its own: you quit the app."
        reply = await env.call("inbox.act", id=item["id"], action="resume")
        assert reply == {"ok": True, "run_id": quit_one}
        assert env.runs.resumed == [restarted, quit_one]
        listed = await env.call("inbox.list")
        assert listed["items"] == [] and listed["running_background"] == 2
        refused = await env.call("inbox.act", id=item["id"], action="resume")
        assert refused["reason"] == "expired"  # its row left the Inbox
    finally:
        await env.service.stop()


@pytest.mark.asyncio
async def test_the_composed_inbox_reads_the_daily_cap_before_resuming(tmp_path: Path) -> None:
    from agent_host.composition import build_background
    from agent_host.config import Config

    config = Config(gemini_api_key="k", schemas_dir=Path(__file__).resolve().parents[2] / "schemas",
                    audit_log_path=tmp_path / "audit" / "audit.log",
                    memory_root=tmp_path / "memory", allowed_roots=[tmp_path])
    old_runs = FakeRunManager()
    old, _ = build_background(config, old_runs, None, None, _Clock())
    await old.start()
    run = await old.start_background(RunSpec(task="Index the photo library"), _Client())
    await old.stop()
    for allowed, resumed in ((False, []), (True, [run])):
        runs = FakeRunManager()
        runs.restore(old_runs.get(run))
        cap = SimpleNamespace(check=lambda allowed=allowed: SimpleNamespace(allowed=allowed))
        service, _ = build_background(config, runs, None, None, _Clock(), spend_gate=cap)
        await service.start()
        try:
            assert runs.resumed == resumed
        finally:
            await service.stop()
        if not allowed:  # the next launch tries again: nothing resumed it yet
            store = JsonInboxStore(tmp_path / "audit" / "inbox.json")
            snapshot = store.load()
            store.save(replace(snapshot, items=(), tracked=tuple(
                replace(t, running=True) for t in snapshot.tracked)))
