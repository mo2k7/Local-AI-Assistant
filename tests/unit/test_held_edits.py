"""Best-of-N variants with real edits (Session 3, landing 2): a held variant changes files only in
its own copy. The flag is host-only on the run's spec and bound to the variant's prompt; the
delegate tool, the files tool's changes and computer use refuse while it is bound.
"""

from __future__ import annotations

import pytest

from agent_host.contracts.ports.access import bind_held_edits, held_edits, reset_held_edits
from agent_host.contracts.types.domain import ExecutionMode
from agent_host.contracts.types.runs import RunId, RunSpec, RunState, is_run_id
from agent_host.core.orchestration.delegation import (
    HELD_DELEGATE_TEXT, DelegationCaller, DelegationService,
)
from tests.unit.mission_fakes import Clock, FakeRuns, snapshot
from tests.unit.runs_harness import ModelCall, RunHarness, call, text


def test_held_edits_is_host_only():
    spec = RunSpec("Fix the flaky test", held_edits=True)
    assert spec.to_wire()["held_edits"] is True
    assert "held_edits" not in RunSpec("Fix it").to_wire()      # fixtures stay unchanged
    with pytest.raises(ValueError, match="unknown fields"):
        RunSpec.from_wire({"task": "Fix it", "held_edits": True})
    with pytest.raises(ValueError, match="held_edits"):
        RunSpec("Fix it", held_edits="yes")  # type: ignore[arg-type]


def test_held_edits_contextvar_binds_and_resets():
    assert held_edits() is False
    token = bind_held_edits()
    try:
        assert held_edits() is True
    finally:
        reset_held_edits(token)
    assert held_edits() is False


def _run_id_of(request_id: str) -> RunId | None:
    base = request_id.split(".", 1)[0]
    return RunId(base) if is_run_id(base) else None


@pytest.mark.asyncio
async def test_held_variant_delegate_never_starts_a_child():
    runs = FakeRuns()
    lead = runs.add(snapshot(RunSpec("Fix the flaky test", held_edits=True),
                             state=RunState.WORKING))
    service = DelegationService(runs, run_id_of=_run_id_of, spend=None, clock=Clock())
    caller = DelegationCaller(request_id=str(lead.id), session_id="s-1", client=None,
                              mode=ExecutionMode.DIRECT, workspace_id="general")
    token = bind_held_edits()
    try:
        result = await service.handle("delegate", {"task": "Research hugo"}, caller)
    finally:
        reset_held_edits(token)
    assert result == {"ok": False, "error": HELD_DELEGATE_TEXT}
    assert runs.started == []
    # The same lead without the bound flag may delegate (the check is the contextvar).
    assert (await service.handle("delegate", {"task": "Research hugo"}, caller))["ok"]
    await service.close()


def _held_script(tmp_path):
    def script(model_call: ModelCall) -> dict:
        responses = model_call.function_responses()
        if not responses:
            return call("files", action="create_folder", path=str(tmp_path / "made-by-variant"))
        if len(responses) == 1:
            return call("delegate", task="Research a helper")
        if len(responses) == 2:
            return call("files", action="list", path=str(tmp_path))
        texts = [r.get("error") or r.get("output") or "" for r in responses[:2]]
        return text(" || ".join(str(t) for t in texts))
    return script


@pytest.mark.asyncio
async def test_a_held_runs_prompt_binds_the_flag_end_to_end(monkeypatch, tmp_path):
    async with RunHarness(monkeypatch, tmp_path, _held_script(tmp_path)) as h:
        rid = await h.run_manager.start(RunSpec("Try a fix", held_edits=True,
                                                workspace_id="general"), client=h.client)
        await h.wait_for(lambda: h.run_manager.get(rid).state.is_terminal, timeout=20)
        assert h.run_manager.get(rid).state is RunState.DONE
        assert not (tmp_path / "made-by-variant").exists()
        assert [r.id for r in h.run_manager.list()] == [rid]           # no child started
        listed = [c for c in h.model_calls if len(c.function_responses()) == 3]
        assert listed, "the read-only listing still ran"
        answer = h.model_calls[-1].function_responses()
        assert "only in its own copy" in str(answer[0])
        assert answer[1] == {"ok": False, "error": HELD_DELEGATE_TEXT}


def _computer_script(model_call: ModelCall) -> dict:
    responses = model_call.function_responses()
    if not responses:
        return call("computer_use", task="Open Safari and change the homepage")
    return text(str(responses[0].get("output") or responses[0].get("error") or responses[0]))


@pytest.mark.asyncio
async def test_a_held_variant_never_gets_computer_use_and_never_asks(monkeypatch, tmp_path):
    from agent_host.contracts.types.runs import RunEventKind
    from agent_host.core.orchestrator import HELD_COMPUTER_TEXT

    async with RunHarness(monkeypatch, tmp_path, _computer_script) as h:
        rid = await h.run_manager.start(RunSpec("Try a fix", held_edits=True,
                                                workspace_id="general"), client=h.client)
        await h.wait_for(lambda: h.run_manager.get(rid).state.is_terminal, timeout=20)
        events = h.run_manager._runs[RunId(rid)].events
        assert not any(e.kind is RunEventKind.APPROVAL for e in events)   # no card at all
        assert HELD_COMPUTER_TEXT in str(h.model_calls[-1].function_responses()[0])


@pytest.mark.asyncio
async def test_the_computer_session_itself_refuses_a_held_prompt():
    """The backstop under the orchestrator's refusal: the session never perceives or acts."""
    from tests.unit.test_cu_live_ipc import Model, call as cu_call, make

    infra, app, _audit, client = make(Model([cu_call("done", intent="Finish", summary="x",
                                                      evidence="x")]))
    perceived: list[str] = []
    app.on_perceive = lambda op_id, n: perceived.append(op_id)
    token = bind_held_edits()
    try:
        outcome = await infra.run_computer_session(task="Open Safari", client=client,
                                                   envelope_request_id="req-held",
                                                   model="gemini-3.8-flash")
    finally:
        reset_held_edits(token)
    assert outcome == {"ok": False, "output": "A Best-of-N version can't use the computer",
                       "steps": 0}
    assert perceived == []
