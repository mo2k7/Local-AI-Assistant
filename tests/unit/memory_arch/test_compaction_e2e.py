"""Adaptive compaction in a live run (spec §10, M5 exit) on the real backend: old, finished tool
results are stored exactly and stubbed; the run's own words stay; the model can read an archived
result back byte for byte; the decision is logged."""

from __future__ import annotations

import asyncio
from typing import Any

import pytest

from tests.unit.runs_harness import ModelCall, RunHarness, call, text

pytestmark = pytest.mark.asyncio
TASK = "Collect the findings, then report. Do NOT include anything about Acme."


def _stub_ids(c: ModelCall) -> list[str]:
    ids = []
    for content in c.contents or []:
        for part in content.parts or []:
            response = part.function_response
            if response is not None and isinstance(response.response, dict):
                inner = response.response.get("output") if "output" in response.response \
                    else response.response
                for candidate in (response.response, inner if isinstance(inner, dict) else {}):
                    if "archived_result" in candidate:
                        ids.append(candidate["archived_result"])
    return ids


async def test_finished_results_are_archived_and_read_back_exactly(monkeypatch, tmp_path):
    seen: list[ModelCall] = []
    readback: dict[str, Any] = {}

    def script(c: ModelCall) -> dict[str, Any]:
        seen.append(c)
        step = len(c.function_responses())
        if step < 4:
            return call("blackboard", action="post", text=f"finding {step} " + "x" * 3900)
        if step < 8:
            return call("blackboard", action="read")
        stubs = _stub_ids(c)
        if stubs and "read" not in readback:
            readback["read"] = stubs[0]
            return call("artifact", action="read_archived", id=stubs[0])
        if "read" in readback and "result" not in readback:
            readback["result"] = c.function_responses()[-1]
        return text("report done")

    async with RunHarness(monkeypatch, tmp_path, script) as h:
        run_id = (await h.call("run.start", {"task": TASK}))["run"]["id"]
        await h.wait_for(lambda: h.run_manager.get(run_id).state.value == "done", timeout=20)
        notes = [e.payload.get("text", "") for e in h.run_manager._runs[run_id].events
                 if e.kind.value == "status"]
        # The run's own timeline says so, in plain words.
        assert any(n.startswith("Stored ") and "read them back" in n for n in notes), notes

    assert readback.get("read"), "an older tool result was archived and stubbed"
    stubbed_call = next(c for c in seen if _stub_ids(c))
    # The owner's task is never touched; every model turn is still there, in order.
    assert TASK in stubbed_call.task_text
    roles = [content.role for content in stubbed_call.contents or []]
    assert roles.count("model") == len(stubbed_call.function_responses())
    # The archived original comes back exactly (the full blackboard page as it was read).
    original = readback["result"]["output"]["archived_result"]
    assert original["name"] == "blackboard"
    assert "finding 0 " + "x" * 3900 in original["response"]["output"]["text"]


async def test_compact_now_with_nothing_finished_says_so_in_the_chat_and_on_the_run(
        monkeypatch, tmp_path):
    """The owner asked; nothing was big and finished enough to store. The chat gets a
    `context.compact_skipped` event (the app shows why) and a run's card a plain status line;
    neither pretends something was stored."""
    import threading

    from agent_host.ipc.protocol import IncomingRequest
    from tests.unit.runs_harness import RecordingClient

    asked = threading.Event()

    def script(c: ModelCall) -> dict[str, Any]:
        if not c.function_responses():
            asked.wait(10)                      # Compact Now arrives while this step runs
            return call("blackboard", action="read")
        return text("done")

    async with RunHarness(monkeypatch, tmp_path, script) as h:
        owner = RecordingClient()
        owner.is_local_owner = True
        session = h.orchestrator._memory_manager.create_session(title="Tidy").session_id
        prompt = asyncio.ensure_future(h.server.handlers["prompt"](IncomingRequest(
            id="p-1", method="prompt", params={"prompt": "Tidy my notes", "session_id": session}),
            h.client))
        await h.wait_for(lambda: len(h.model_calls) >= 1, timeout=10)
        reply = await h.call("context.compact", {"request_id": "p-1"}, client=owner)
        assert reply["where"] == "running"
        asked.set()
        await prompt
        await h.wait_for(lambda: h.completed("p-1"), timeout=10)
        events = [m["system"] for m in h.sent_for("p-1") if isinstance(m.get("system"), dict)
                  and m["system"].get("domain") == "context"]
        assert [(e["action"], e["payload"]) for e in events] == [
            ("compact_skipped", {"reason": "nothing_finished", "forced": True})]

        asked.clear()
        run_id = (await h.call("run.start", {"task": "Tidy my notes"}))["run"]["id"]
        await h.wait_for(lambda: h.model_calls and len(h.model_calls) >= 3, timeout=10)
        await h.call("context.compact", {"run_id": run_id}, client=owner)
        asked.set()
        await h.wait_for(lambda: h.run_manager.get(run_id).state.value == "done", timeout=10)
        notes = [e.payload.get("text", "") for e in h.run_manager._runs[run_id].events
                 if e.kind.value == "status"]
        assert "Nothing to compact yet: this task has no finished results to store." in notes
        assert not any(n.startswith("Stored ") for n in notes)

        # An agent that isn't working is refused, never "scheduled" into nothing, and a press
        # is tied to the prompt it was made for: a resumed run's new prompt never inherits it.
        ended = await h.call("context.compact", {"run_id": run_id}, client=owner)
        assert ended["error"]["data"]["reason"] == "not_in_flight"
        assert h.orchestrator._memory_arch.forced == set()
