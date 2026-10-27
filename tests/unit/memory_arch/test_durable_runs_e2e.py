"""A run survives the app closing (spec §11, M2 exit; test matrix §23B "restart with stored
state", §23G "rewind after external effect"): on the real backend (RunHarness, scripted model)."""

from __future__ import annotations

import asyncio
import shutil
import threading
from pathlib import Path
from typing import Any

import pytest

from agent_host.contracts.types.memory_arch import EffectState
from agent_host.core.runs.run_manager import RESTORED_REASON
from tests.unit.runs_harness import ModelCall, RunHarness, call, text

TASK = "Post the finding, then summarize (keep the exact wording: 'ledger is balanced')"


def _snapshot(memory: Path, backup: Path) -> None:
    backup.mkdir()
    for name in ("arch.db", "arch.db-wal", "arch.db-shm"):
        if (memory / name).exists():
            shutil.copy2(memory / name, backup / name)


def _restore(backup: Path, memory: Path) -> None:
    for name in ("arch.db", "arch.db-wal", "arch.db-shm"):
        (memory / name).unlink(missing_ok=True)
        if (backup / name).exists():
            shutil.copy2(backup / name, memory / name)


@pytest.mark.asyncio
async def test_a_working_run_comes_back_after_the_app_closes_and_resumes_exactly(
        monkeypatch, tmp_path):
    blocked, release = threading.Event(), threading.Event()

    def before(c: ModelCall) -> dict[str, Any]:
        if not c.function_responses():
            return call("blackboard", action="post", text="ledger is balanced")
        blocked.set()                   # the second model call: the app "closes" here
        release.wait(20)
        return text("done before the crash")

    async with RunHarness(monkeypatch, tmp_path, before) as h:
        run_id = (await h.call("run.start", {"task": TASK}))["run"]["id"]
        await asyncio.get_running_loop().run_in_executor(None, blocked.wait, 20)
        assert await h.run_manager._durable.flush() == 1     # checkpoint 1 is on disk
        _snapshot(tmp_path / "memory", tmp_path / "crash")   # the disk as the crash left it
        release.set()
        await h.wait_for(lambda: h.run_manager.get(run_id).state.value == "done", timeout=10)
        first_history = [c.model_dump(exclude_none=True)
                         for c in h.model_calls[-1].contents or []]

    _restore(tmp_path / "crash", tmp_path / "memory")
    seen: list[ModelCall] = []

    def after(c: ModelCall) -> dict[str, Any]:
        seen.append(c)
        return text("finished after the restart")

    async with RunHarness(monkeypatch, tmp_path, after) as h:
        snapshot = h.run_manager.get(run_id)
        assert snapshot.state.value == "stopped" and snapshot.reason == RESTORED_REASON
        assert [ref.checkpoint for ref in snapshot.checkpoints] == ["ckpt-0001"]
        assert h.run_manager._runs[run_id].attempts == 1
        reply = await h.call("run.resume", {"id": run_id})
        assert "error" not in reply, reply
        await h.wait_for(lambda: h.run_manager.get(run_id).state.value == "done", timeout=10)
        assert h.run_manager._runs[run_id].attempts == 2       # a new request id, never reused
        resumed = [c.model_dump(exclude_none=True) for c in seen[0].contents or []]
        # The exact native conversation came back (prompt, the tool call, its result); the
        # owner's resume note is added as a text part of the last user turn.
        assert len(resumed) == len(first_history)
        assert resumed[:-1] == first_history[:-1]
        assert resumed[-1]["parts"][:-1] == first_history[-1]["parts"]
        note = resumed[-1]["parts"][-1]["text"]
        assert note == ("[Owner steering] Go on from where you stopped. "
                        "(The app closed while you were working.)")


@pytest.mark.asyncio
async def test_an_effect_in_flight_at_the_crash_is_held_until_checked(monkeypatch, tmp_path):
    """A tool step that started but never recorded its result is outcome-unknown after the
    restart: the resumed run is told so, and the first identical repeat is held once."""
    def script(c: ModelCall) -> dict[str, Any]:
        return text("ok")

    async with RunHarness(monkeypatch, tmp_path, script) as h:
        run_id = (await h.call("run.start", {"task": "rename the report"}))["run"]["id"]
        await h.wait_for(lambda: h.run_manager.get(run_id).state.value == "done", timeout=10)
        store = h.run_manager._durable._store
        from agent_host.contracts.types.memory_arch import EffectIntent
        # The crash state: the run still working, its rename dispatched without a receipt.
        run = h.run_manager._runs[run_id]
        h.run_manager._durable.flush_now()      # the run's end is written first
        run.control._take_checkpoint(1, len(run.control.history or []))
        h.run_manager._durable_checkpoint(run)           # the manager's own checkpoint path
        assert h.run_manager._durable.flush_now() == 1, h.run_manager._durable.failures
        assert store.latest(run_id) is not None
        store.set_status(run_id, "working")
        store.record_effect(run_id, EffectIntent(
            effect_id="fx-1", tool="files", action="rename", args_digest="sha256:x",
            state=EffectState.DISPATCHED, intent_revision=0, created_ms=1))
        _snapshot(tmp_path / "memory", tmp_path / "crash")
    _restore(tmp_path / "crash", tmp_path / "memory")
    async with RunHarness(monkeypatch, tmp_path, script) as h:
        run = h.run_manager._runs[run_id]
        assert run.state.value == "stopped"
        assert "files rename" in run.control._resume_text and "outcome is unknown" in \
            run.control._resume_text
        [effect] = h.run_manager._durable._store.effects(run_id)
        assert effect.state == EffectState.INDETERMINATE
