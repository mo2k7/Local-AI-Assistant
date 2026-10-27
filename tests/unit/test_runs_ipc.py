"""run.* over IPC: replies, notifications, errors and rate buckets (docs/runs-protocol.md)."""

from __future__ import annotations

import asyncio
import json
import re
from pathlib import Path
from typing import Any

import pytest

from agent_host.contracts.types.ipc_errors import ERROR_REASONS
from agent_host.ipc.server import IPCServer, _SlidingWindowRateLimiter
from tests.unit.runs_harness import ModelCall, RunHarness, call, text

_DOC = Path(__file__).resolve().parents[2] / "docs" / "runs-protocol.md"
_METHODS = ("run.start", "run.stop", "run.list", "run.subscribe", "run.unsubscribe",
            "run.steer", "run.pin", "run.unpin", "run.rewind", "run.budget", "run.answer")


def _notes(h: RunHarness, run_id: str, action: str | None = None) -> list[dict[str, Any]]:
    return [m["system"] for m in h.client.sent
            if m.get("type") == "system" and m.get("id") == run_id
            and m["system"].get("domain") == "run"
            and (action is None or m["system"].get("action") == action)]


async def _wait_state(h: RunHarness, run_id: str, state: str) -> None:
    await h.wait_for(lambda: (h.run_manager.get(run_id).state.value == state))


@pytest.mark.asyncio
async def test_every_run_method_is_registered_traced_and_documented(monkeypatch, tmp_path):
    async with RunHarness(monkeypatch, tmp_path, lambda c: text("ok")) as h:
        assert set(_METHODS) <= set(h.server.handlers)
    from agent_host.ipc import server as server_module
    assert set(_METHODS) <= server_module._TRACE_METHODS
    doc = _DOC.read_text(encoding="utf-8")
    for method in _METHODS:
        assert f"`{method}`" in doc


def test_rate_buckets():
    bucket = _SlidingWindowRateLimiter(30, 10.0).limits
    assert bucket("run.subscribe")[0] == "run"
    assert {bucket(m)[0] for m in ("run.stop", "run.steer", "run.answer")} == {"owner"}
    assert {bucket(m)[0] for m in ("run.start", "run.list", "run.pin", "run.rewind")} == {
        "general"}
    assert {"run.subscribe", "run.stop", "run.steer", "run.answer"} <= IPCServer.CONTROL_METHODS


def test_documented_error_reasons_are_stable_ipc_reasons():
    section = _DOC.read_text(encoding="utf-8").split("## 6. Errors", 1)[1].split("\n## ", 1)[0]
    reasons = re.findall(r"^\| `([a-z_]+)` \|", section, flags=re.MULTILINE)
    assert reasons and set(reasons) <= ERROR_REASONS


@pytest.mark.asyncio
async def test_run_start_reply_and_state_notifications_match_the_protocol(monkeypatch, tmp_path):
    async with RunHarness(monkeypatch, tmp_path, lambda c: text("Done.")) as h:
        reply = await h.call("run.start", {"task": "Summarize the plan",
                                           "budget": {"max_tokens": 5000}})
        run = reply["run"]
        assert run["id"].startswith("run-") and run["spec"]["budget"]["max_tokens"] == 5000
        expected = json.loads((Path(__file__).resolve().parents[2] / "tests" / "fixtures" /
                               "runs" / "run_snapshot.json").read_text(encoding="utf-8"))
        assert list(run) == list(expected)
        sub = await h.call("run.subscribe", {"id": run["id"]})
        assert sub["run"]["id"] == run["id"]
        await _wait_state(h, run["id"], "done")
        await h.wait_for(lambda: any(n["action"] == "event" and n["payload"]["kind"] == "finished"
                                     for n in _notes(h, run["id"])))
        states = _notes(h, run["id"], "state")
        assert states and all(set(n["payload"]) == {"seq", "run"} for n in states)
        events = _notes(h, run["id"], "event")
        assert {"text", "finished"} <= {n["payload"]["kind"] for n in events}
        seqs = [n["payload"]["seq"] for n in _notes(h, run["id"])]
        assert seqs == sorted(seqs) and len(seqs) == len(set(seqs))
        listed = await h.call("run.list")
        assert [r["id"] for r in listed["runs"]] == [run["id"]]


@pytest.mark.asyncio
async def test_subscribe_replays_then_follows_live_in_seq_order(monkeypatch, tmp_path):
    async with RunHarness(monkeypatch, tmp_path, lambda c: text("Done.")) as h:
        run_id = (await h.call("run.start", {"task": "Summarize it"}))["run"]["id"]
        await _wait_state(h, run_id, "done")
        h.client.sent.clear()
        await h.call("run.subscribe", {"id": run_id, "from_seq": 2})
        await h.wait_for(lambda: any(n["action"] == "event" and n["payload"]["kind"] == "finished"
                                     for n in _notes(h, run_id)))
        seqs = [n["payload"]["seq"] for n in _notes(h, run_id)]
        assert seqs[0] == 3 and seqs == list(range(3, 3 + len(seqs)))
        assert (await h.call("run.unsubscribe", {"id": run_id})) == {}


