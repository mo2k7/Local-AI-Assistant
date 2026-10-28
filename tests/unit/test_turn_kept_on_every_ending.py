"""Never lose what the owner typed: every way a prompt can end keeps his message in history.

2026-10-27 (owner decision): a prompt saved its turn only on a normal answer. An error, a
timeout, the spend cap, a rate limit, an invalid key, a malformed reply or a Stop sent an error
and returned, so the chat reopened without the owner's message (chat 221b497b ran 9 steps from
17:30 to 17:49 and kept none). Now a failed turn keeps his message plus a fixed host note
(outcome=failed), and a stopped one keeps the partial answer he saw, or "Stopped before
answering." (outcome=stopped). The model's next context shows a short marker for such a reply,
never the note.
"""

from __future__ import annotations

import json
import threading

import pytest
from anyio import sleep as anyio_sleep

from agent_host import main as main_module
from agent_host.contracts.types.errors import (
    GeminiAPIError,
    GeminiRateLimitError,
    MalformedResponseError,
    SpendLimitReachedError,
)
from agent_host.core.services.runtime_services import RequestTimeoutError
from agent_host.ipc.protocol import IncomingRequest
from tests.unit.test_computer_use_task_approval import (  # shared harness
    _ComputerUseCallingClient,
    _start,
    _stop,
    _wait_until,
    server_harness,  # noqa: F401  (fixture re-export)
)

QUESTION = "What is the invoice total?"
# A context-local request streams its answer as it comes (an ambiguous one is audited first).
STREAMED_QUESTION = "Summarize the invoice for me."
FOLLOW_UP = "Try again, please."


@pytest.fixture
def anyio_backend() -> str:
    return "asyncio"


def _raising(error: BaseException):
    class _Failing(_ComputerUseCallingClient):
        def send_prompt_with_tools(self, **_kwargs: object) -> dict[str, object]:
            raise error

    return _Failing


async def _history(server, client, session_id: str) -> list[dict]:
    await server.handlers["session.history_page"](IncomingRequest(
        id="req-history", method="session.history_page",
        params={"session_id": session_id, "direction": "latest", "limit": 20}), client)
    reply = [m for m in client.sent if m.get("id") == "req-history"][-1]
    return json.loads(reply["result"]["content"])["messages"]


async def _saved(server, client, session_id: str, count: int = 2) -> list[dict]:
    """History once the turn is saved: the save follows the owner's reply, within seconds."""
    rows: list[dict] = []
    for _ in range(200):
        rows = await _history(server, client, session_id)
        if len(rows) >= count:
            break
        await anyio_sleep(0.05)
    return rows


async def _new_chat(server, client) -> str:
    await server.handlers["session.create"](IncomingRequest(
        id="req-session", method="session.create", params={"memory_mode": "on"}), client)
    return json.loads(client.sent[-1]["result"]["content"])["session_id"]


async def _prompt(server, client, session_id: str, request_id: str, text: str) -> None:
    await server.handlers["prompt"](IncomingRequest(
        id=request_id, method="prompt", params={"prompt": text, "session_id": session_id}),
        client)


def _ended(client, request_id: str):
    return lambda: any(m.get("id") == request_id and (
        m.get("type") == "error" or m.get("status") == "complete") for m in client.sent)


@pytest.mark.anyio
@pytest.mark.parametrize("error,note", [
    (RequestTimeoutError("model.generate_content timed out", error_data={}),
     "Couldn't answer: the request timed out."),
    (SpendLimitReachedError(2.0, 2.0), "Couldn't answer: today's spend limit was reached."),
    (GeminiRateLimitError("429 Resource exhausted", status_code=429),
     "Couldn't answer: the model is rate-limited right now."),
    (GeminiAPIError("API key not valid. Please pass a valid API key.", status_code=400),
     "Couldn't answer: the model service returned an error."),
    (MalformedResponseError("no candidates"), "Couldn't answer: the model's reply couldn't be read."),
    (RuntimeError("PRIVATE_EXCEPTION_DETAIL"), "Couldn't answer: something went wrong."),
], ids=["timeout", "spend-cap", "rate-limit", "api-error", "malformed", "exception"])
async def test_a_failed_turn_keeps_the_owners_message_and_a_fixed_note(
    server_harness, monkeypatch, error, note,  # noqa: F811
) -> None:
    monkeypatch.setattr(main_module, "GeminiClient", _raising(error))
    run_task, server, client, _ = await _start(server_harness)
    try:
        session_id = await _new_chat(server, client)
        await _prompt(server, client, session_id, "req-prompt", QUESTION)
        await _wait_until(_ended(client, "req-prompt"), timeout=30, what="the prompt to end")
        assert any(m.get("id") == "req-prompt" and m.get("type") == "error" for m in client.sent)

        rows = await _saved(server, client, session_id)
        assert [(row["role"], row["content"], row.get("outcome")) for row in rows] == [
            ("user", QUESTION, "failed"), ("assistant", note, "failed")]
    finally:
        await _stop(run_task)


class _StreamsThenWaits(_ComputerUseCallingClient):
    """Streams a partial answer (if any), then waits for the owner's Stop."""

    partial = ""
    calls: list[str] = []

    def send_prompt_with_tools(self, **kwargs: object) -> dict[str, object]:
        type(self).calls.append(str(kwargs.get("prompt") or ""))
        if len(type(self).calls) > 1:
            return {"text": "Here it is."}
        if type(self).partial:
            kwargs["stream_callback"]("answer", type(self).partial)
        cancellation = kwargs["cancellation"]
        assert isinstance(cancellation, threading.Event)
        cancellation.wait(10)
        return {"text": "too late"}


