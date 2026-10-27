"""The live usage meter end to end (Session 6): provider stream → ledger → app.

A real provider stream (SDK types) reports its running counts while it streams; a real
backend (server, orchestrator, ledger) attributes a prompt's model calls to its chat,
broadcasts ``usage.changed`` and answers ``usage.summary`` / ``usage.chat`` with exact values
from the price table.
"""
from __future__ import annotations

import asyncio
import json
from pathlib import Path

import pytest
from google.genai import types

from agent_host.contracts.types.usage import (
    ModelCallUsage,
    add_usage_observer,
    add_usage_progress_observer,
    remove_usage_observer,
    remove_usage_progress_observer,
    report_model_usage,
    report_model_usage_progress,
)
from tests.unit.test_gemini_streaming import TOOLS, client_for
from tests.unit.test_ipc_regression_flows import (
    _create_session_via_socket,
    _running_server,
    _send_request,
)


def _chunk(text: str, *, prompt: int, out: int, cached: int, finish=None):
    return types.GenerateContentResponse(
        candidates=[types.Candidate(content=types.Content(role="model", parts=[types.Part(text=text)]),
                                    finish_reason=finish)],
        usage_metadata=types.GenerateContentResponseUsageMetadata(
            prompt_token_count=prompt, candidates_token_count=out, cached_content_token_count=cached),
    )


def test_a_streaming_reply_reports_its_running_counts_then_one_final_count():
    progress: list[tuple[int | None, int | None, int | None]] = []
    final: list[ModelCallUsage] = []

    def on_progress(call: ModelCallUsage) -> None:
        progress.append((call.prompt_tokens, call.candidates_tokens, call.cached_tokens))

    def stream():
        yield _chunk("One ", prompt=900, out=3, cached=512)
        assert progress == [(900, 3, 512)], "counts move while the reply streams"
        yield _chunk("two ", prompt=900, out=7, cached=512)
        yield _chunk("three.", prompt=900, out=12, cached=512, finish="STOP")

    add_usage_progress_observer(on_progress)
    add_usage_observer(final.append)
    try:
        client, _ = client_for(stream)
        result = client.send_prompt_with_tools("Count", TOOLS, stream_callback=lambda *_: None)
    finally:
        remove_usage_progress_observer(on_progress)
        remove_usage_observer(final.append)
    assert result["text"] == "One two three."
    assert progress == [(900, 3, 512), (900, 7, 512), (900, 12, 512)]
    assert [(c.prompt_tokens, c.candidates_tokens, c.cached_tokens) for c in final] == [(900, 12, 512)]


@pytest.mark.anyio
async def test_a_chats_usage_streams_live_and_totals_are_exact(monkeypatch, tmp_path: Path):
    """Two model calls in one prompt (a tool step, then the answer), each streaming."""

    class _CountingModel:
        def __init__(self, **_kwargs: object) -> None:
            pass

        def _answer(self, prompt: int, out: int, cached: int, text: str) -> dict[str, object]:
            model = "gemini-3-flash-preview"
            report_model_usage_progress(ModelCallUsage.from_counters(model, prompt, out // 2, 0,
                                                                     cached=cached))
            report_model_usage(ModelCallUsage.from_counters(model, prompt, out, 0, cached=cached))
            return {"text": text}

        def send_prompt_with_tools(self, **kwargs: object) -> dict[str, object]:
            return self._answer(400_000, 20_000, 100_000, "Here you go.")

        def send_continuation(self, **kwargs: object) -> dict[str, object]:
            return {"text": "Done."}

    async with _running_server(monkeypatch, tmp_path, _CountingModel) as (reader, writer, _):
        session_id = await _create_session_via_socket(reader, writer)
        await _send_request(writer, {
            "jsonrpc": "2.0", "id": "req-usage-1", "method": "prompt",
            "params": {"prompt": "Plan my week", "model": "gemini-3-flash-preview",
                       "session_id": session_id},
        })
        changes: list[dict] = []
        result_seen = False
        async with asyncio.timeout(10):
            while not result_seen or not any(c["request"]["calls"] == 1 for c in changes):
                message = json.loads((await reader.readline()).decode("utf-8"))
                system = message.get("system") or {}
                if system.get("domain") == "usage" and system.get("action") == "changed":
                    changes.append(system["payload"])
                if message.get("id") == "req-usage-1" and message.get("type") == "result":
                    result_seen = True
                    usage = message["result"]["usage"]
                    assert (usage["tokens_in"], usage["tokens_out"], usage["tokens_cached"]) \
                        == (400_000, 20_000, 100_000)
        final = next(c for c in changes if c["request"]["calls"] == 1)
        assert final["session_id"] == session_id and final["request_id"] == "req-usage-1"
        # 300k fresh × $0.50 + 100k cached × $0.05 + 20k out × $3.00 per million
        expected = 0.15 + 0.005 + 0.06
        assert final["request"]["cost_usd"] == pytest.approx(expected)
        assert final["chat"]["cost_usd"] == pytest.approx(expected)

        async def rpc(ident: str, method: str, params: dict) -> dict:
            await _send_request(writer, {"jsonrpc": "2.0", "id": ident, "method": method,
                                         "params": params})
            async with asyncio.timeout(5):
                while True:
                    message = json.loads((await reader.readline()).decode("utf-8"))
                    if message.get("id") == ident:
                        assert message["type"] == "result", message
                        return json.loads(message["result"]["content"])

        summary = await rpc("req-summary", "usage.summary", {"period": "today"})
        assert summary["total"]["tokens_cached"] == 100_000
        assert summary["total"]["cost_usd"] == pytest.approx(expected)
        assert summary["by_chat"][0]["session_id"] == session_id
        assert summary["by_model"][0]["model"] == "gemini-3-flash-preview"
        chat = await rpc("req-chat", "usage.chat", {"session_id": session_id})
        assert chat["total"]["calls"] == 1
        month = await rpc("req-month", "usage.summary", {"period": "month"})
        assert month["total"] == summary["total"]