@pytest.mark.asyncio
async def test_invalid_params_use_the_documented_reasons(monkeypatch, tmp_path):
    hold = asyncio.Event()

    class Notes:
        async def execute(self, arguments: dict[str, Any], *, ctx: Any) -> Any:
            await hold.wait()
            from agent_host.contracts.types.result import Success
            return Success({"ok": True, "output": "saved"})

    def script(c: ModelCall) -> dict[str, Any]:
        return text("ok") if c.function_responses() else call(
            "manage_notes", action="create", content="x")

    async with RunHarness(monkeypatch, tmp_path, script, plugins={"manage_notes": Notes()}) as h:
        def reason(reply: dict[str, Any]) -> str:
            return reply["error"]["data"]["reason"]

        missing = "run-" + "0" * 32
        assert reason(await h.call("run.start", {})) == "invalid_params"
        assert reason(await h.call("run.start", {"task": "x", "god_mode": True})) == "invalid_params"
        assert reason(await h.call("run.stop", {"id": "nope"})) == "invalid_params"
        assert reason(await h.call("run.stop", {"id": missing})) == "not_found"
        assert reason(await h.call("run.steer", {"id": missing, "text": "x",
                                                 "how": "next_step"})) == "not_found"
        live = (await h.call("run.start", {"task": "Summarize slowly"}))["run"]["id"]
        assert reason(await h.call("run.steer", {"id": live, "text": "x",
                                                 "how": "sideways"})) == "invalid_params"
        assert reason(await h.call("run.answer", {"id": live, "question_id": "q-1",
                                                  "choice": "Continue"})) == "not_found"
        assert reason(await h.call("run.rewind", {"id": live, "checkpoint": "ckpt-9999"})) == (
            "not_found")
        assert reason(await h.call("run.start", {"task": "x", "continues": live})) == (
            "invalid_params")
        steer = await h.call("run.steer", {"id": live, "text": "Use bullet points",
                                           "how": "next_step"})
        assert steer["steer_id"].startswith("steer-")
        rule = await h.call("run.pin", {"id": live, "rule": "Keep it short"})
        assert rule["rule_id"].startswith("rule-")
        assert await h.call("run.unpin", {"id": live, "rule_id": rule["rule_id"]}) == {}
        budget = await h.call("run.budget", {"id": live, "budget": {"max_seconds": 600}})
        assert budget["run"]["spec"]["budget"]["max_seconds"] == 600
        hold.set()
        await _wait_state(h, live, "done")
        assert reason(await h.call("run.steer", {"id": live, "text": "late",
                                                 "how": "queue"})) == "not_in_flight"


@pytest.mark.asyncio
async def test_steer_status_notification_uses_action_steer_status(monkeypatch, tmp_path):
    hold, entered = asyncio.Event(), asyncio.Event()

    class Notes:
        async def execute(self, arguments: dict[str, Any], *, ctx: Any) -> Any:
            entered.set()
            await hold.wait()
            from agent_host.contracts.types.result import Success
            return Success({"ok": True, "output": "saved"})

    def script(c: ModelCall) -> dict[str, Any]:
        return text("ok") if c.function_responses() else call(
            "manage_notes", action="create", content="x")

    async with RunHarness(monkeypatch, tmp_path, script, plugins={"manage_notes": Notes()}) as h:
        run_id = (await h.call("run.start", {"task": "Summarize slowly"}))["run"]["id"]
        await h.call("run.subscribe", {"id": run_id})
        await asyncio.wait_for(entered.wait(), 5)  # inside step 1's tool: the note lands at 2
        steer_id = (await h.call("run.steer", {"id": run_id, "text": "Shorter",
                                               "how": "next_step"}))["steer_id"]
        hold.set()
        await _wait_state(h, run_id, "done")
        await h.wait_for(lambda: any(n["payload"].get("status") == "applied"
                                     for n in _notes(h, run_id, "steer_status")))
        statuses = [n["payload"] for n in _notes(h, run_id, "steer_status")]
        assert [s["status"] for s in statuses] == ["sent", "applied"]
        assert set(statuses[0]) == {"id", "seq", "steer_id", "status", "step"}
        assert statuses[0]["steer_id"] == steer_id and statuses[1]["step"] == 2
        assert not [n for n in _notes(h, run_id, "event") if n["payload"]["kind"] in {
            "state", "steer_status"}]