@pytest.mark.anyio
@pytest.mark.parametrize("partial", [
    "The invoice total is 1,284.50 so far, and I'm still checking the second page. ",
    "",
], ids=["with-partial", "before-any-answer"])
async def test_a_stopped_turn_keeps_the_owners_message_and_what_he_saw(
    server_harness, monkeypatch, partial,  # noqa: F811
) -> None:
    _StreamsThenWaits.partial, _StreamsThenWaits.calls = partial, []
    monkeypatch.setattr(main_module, "GeminiClient", _StreamsThenWaits)
    run_task, server, client, _ = await _start(server_harness)
    try:
        session_id = await _new_chat(server, client)
        await _prompt(server, client, session_id, "req-prompt", STREAMED_QUESTION)
        if partial:
            await _wait_until(lambda: any(m.get("id") == "req-prompt" and m.get("type") == "stream"
                                          for m in client.sent), timeout=30, what="the partial")
        else:
            await _wait_until(lambda: _StreamsThenWaits.calls, timeout=30, what="the model call")
        await server.handlers["cancel"](IncomingRequest(
            id="req-stop", method="cancel", params={"request_id": "req-prompt"}), client)
        await _wait_until(_ended(client, "req-prompt"), timeout=30, what="the stop")

        shown = "".join(m.get("delta", "") for m in client.sent
                        if m.get("id") == "req-prompt" and m.get("type") == "stream")
        # What reached his screen (the delivery buffer may hold back a trailing fragment).
        assert partial.startswith(shown) and bool(shown) == bool(partial)
        expected = shown.strip() if shown else "Stopped before answering."
        rows = await _saved(server, client, session_id)
        assert [(row["role"], row["content"], row.get("outcome")) for row in rows] == [
            ("user", STREAMED_QUESTION, "stopped"), ("assistant", expected, "stopped")]
    finally:
        await _stop(run_task)


@pytest.mark.anyio
async def test_the_next_answer_sees_a_marker_never_the_note(server_harness, monkeypatch) -> None:  # noqa: F811
    seen: list[str] = []

    class _FailsOnceThenRecords(_ComputerUseCallingClient):
        def send_prompt_with_tools(self, **kwargs: object) -> dict[str, object]:
            seen.append(str(kwargs.get("prompt") or ""))
            if len(seen) == 1:
                raise GeminiAPIError("API key not valid.", status_code=400)
            return {"text": "The invoice total is 1,284.50."}

        def send_continuation(self, **_kwargs: object) -> dict[str, object]:
            return {"text": "The invoice total is 1,284.50."}  # the answer's web audit

    monkeypatch.setattr(main_module, "GeminiClient", _FailsOnceThenRecords)
    run_task, server, client, _ = await _start(server_harness)
    try:
        session_id = await _new_chat(server, client)
        await _prompt(server, client, session_id, "req-1", QUESTION)
        await _wait_until(_ended(client, "req-1"), timeout=30, what="the failed prompt")
        assert len(await _saved(server, client, session_id)) == 2
        await _prompt(server, client, session_id, "req-2", FOLLOW_UP)
        await _wait_until(_ended(client, "req-2"), timeout=30, what="the follow-up")

        context = seen[1]
        assert QUESTION in context
        assert "[This request ended with an error before an answer.]" in context
        assert "Couldn't answer" not in context
        rows = await _saved(server, client, session_id, count=4)
        assert [(row["role"], row["content"]) for row in rows][-2:] == [
            ("user", FOLLOW_UP), ("assistant", "The invoice total is 1,284.50.")]
    finally:
        await _stop(run_task)


@pytest.mark.anyio
async def test_a_turn_that_fails_after_a_tool_step_is_still_kept(
    server_harness, monkeypatch, tmp_path,  # noqa: F811
) -> None:
    # A failure after a real tool step (the owner saw a tool card) still keeps his message.
    invoice = tmp_path / "invoice.txt"
    invoice.write_text("Total: 1,284.50")
    tool_ran: list[bool] = []

    class _ToolThenFails(_ComputerUseCallingClient):
        def send_prompt_with_tools(self, **_kwargs: object) -> dict[str, object]:
            return {"function_call": {"name": "files", "args": {"action": "info",
                                                                 "path": str(invoice)}}}

        def send_continuation(self, **kwargs: object) -> dict[str, object]:
            tool_ran.extend(part.function_response.response.get("ok") is True
                            for content in kwargs.get("contents") or []
                            for part in content.parts or []
                            if part.function_response is not None
                            and part.function_response.name == "files")
            raise GeminiAPIError("API key not valid.", status_code=400)

    monkeypatch.setattr(main_module, "GeminiClient", _ToolThenFails)
    run_task, server, client, _ = await _start(server_harness)
    try:
        session_id = await _new_chat(server, client)
        await _prompt(server, client, session_id, "req-prompt", QUESTION)
        await _wait_until(_ended(client, "req-prompt"), timeout=30, what="the prompt to end")

        assert tool_ran == [True]
        rows = await _saved(server, client, session_id)
        assert [(row["role"], row["content"], row.get("outcome")) for row in rows] == [
            ("user", QUESTION, "failed"),
            ("assistant", "Couldn't answer: the model service returned an error.", "failed")]
    finally:
        await _stop(run_task)
