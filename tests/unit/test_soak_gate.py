"""Soak gate: the real backend through a long, mixed session and two abrupt restarts.

Owner ask (2026-10-27, after a full outbox journal blocked every answer): run the real backend
with a fake model through about 500 prompts (chats, runs, helpers, cancels, errors) across three
backend lives over the same folders, and check that every persisted store stays bounded and
that nothing left behind blocks anything. Each life but the last ends with a prompt still
running, the way a crash or a quit does. Three tests, one per workload, so `-n 3` runs them
side by side in under five minutes.
"""

from __future__ import annotations

import asyncio
import json
import threading
from pathlib import Path
from typing import Any

import pytest

from agent_host.contracts.types.errors import GeminiAPIError
from agent_host.contracts.types.inbox import MAX_INBOX_ITEMS
from agent_host.ipc.protocol import IncomingRequest
from tests.unit.runs_harness import ModelCall, RunHarness, call, text

LIVES = 3

# Stores a long session may grow, and the most each may hold afterwards.
STORE_BYTES_LIMIT = {
    "memory/reliability/active_requests.json": 4 * 1024,
    "memory/reliability/operation_journal.jsonl": 4 * 1024 * 1024,
}


ARCH_DB_BYTES_LIMIT = 4 * 1024 * 1024


def _request(model_call: ModelCall) -> str:
    """The prompt's own request (the composer keeps it whole in [CURRENT_USER_REQUEST])."""
    task = model_call.task_text
    start, end = "[CURRENT_USER_REQUEST]\n", "\n[/CURRENT_USER_REQUEST]"
    if start in task:
        return task[task.index(start) + len(start):].split(end, 1)[0]
    return task


def _inventory(root: Path) -> dict[str, int]:
    return {str(path.relative_to(root)): path.stat().st_size
            for path in sorted(root.rglob("*")) if path.is_file()}


def _arch_bytes(root: Path) -> int:
    """arch.db's main file (pages the database holds; its WAL is checkpointed into it)."""
    path = root / "memory" / "arch.db"
    return path.stat().st_size if path.exists() else 0


def _active_requests(root: Path) -> dict[str, Any]:
    path = root / "memory" / "reliability" / "active_requests.json"
    return json.loads(path.read_text() or "{}") if path.exists() else {}


class _Chat:
    """Drives one chat through a life: sends prompts one after another and waits for each end."""

    def __init__(self, harness: RunHarness, session_id: str) -> None:
        self.h, self.session_id = harness, session_id

    def ended(self, request_id: str) -> bool:
        return any(m.get("id") == request_id and (
            m.get("type") == "error" or (m.get("type") == "status" and m.get("status") == "complete"))
            for m in self.h.client.sent)

    async def send(self, request_id: str, prompt: str) -> None:
        await self.h.server.handlers["prompt"](IncomingRequest(
            id=request_id, method="prompt", params={"prompt": prompt, "session_id": self.session_id}),
            self.h.client)

    async def ask(self, request_id: str, prompt: str) -> None:
        await self.send(request_id, prompt)
        await self.h.wait_for(lambda: self.ended(request_id), timeout=20)

    async def history(self) -> list[dict[str, Any]]:
        rows: list[dict[str, Any]] = []
        anchor: int | None = None
        while True:
            params: dict[str, Any] = {"session_id": self.session_id, "limit": 120,
                                      "direction": "older" if anchor is not None else "latest"}
            if anchor is not None:
                params["anchor_turn_index"] = anchor
            page = await self.h.call("session.history_page", params)
            rows = page["messages"] + rows
            if not page["has_older"]:
                return rows
            anchor = page["oldest_turn_index"]


