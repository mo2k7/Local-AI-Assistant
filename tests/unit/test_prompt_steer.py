"""prompt.steer: the owner corrects a running chat prompt the way a run is steered (R7)."""

from __future__ import annotations

import asyncio
from typing import Any

import pytest

from agent_host.contracts.types.result import Success
from agent_host.core.runs.control import INTERRUPTED_TEXT
from tests.unit.runs_harness import ModelCall, RecordingClient, RunHarness, call, text

_RID = "chat-steer-1"


class _Notes:
    def __init__(self) -> None:
        self.entered, self.release = asyncio.Event(), asyncio.Event()

    async def execute(self, arguments: dict[str, Any], *, ctx: Any) -> Any:
        self.entered.set()
        await self.release.wait()
        return Success({"ok": True, "output": "saved"})


def _notes_then(answer: str) -> Any:
    def script(c: ModelCall) -> dict[str, Any]:
        if not c.function_responses():
            return call("manage_notes", action="create", content="x")
        return text(answer)
    return script


def _statuses(h: RunHarness, steer_id: str) -> list[tuple[str, Any]]:
    return [(m["system"]["payload"]["status"], m["system"]["payload"]["step"])
            for m in h.client.sent if m.get("id") == _RID and m.get("type") == "system"
            and m["system"].get("domain") == "steer"
            and m["system"]["payload"].get("steer_id") == steer_id]


async def _steer(h: RunHarness, note: str, how: str = "next_step", **extra: Any) -> dict[str, Any]:
    return await h.call("prompt.steer", {"request_id": _RID, "text": note, "how": how, **extra},
                        client=extra.pop("client", None) if "client" in extra else None)


@pytest.mark.asyncio
async def test_a_chat_correction_lands_at_the_next_step(monkeypatch, tmp_path):
    notes = _Notes()
    async with RunHarness(monkeypatch, tmp_path, _notes_then("done"),
                          plugins={"manage_notes": notes}) as h:
        await h.prompt(_RID, "Summarize this into a note")
        await asyncio.wait_for(notes.entered.wait(), 5)
        assert "artifact" not in h.model_calls[0].tool_names
        reply = await _steer(h, "Now total the sales per region")
        steer_id = reply["steer_id"]
        notes.release.set()
        await h.wait_for(lambda: h.completed(_RID))
        assert h.model_calls[1].user_texts()[-1] == "[Owner steering] Now total the sales per region"
        assert "artifact" in h.model_calls[1].tool_names
        roster = h.model_calls[1].system_instruction.partition("Tools for this request: ")[2]
        assert "`artifact`" in roster.partition(".")[0]
        assert _statuses(h, steer_id) == [("sent", None), ("applied", 2)]


@pytest.mark.asyncio
async def test_interrupt_stops_the_chat_step_and_queue_waits_for_the_answer(monkeypatch, tmp_path):
    notes = _Notes()

    def script(c: ModelCall) -> dict[str, Any]:
        if c.index == 1:
            return call("manage_notes", action="create", content="x")
        return text(f"answer {c.index}")

    async with RunHarness(monkeypatch, tmp_path, script, plugins={"manage_notes": notes}) as h:
        await h.prompt(_RID, "Summarize this into a note")
        await asyncio.wait_for(notes.entered.wait(), 5)
        queued = (await _steer(h, "Then add a title", how="queue"))["steer_id"]
        interrupt = (await _steer(h, "Use French", how="interrupt"))["steer_id"]
        await h.wait_for(lambda: h.completed(_RID))
        second, third = h.model_calls[1], h.model_calls[2]
        assert {"ok": False, "output": INTERRUPTED_TEXT} in second.function_responses()
        assert second.user_texts()[-1] == "[Owner steering] Use French"
        assert third.user_texts()[-1] == "[Owner steering] Then add a title"
        assert [s for s, _ in _statuses(h, interrupt)] == ["sent", "interrupted", "applied"]
        assert [s for s, _ in _statuses(h, queued)] == ["sent", "queued", "applied"]


@pytest.mark.asyncio
async def test_steering_is_refused_for_other_clients_ended_prompts_and_bad_input(
        monkeypatch, tmp_path):
    notes = _Notes()
    async with RunHarness(monkeypatch, tmp_path, _notes_then("done"),
                          plugins={"manage_notes": notes}) as h:
        await h.prompt(_RID, "Summarize this into a note")
        await asyncio.wait_for(notes.entered.wait(), 5)
        other = RecordingClient()
        refused = await h.call("prompt.steer", {"request_id": _RID, "text": "x", "how": "queue"},
                               client=other)
        assert refused["error"]["data"]["reason"] == "not_owner"
        for bad in ({"text": ""}, {"text": "x" * 4001}, {"text": "x", "how": "sideways"}):
            reply = await h.call("prompt.steer", {"request_id": _RID, "how": "next_step", **bad})
            assert reply["error"]["data"]["reason"] == "invalid_params"
        notes.release.set()
        await h.wait_for(lambda: h.completed(_RID))
        late = await _steer(h, "too late")
        assert late["error"]["data"]["reason"] == "not_in_flight"
        assert (await h.call("prompt.steer", {"request_id": "nope", "text": "x"}))[
            "error"]["data"]["reason"] == "not_in_flight"


@pytest.mark.asyncio
async def test_a_correction_never_answers_an_approval_card(monkeypatch, tmp_path):
    permission = {
        "tool": "manage_notes", "action": "create",
        "resource": {"kind": "note", "value": "fixture-note"},
        "purpose": "Create the note the owner asked for.",
        "consequence": "No note is created if denied.", "scope": "single",
    }

    def script(c: ModelCall) -> dict[str, Any]:
        return call("request_permission", **permission) if c.index == 1 else text("ok")

    async with RunHarness(monkeypatch, tmp_path, script) as h:
        await h.prompt(_RID, "Summarize into a note")
        await h.wait_for(lambda: any(m.get("type") == "tool_call" and m["tool"].get("status") ==
                                     "pending" for m in h.sent_for(_RID)))
        await _steer(h, "yes, approve it", how="next_step")
        await asyncio.sleep(0.1)
        pending = h.orchestrator._pending_tool_confirmations.get(_RID)
        assert pending is not None and not pending[1].done()  # still waiting on the owner's card


@pytest.mark.asyncio
async def test_a_plain_chat_keeps_its_first_call_api_and_steers_are_audited_by_hash(
        monkeypatch, tmp_path):
    notes = _Notes()
    async with RunHarness(monkeypatch, tmp_path, _notes_then("done"),
                          plugins={"manage_notes": notes}) as h:
        audited: list[tuple[str, dict[str, Any]]] = []
        h.orchestrator._chat_steering._audit = lambda name, data: _record(audited, name, data)
        await h.prompt(_RID, "Summarize this into a note")
        await asyncio.wait_for(notes.entered.wait(), 5)
        await _steer(h, "secret plan B")
        notes.release.set()
        await h.wait_for(lambda: h.completed(_RID))
        assert h.model_calls[0].kind == "first"
        assert [name for name, _ in audited] == ["prompt.steer"]
        assert "secret" not in repr(audited) and audited[0][1]["how"] == "next_step"


async def _record(sink: list[tuple[str, dict[str, Any]]], name: str, data: dict[str, Any]) -> None:
    sink.append((name, data))
