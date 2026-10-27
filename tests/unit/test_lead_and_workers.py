"""Session 3, lead + workers, end to end on the real backend (RunHarness) with a scripted model.

One chat prompt: the chat agent starts three child agents with `delegate`, waits for them with
`collect`, and answers with their merged results. The children are real runs (RunManager and
the prompt pipeline); the chat shows each delegation as a step.
"""

from __future__ import annotations

import pytest

from agent_host.contracts.types.domain import ExecutionMode
from agent_host.contracts.types.runs import RunState
from tests.unit.runs_harness import ModelCall, RunHarness, call, text

LEAD = "Compare hugo, jekyll and astro, use separate agents"
PARTS = {"hugo": "Hugo: Go, fastest builds.", "jekyll": "Jekyll: Ruby, GitHub Pages.",
         "astro": "Astro: islands, ships little JS."}


def request_of(model_call: ModelCall) -> str:
    """The prompt's own request (the backend wraps it in context blocks; Session 7 keeps it
    whole in [CURRENT_USER_REQUEST] and no longer repeats it as an unfinished request)."""
    task = model_call.task_text
    start, end = "[CURRENT_USER_REQUEST]\n", "\n[/CURRENT_USER_REQUEST]"
    if start in task:
        return task[task.index(start) + len(start):].split(end, 1)[0]
    return task


def script(model_call: ModelCall) -> dict:
    task = request_of(model_call)
    for name, answer in PARTS.items():
        if task.startswith(f"Research {name}"):
            return text(answer)                     # a child agent answers its own task
    responses = model_call.function_responses()
    started = [r["run_id"] for r in responses if r.get("ok") and "run_id" in r]
    collected = [r for r in responses if "results" in r]
    if len(started) < len(PARTS):
        name = list(PARTS)[len(started)]
        return call("delegate", task=f"Research {name} for a static-site comparison")
    if not collected:
        return call("collect", ids=started, timeout_s=60)
    merged = " | ".join(r["answer"] for r in collected[-1]["results"])
    return text(f"Merged: {merged}")


@pytest.mark.asyncio
async def test_lead_and_workers_end_to_end(monkeypatch, tmp_path):
    async with RunHarness(monkeypatch, tmp_path, script) as h:
        # The app names the chat's workspace (a project here); its agents run bound to it.
        session_id = await h.prompt("lead-1", LEAD, workspace_id="proj-sites")
        await h.wait_for(lambda: h.completed("lead-1"), timeout=30)

        result, = h.sent_for("lead-1", "result")
        answer = result["result"]["content"]
        assert answer == "Merged: " + " | ".join(PARTS.values())

        children = [r for r in h.run_manager.list() if r.spec.lead_session == session_id]
        assert len(children) == 3
        assert all(r.state is RunState.DONE for r in children)
        assert all(r.spec.mode is ExecutionMode.DIRECT and r.spec.parent is None
                   for r in children)
        assert {r.spec.workspace_id for r in children} == {"proj-sites"}
        assert sorted(r.spec.task.split()[1] for r in children) == sorted(PARTS)

        cards = [m["tool"] for m in h.sent_for("lead-1", "tool_call")
                 if m["tool"]["name"] in {"delegate", "collect"}
                 and m["tool"].get("status") == "success"]
        started = [c for c in cards if c["name"] == "delegate"]
        assert [c["result"] for c in started] == [
            f"Started agent: Research {name} for a static-site comparison" for name in PARTS]
        assert {c["arguments"]["run_id"] for c in started} == {r.id for r in children}
        collected, = [c for c in cards if c["name"] == "collect"]
        assert collected["result"] == "Collected 3 agents"


def child_tries_to_delegate(model_call: ModelCall) -> dict:
    task = request_of(model_call)
    if task.startswith("Research hugo"):
        if model_call.function_responses():
            refusal = model_call.function_responses()[-1]
            return text(f"Child saw: {refusal.get('error', 'no error')}")
        return call("delegate", task="Research a grandchild")
    responses = model_call.function_responses()
    started = [r["run_id"] for r in responses if r.get("ok") and "run_id" in r]
    if not started:
        return call("delegate", task="Research hugo")
    if not any("results" in r for r in responses):
        return call("collect", ids=started, timeout_s=60)
    return text("Answers: " + " || ".join(r["answer"] for r in responses[-1]["results"]))


@pytest.mark.asyncio
async def test_children_cannot_delegate_end_to_end(monkeypatch, tmp_path):
    async with RunHarness(monkeypatch, tmp_path, child_tries_to_delegate) as h:
        await h.prompt("lead-2", "Use an agent to research hugo", workspace_id="general")
        await h.wait_for(lambda: h.completed("lead-2"), timeout=30)
        result, = h.sent_for("lead-2", "result")
        assert result["result"]["content"] == (
            "Answers: Child saw: Agents started by another agent can't start agents of their "
            "own. Do this part yourself.")
        assert len(h.run_manager.list()) == 1          # no grandchild was started