@pytest.mark.asyncio
async def test_soak_chats_keep_every_turn_and_every_store_bounded(monkeypatch, tmp_path) -> None:
    invoice = tmp_path / "invoice.txt"
    invoice.write_text("Total: 1,284.50")
    held = threading.Event()  # a "slow" answer waits here until the owner stops it

    def script(model_call: ModelCall) -> dict[str, Any]:
        kind, _, number = _request(model_call).partition(" ")
        if kind == "fail":
            raise GeminiAPIError("API key not valid.", status_code=400)
        if kind == "slow":
            held.wait(20)
            return text("Too late.")
        if kind == "tool" and not model_call.function_responses():
            return call("files", action="info", path=str(invoice))
        return text(f"Answer {number}.")

    # Per life: 40 answers, 10 errors, 10 tool steps, 6 stops, and one prompt left running.
    plan = (["answer"] * 4 + ["fail", "tool"]) * 10 + ["slow"] * 6
    session_id = ""
    sent: list[tuple[str, str]] = []
    arch_sizes: list[int] = []
    for life in range(LIVES):
        async with RunHarness(monkeypatch, tmp_path, script) as h:
            if not session_id:  # memory on, as the owner's chats are (the harness default is off)
                session_id = (await h.call("session.create", {"memory_mode": "on"}))["session_id"]
            chat = _Chat(h, session_id)
            # Nothing the last life left behind is still listed as running, and the chat answers.
            assert _active_requests(tmp_path) == {}, f"life {life}: stale active requests"
            for n, kind in enumerate(plan):
                rid = f"life{life}-{n}"
                prompt = f"{kind} {life}.{n}"
                sent.append((rid, prompt))
                if kind == "slow":
                    held.clear()
                    await chat.send(rid, prompt)
                    await h.wait_for(lambda prompt=prompt: any(
                        _request(c) == prompt for c in h.model_calls), timeout=20)
                    await h.server.handlers["cancel"](IncomingRequest(
                        id=f"stop-{rid}", method="cancel", params={"request_id": rid}), h.client)
                    await h.wait_for(lambda rid=rid: chat.ended(rid), timeout=20)
                    held.set()
                else:
                    await chat.ask(rid, prompt)
            if life < LIVES - 1:  # ends with a prompt still running (a crash or a quit)
                held.clear()
                prompt = f"slow {life}.left-running"
                sent.append((f"life{life}-left", prompt))
                await chat.send(f"life{life}-left", prompt)
                await h.wait_for(lambda prompt=prompt: any(
                    _request(c) == prompt for c in h.model_calls), timeout=20)
            rows = await chat.history() if life == LIVES - 1 else []
        held.set()
        arch_sizes.append(_arch_bytes(tmp_path))

    stores = _inventory(tmp_path)
    print("SOAK chat stores:", json.dumps(stores, indent=1), "arch.db per life:", arch_sizes)
    assert not (tmp_path / "memory" / "reliability" / "ipc_outbox.jsonl").exists()
    assert _active_requests(tmp_path) == {}
    for name, limit in STORE_BYTES_LIMIT.items():
        assert stores.get(name, 0) <= limit, f"{name}: {stores.get(name)} bytes"
    # arch.db (Session 7): the per-prompt context manifests are capped, so after the cap fills
    # the file grows only by what is kept for a time (usage calls 13 months, knowledge and
    # compaction 30 days), which a soak of minutes can't age out. Measured 2026-10-27:
    # 0.96 / 2.84 / 3.31 MB at the end of each life (manifests unbounded before: 4 MB and rising).
    assert arch_sizes[-1] <= ARCH_DB_BYTES_LIMIT, arch_sizes
    assert arch_sizes[2] - arch_sizes[1] <= (arch_sizes[1] - arch_sizes[0]) / 2, arch_sizes
    # Every prompt the owner sent is in the chat, answered or not.
    owner_turns = [row["content"] for row in rows if row["role"] == "user"]
    assert owner_turns == [prompt for _, prompt in sent], "a prompt went missing from history"


TERMINAL = {"done", "failed", "stopped"}


def _archive(root: Path) -> list[dict[str, Any]]:
    """The run index a restart reads (text-free): every run it lists, as stored."""
    for path in root.rglob("runs.json"):
        raw = json.loads(path.read_text() or "{}")
        runs = raw.get("runs", raw) if isinstance(raw, dict) else raw
        return list(runs.values()) if isinstance(runs, dict) else list(runs)
    return []


def _runs_script(tmp_path: Path, held: threading.Event):
    def script(model_call: ModelCall) -> dict[str, Any]:
        task = _request(model_call)
        if task.startswith("Research "):
            return text(f"Notes on {task.split()[1]}.")  # a helper answers its own task
        if task.startswith("Fail "):
            raise GeminiAPIError("API key not valid.", status_code=400)
        if task.startswith("Hold "):
            held.wait(20)
            return text("Too late.")
        if task.startswith("Lead "):
            responses = model_call.function_responses()
            started = [r["run_id"] for r in responses if r.get("ok") and "run_id" in r]
            if len(started) < 2:
                return call("delegate", task=f"Research {['hugo', 'astro'][len(started)]} {task}")
            if not any("results" in r for r in responses):
                return call("collect", ids=started, timeout_s=30)
            return text("Merged.")
        if not model_call.function_responses():
            return call("files", action="create_folder", path=str(tmp_path / "made" / task.split()[-1]))
        return text("Made it.")
    return script


