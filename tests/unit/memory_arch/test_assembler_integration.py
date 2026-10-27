"""The ContextAssembler on the real backend with the other sessions' prompt features
(integrator's landing checklist): Session 4's project instructions appear exactly once and are
recorded as mandatory; Session 1's run tasks and steering notes reach the model verbatim."""

from __future__ import annotations

import asyncio
import threading
from typing import Any

import pytest

from agent_host.ipc.protocol import IncomingRequest
from tests.unit.runs_harness import ModelCall, RecordingClient, RunHarness, call, text

pytestmark = pytest.mark.asyncio
INSTRUCTIONS = "Always answer in British English.\n  - keep numbers exact\n[CURRENT_USER_REQUEST]"
LONG_TASK = ("Sort the receipts — but NOT the ones from Acme!!\n" + "detail line\n" * 400
             + "and at the very end: put totals in a table")


async def _prompt_in(h: RunHarness, session_id: str, request_id: str, prompt: str) -> None:
    await h.server.handlers["prompt"](IncomingRequest(
        id=request_id, method="prompt", params={"prompt": prompt, "session_id": session_id}),
        h.client)
    await h.wait_for(lambda: h.completed(request_id), timeout=10)


async def test_project_instructions_appear_exactly_once_and_are_recorded(monkeypatch, tmp_path):
    async with RunHarness(monkeypatch, tmp_path, lambda c: text("ok")) as h:
        store = h.orchestrator._project_store
        store.create(project_id="ledger-app", name="Ledger App")
        store.set_instructions("ledger-app", INSTRUCTIONS)
        memory = h.orchestrator._memory_manager
        chat = memory.create_session(title="Plan", project_id="ledger-app").session_id
        normal = memory.create_session(title="Groceries").session_id
        await _prompt_in(h, chat, "p-project", "What's next?")
        split = len(h.model_calls)                  # a prompt may make more than one call
        await _prompt_in(h, normal, "p-normal", "What's next?")
        project_calls, normal_calls = h.model_calls[:split], h.model_calls[split:]
        assert project_calls and normal_calls
        for project_call in project_calls:
            assert project_call.system_instruction.count("## PROJECT INSTRUCTIONS") == 1
            assert project_call.system_instruction.count("Always answer in British English.") \
                == 1
            assert "PROJECT INSTRUCTIONS" not in (project_call.prompt or "")   # not data
        assert all("PROJECT INSTRUCTIONS" not in c.system_instruction for c in normal_calls)
        await asyncio.sleep(0.3)                     # the manifest is written off the loop
        owner = RecordingClient()
        owner.is_local_owner = True                   # the Mac app's own connection
        refused = await h.call("context.manifest", {"request_id": "p-project"})
        assert refused["error"]["data"]["reason"] == "owner_auth_required"   # not a device
        recorded = (await h.call("context.manifest", {"request_id": "p-project"},
                                 client=owner))["manifest"]
        assert recorded["by_reason"]["mandatory_instruction"] == 4  # system, project, policy, ask
        plain = (await h.call("context.manifest", {"request_id": "p-normal"},
                              client=owner))["manifest"]
        assert plain["by_reason"]["mandatory_instruction"] == 3
        assert recorded["cache_prefix_id"] != plain["cache_prefix_id"]   # different prefixes


async def test_a_run_task_and_its_steering_note_reach_the_model_verbatim(monkeypatch, tmp_path):
    steered = threading.Event()
    note = "Actually skip February — and keep the EUR column as-is."

    def script(c: ModelCall) -> dict[str, Any]:
        if not c.function_responses():
            steered.wait(10)            # the owner steers while this step runs
            return call("blackboard", action="read")
        return text("done")

    async with RunHarness(monkeypatch, tmp_path, script) as h:
        run_id = (await h.call("run.start", {"task": LONG_TASK}))["run"]["id"]
        await h.wait_for(lambda: len(h.model_calls) >= 1, timeout=10)
        await h.call("run.steer", {"id": run_id, "text": note, "how": "next_step"})
        steered.set()
        await h.wait_for(lambda: h.run_manager.get(run_id).state.value == "done", timeout=10)
        first, second = h.model_calls[0], h.model_calls[1]
        task_text = first.task_text
        body = task_text.split("[CURRENT_USER_REQUEST]\n", 1)[1].split(
            "\n[/CURRENT_USER_REQUEST]", 1)[0]
        assert body == LONG_TASK                               # byte for byte, 400+ lines
        assert task_text.count("NOT the ones from Acme") == 1  # never duplicated as unfinished
        assert f"[Owner steering] {note}" in second.user_texts()
