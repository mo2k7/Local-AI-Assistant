"""M9 (spec §18.10; Session 3's spend rules): with an owner-set daily limit, every model call
reserves its expected cost before it starts, so calls running at once can't jointly push the
day past the limit. Without a limit nothing is reserved (no cap by default). Every exit path
releases. The real SpendLedger (Session 3) and GeminiClient call paths; only HTTP is faked."""

from __future__ import annotations

import threading
from decimal import Decimal
from types import SimpleNamespace

import pytest
from google.genai import types

from agent_host.adapters.storage.spend_store import JsonSpendStore
from agent_host.contracts.types.errors import SpendLimitReachedError
from agent_host.contracts.types.usage import install_model_call_reserver
from agent_host.core.mission.spend import SpendLedger

FLASH = "gemini-3-flash-preview"
TOOLS = [{"name": "files", "parameters": {"type": "object", "properties": {}}}]


class _Clock:
    def wall_ms(self) -> int:
        return 1_800_000_000_000

    def monotonic_ms(self) -> int:
        return 0


@pytest.fixture
def spend(tmp_path):
    from agent_host.composition import build_call_reserver

    ledger = SpendLedger(JsonSpendStore(tmp_path / "spend.json"), _Clock())
    reserver, book = build_call_reserver(ledger)
    install_model_call_reserver(reserver)
    try:
        yield ledger, book
    finally:
        install_model_call_reserver(None)


def _client(stream):
    from agent_host.gemini_client import GeminiClient

    client = GeminiClient.__new__(GeminiClient)
    client._client = SimpleNamespace(models=SimpleNamespace(generate_content_stream=stream))
    client.resolve_text_model = lambda model=None: model or FLASH
    client.max_retries = 0
    client.retry_delay = 0
    return client


def _answer(**_kw):
    yield types.GenerateContentResponse(candidates=[types.Candidate(
        content=types.Content(role="model", parts=[types.Part(text="ok")]),
        finish_reason="STOP")])


BIG = "x" * 40_000          # ~10k input tokens: a few tenths of a cent on Flash


def test_two_calls_at_once_cannot_jointly_pass_the_limit(spend):
    ledger, book = spend
    from agent_host.composition import expected_call_cost

    one = expected_call_cost(FLASH, BIG, None)
    ledger.set_limit(float(one * Decimal("1.5")))       # room for one call, not two
    inside, release = threading.Event(), threading.Event()
    sent: list[str] = []

    def slow(**_kw):
        sent.append("first")
        inside.set()
        release.wait(5)
        yield from _answer()

    worker = threading.Thread(target=lambda: _client(slow).send_prompt_with_tools(
        BIG, TOOLS, stream_callback=lambda *_a: None))
    worker.start()
    assert inside.wait(5)
    assert book.status().open_reservations == 1
    second_sent: list[str] = []

    def never(**_kw):
        second_sent.append("second")
        yield from _answer()

    with pytest.raises(SpendLimitReachedError):           # the cap's refusal, unchanged
        _client(never).send_prompt_with_tools(BIG, TOOLS, stream_callback=lambda *_a: None)
    assert second_sent == []                              # refused before any request
    release.set()
    worker.join(5)
    assert sent == ["first"] and book.status().open_reservations == 0   # released on finish


def test_without_a_limit_nothing_is_reserved(spend):
    ledger, book = spend
    assert ledger.status().limit_usd is None
    result = _client(_answer).send_prompt_with_tools(BIG, TOOLS,
                                                     stream_callback=lambda *_a: None)
    assert result["text"] == "ok" and book.status().open_reservations == 0


def test_a_call_that_fails_releases_its_reservation(spend):
    ledger, book = spend
    ledger.set_limit(1.0)

    def broken(**_kw):
        yield types.GenerateContentResponse(candidates=[types.Candidate(
            content=types.Content(role="model", parts=[types.Part(text="par")]))])
        raise ConnectionResetError("gone")

    with pytest.raises(Exception):
        _client(broken).send_prompt_with_tools(BIG, TOOLS, stream_callback=lambda *_a: None)
    assert book.status().open_reservations == 0


def test_the_expected_cost_grows_with_the_request_and_uses_the_catalog():
    from agent_host.composition import expected_call_cost

    small = expected_call_cost(FLASH, "hi", None)
    large = expected_call_cost(FLASH, BIG, None)
    assert Decimal(0) < small < large
    capped = expected_call_cost(FLASH, BIG, types.GenerateContentConfig(max_output_tokens=64))
    assert capped < large                                 # a small output limit costs less