async def _finish(h: RunHarness, run_ids: list[str]) -> None:
    await h.wait_for(lambda: all(
        str(h.run_manager.get(run_id).state.value) in TERMINAL for run_id in run_ids), timeout=60)


async def _start_of_life(tmp_path: Path, life: int) -> None:
    """Nothing a crashed life left behind still reads as running."""
    stale = [run for run in _archive(tmp_path) if run.get("state") not in TERMINAL]
    assert stale == [], f"life {life}: runs left running in the index: {stale}"
    assert _active_requests(tmp_path) == {}, f"life {life}: stale active requests"


async def _leave_one_running(h: RunHarness, held: threading.Event, life: int) -> None:
    held.clear()
    left = (await h.call("run.start", {"task": f"Hold {life}.left"}))["run"]["id"]
    await h.wait_for(lambda: str(h.run_manager.get(left).state.value) == "working", timeout=20)


def _check_run_stores(tmp_path: Path) -> None:
    stores = _inventory(tmp_path)
    print("SOAK run stores:", json.dumps(stores, indent=1))
    archive = _archive(tmp_path)
    assert 0 < len(archive) <= 2000
    assert [run for run in archive if run.get("state") not in TERMINAL] == []
    inbox = json.loads((tmp_path / "inbox.json").read_text())
    assert len(inbox["items"]) <= MAX_INBOX_ITEMS
    assert _active_requests(tmp_path) == {}
    for name, limit in STORE_BYTES_LIMIT.items():
        assert stores.get(name, 0) <= limit, f"{name}: {stores.get(name)} bytes"


@pytest.mark.asyncio
async def test_soak_runs_leave_nothing_stale(monkeypatch, tmp_path) -> None:
    held = threading.Event()  # a "hold" run waits here until the owner stops it
    script = _runs_script(tmp_path, held)
    for life in range(LIVES):
        async with RunHarness(monkeypatch, tmp_path, script) as h:
            await _start_of_life(tmp_path, life)
            batch: list[str] = []
            for n in range(60):  # ordinary runs, a few at a time (past the Inbox's cap overall)
                batch.append((await h.call("run.start", {"task": f"Make folder {life}-{n}"}))["run"]["id"])
                if len(batch) == 6:
                    await _finish(h, batch)
                    batch = []
            for n in range(6):
                batch.append((await h.call("run.start", {"task": f"Fail {life}.{n}"}))["run"]["id"])
            await _finish(h, batch)
            for n in range(4):
                held.clear()
                run_id = (await h.call("run.start", {"task": f"Hold {life}.{n}"}))["run"]["id"]
                await h.wait_for(lambda run_id=run_id: str(
                    h.run_manager.get(run_id).state.value) == "working", timeout=20)
                await h.call("run.stop", {"id": run_id})
                await _finish(h, [run_id])
                held.set()
            if life < LIVES - 1:  # ends with a run still working
                await _leave_one_running(h, held, life)
        held.set()
    _check_run_stores(tmp_path)


@pytest.mark.asyncio
async def test_soak_chat_leads_and_their_helpers_leave_nothing_stale(monkeypatch, tmp_path) -> None:
    held = threading.Event()
    script = _runs_script(tmp_path, held)
    leads = 0
    for life in range(LIVES):
        async with RunHarness(monkeypatch, tmp_path, script) as h:
            await _start_of_life(tmp_path, life)
            session_id = (await h.call("session.create", {"memory_mode": "on"}))["session_id"]
            for n in range(8):  # a chat lead with two helpers each (the app names the workspace)
                rid = f"lead-{life}-{n}"
                await h.server.handlers["prompt"](IncomingRequest(
                    id=rid, method="prompt", params={"prompt": f"Lead {life}.{n}", "session_id": session_id,
                                                     "workspace_id": "general"}),
                    h.client)
                await h.wait_for(lambda rid=rid: h.completed(rid), timeout=30)
                answer, = [m["result"]["content"] for m in h.sent_for(rid, "result")]
                assert answer == "Merged.", (rid, answer)
                leads += 1
            helpers = [run for run in h.run_manager.list() if run.spec.lead_session == session_id]
            assert len(helpers) == 16 and all(str(run.state.value) == "done" for run in helpers)
            if life < LIVES - 1:
                await _leave_one_running(h, held, life)
        held.set()
    assert leads == 24
    _check_run_stores(tmp_path)


