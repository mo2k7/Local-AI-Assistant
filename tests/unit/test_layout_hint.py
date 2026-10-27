"""Session 3: the cheap model hint names a layout intent, or nothing."""

import asyncio
from types import SimpleNamespace

import pytest
from google.genai import types

from agent_host.adapters.llm.layout_hint import GeminiLayoutHint
from agent_host.contracts.types.workspace_layout import LayoutIntent
from agent_host.gemini_client import GeminiClient


class FakeClient:
    def __init__(self, reply=None, error=None, delay=0.0):
        self.reply, self.error, self.delay, self.calls = reply, error, delay, []

    async def classify_text(self, **kwargs):
        self.calls.append(kwargs)
        if self.delay:
            await asyncio.sleep(self.delay)
        if self.error:
            raise self.error
        return self.reply


@pytest.mark.asyncio
async def test_hint_returns_the_intent():
    client = FakeClient("research")
    assert await GeminiLayoutHint(client).hint("Find me flights") is LayoutIntent.RESEARCH
    call = client.calls[0]
    assert call["model"] == "gemini-2.5-flash-lite"
    assert call["choices"] == ["code", "research", "document", "data", "computer", "chat"]
    assert call["text"] == "Find me flights"


@pytest.mark.asyncio
async def test_hint_truncates_long_tasks():
    client = FakeClient("chat")
    await GeminiLayoutHint(client).hint("x" * 5_000)
    assert len(client.calls[0]["text"]) == 2_000


@pytest.mark.asyncio
async def test_hint_rejects_non_enum_reply():
    assert await GeminiLayoutHint(FakeClient("<b>code</b>")).hint("t") is None
    assert await GeminiLayoutHint(FakeClient(None)).hint("t") is None


@pytest.mark.asyncio
async def test_hint_errors_and_timeouts_are_none():
    assert await GeminiLayoutHint(FakeClient(error=RuntimeError("x"))).hint("t") is None
    slow = GeminiLayoutHint(FakeClient("code", delay=1.0), timeout_s=0.05)
    assert await slow.hint("t") is None


@pytest.mark.asyncio
async def test_client_classify_text_constrains_the_reply():
    seen = {}

    async def generate(**kwargs):
        seen.update(kwargs)
        return SimpleNamespace(text=" code\n")

    client = GeminiClient.__new__(GeminiClient)
    client._client = SimpleNamespace(aio=SimpleNamespace(
        models=SimpleNamespace(generate_content=generate)))
    client.max_retries, client.retry_delay = 0, 0
    client._report_usage = lambda *args: None
    reply = await client.classify_text(model="gemini-2.5-flash-lite", instruction="Label it.",
                                       text="fix the build", choices=["code", "chat"])
    assert reply == "code"
    config: types.GenerateContentConfig = seen["config"]
    assert config.response_mime_type == "text/x.enum"
    assert config.system_instruction == "Label it."
    assert seen["contents"] == ["fix the build"]