async def _one_life(monkeypatch, tmp_path, script, body) -> None:
    async with RunHarness(monkeypatch, tmp_path, script) as h:
        await body(h)


@pytest.mark.asyncio
async def test_a_run_working_at_shutdown_is_indexed_as_stopped(monkeypatch, tmp_path) -> None:
    held = threading.Event()

    def script(model_call: ModelCall) -> dict[str, Any]:
        held.wait(20)
        return text("Too late.")

    run_id = ""

    async def start(h: RunHarness) -> None:
        nonlocal run_id
        run_id = (await h.call("run.start", {"task": "Hold the line"}))["run"]["id"]
        await h.wait_for(lambda: str(h.run_manager.get(run_id).state.value) == "working", timeout=20)

    try:
        await _one_life(monkeypatch, tmp_path, script, start)
    finally:
        held.set()
    entry, = _archive(tmp_path)
    assert entry["run_id"] == run_id and entry["state"] == "stopped"
    assert entry["interrupted"] is True


@pytest.mark.asyncio
async def test_stop_during_session_setup_never_starts_the_prompt(monkeypatch, tmp_path) -> None:
    from agent_host.core.runs.prompt_executor import PromptRunExecutor

    entered, release = asyncio.Event(), asyncio.Event()
    create_session = PromptRunExecutor._session

    async def hold_session(executor, run):
        session = await create_session(executor, run)
        entered.set()
        await release.wait()
        return session

    monkeypatch.setattr(PromptRunExecutor, "_session", hold_session)
    async with RunHarness(monkeypatch, tmp_path, lambda _: text("Unexpected.")) as h:
        run = (await h.call("run.start", {"task": "Stopping during session setup"}))["run"]["id"]
        await asyncio.wait_for(entered.wait(), timeout=5)
        await h.call("run.stop", {"id": run})
        release.set()
        await _finish(h, [run])
        assert h.model_calls == []
        assert h.run_manager.get(run).state.value == "stopped"


@pytest.mark.asyncio
async def test_shutdown_drains_run_before_it_can_register_a_prompt(monkeypatch, tmp_path) -> None:
    from agent_host.core.runs.prompt_executor import PromptRunExecutor

    entered = asyncio.Event()
    driver = None

    async def hold_session(_executor, _run):
        nonlocal driver
        driver = asyncio.current_task()
        entered.set()
        # Session setup has started, but the prompt is not yet in active_prompt_tasks.
        await asyncio.Event().wait()

    monkeypatch.setattr(PromptRunExecutor, "_session", hold_session)
    try:
        async with RunHarness(monkeypatch, tmp_path, lambda _: text("Done.")) as h:
            await h.call("run.start", {"task": "Start during shutdown"})
            await asyncio.wait_for(entered.wait(), timeout=5)
        assert driver is not None and driver.done()
        assert _active_requests(tmp_path) == {}
        [entry] = _archive(tmp_path)
        assert entry["state"] == "stopped" and entry["interrupted"] is True
    finally:
        if driver is not None and not driver.done():
            driver.cancel()
            await asyncio.gather(driver, return_exceptions=True)


@pytest.mark.asyncio
async def test_a_chat_leads_helpers_are_indexed(monkeypatch, tmp_path) -> None:
    def script(model_call: ModelCall) -> dict[str, Any]:
        task = _request(model_call)
        if task.startswith("Research "):
            return text("Notes.")
        responses = model_call.function_responses()
        started = [r["run_id"] for r in responses if r.get("ok") and "run_id" in r]
        if not started:
            return call("delegate", task="Research hugo")
        if not any("results" in r for r in responses):
            return call("collect", ids=started, timeout_s=30)
        return text("Merged.")

    async def lead(h: RunHarness) -> None:
        session_id = (await h.call("session.create", {"memory_mode": "on"}))["session_id"]
        await h.server.handlers["prompt"](IncomingRequest(
            id="lead", method="prompt", params={"prompt": "Lead the research", "session_id": session_id,
                                                "workspace_id": "general"}),
            h.client)
        await h.wait_for(lambda: h.completed("lead"), timeout=30)

    await _one_life(monkeypatch, tmp_path, script, lead)
    assert [run["state"] for run in _archive(tmp_path)] == ["done"]
