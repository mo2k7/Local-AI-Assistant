"""M1 (spec §18, §3.4; ADR-0003): ONE UsageLedger with two views, Session 6's aggregates (the
usage meter) and Session 7's per-call journal, fed by the same report and priced by the same
catalog. Failed attempts are recorded as possibly charged, never free, and never shown as $0 on
the meter. Every report names its call, so a repeat is stored once."""

from __future__ import annotations

import asyncio
from decimal import Decimal
from types import SimpleNamespace

import pytest
from google.genai import errors as genai_errors
from google.genai import types

from agent_host.adapters.storage.arch_store import ArchStore
from agent_host.adapters.storage.usage_store import JsonUsageStore
from agent_host.contracts.types.accounting import CallOutcome, Charged, UsageStatus
from agent_host.contracts.types.usage import (
    ModelCallUsage, add_attempt_observer, add_usage_observer, bind_usage_attribution,
    remove_attempt_observer, remove_usage_observer, report_model_attempt, report_model_usage,
    reset_usage_attribution,
)
from agent_host.core.accounting.price_catalog import DEFAULT_CATALOG
from agent_host.core.accounting.usage_journal import UsageJournal
from agent_host.core.services.usage_ledger import UsageLedger

FLASH = "gemini-3-flash-preview"
DAY = "2026-10-27"
TOOLS = [{"name": "files", "parameters": {"type": "object", "properties": {}}}]


class _Clock:
    def wall_ms(self) -> int:
        return 0

    def monotonic_ms(self) -> int:
        return 0


def _ledger(tmp_path):
    ledger = UsageLedger(JsonUsageStore(tmp_path / "usage" / "usage.json"), _Clock(),
                         local_day=lambda _ms: DAY)
    store = ArchStore(tmp_path / "mem", key=b"u" * 32)
    journal = UsageJournal(store, DEFAULT_CATALOG, local_day=lambda _ms: DAY,
                           clock_ms=lambda: 1_000)
    ledger.attach_journal(journal)
    return ledger, store


def _record(ledger, call, session="chat-1", request="req-1"):
    token = bind_usage_attribution(session, request)
    try:
        ledger.record(call)
    finally:
        reset_usage_attribution(token)


def test_one_report_feeds_both_views_at_the_same_price(tmp_path):
    ledger, store = _ledger(tmp_path)
    _record(ledger, ModelCallUsage.from_counters(
        FLASH, 10_000, 500, 100, cached=4_000, call_id="call-1", response_id="resp-1",
        tool_use=300, total=10_900))          # Gemini's total: all four parts
    asyncio.run(ledger.flush())
    meter = ledger.summary("today")["total"]
    [entry] = store.entries(local_day=DAY)
    assert (entry.call_id, entry.session_id, entry.request_id) == ("call-1", "chat-1", "req-1")
    assert entry.status == UsageStatus.ACTUAL and entry.outcome == CallOutcome.COMPLETED
    assert entry.provider_response_id == "resp-1"
    assert entry.quantities.cache_read == 4_000 and entry.quantities.tool_use_input == 300
    assert entry.raw_envelope["tool_use_prompt_token_count"] == 300
    # The meter's dollars and the journal's are the same number from the same catalog.
    assert meter["calls"] == 1 and meter["estimated"] is False
    assert Decimal(str(meter["cost_usd"])) == entry.cost.total.quantize(Decimal("0.000001"))


def test_a_repeat_of_the_same_call_is_stored_once(tmp_path):
    ledger, store = _ledger(tmp_path)
    call = ModelCallUsage.from_counters(FLASH, 1_000, 50, 0, call_id="call-7")
    _record(ledger, call)
    asyncio.run(ledger.flush())
    _record(ledger, call)
    asyncio.run(ledger.flush())
    assert [e.call_id for e in store.entries(local_day=DAY)] == ["call-7"]


def test_a_failed_attempt_is_possibly_charged_and_never_shown_as_free(tmp_path):
    ledger, store = _ledger(tmp_path)
    token = bind_usage_attribution("chat-1", "req-2")
    try:
        ledger.attempt(ModelCallUsage(model=FLASH, call_id="call-9", outcome="failed"))
    finally:
        reset_usage_attribution(token)
    asyncio.run(ledger.flush())
    [entry] = store.entries(local_day=DAY)
    assert entry.outcome == CallOutcome.FAILED and entry.charged == Charged.POSSIBLE
    assert entry.status == UsageStatus.UNKNOWN          # unknown, not $0
    assert ledger.summary("today")["total"]["calls"] == 0   # the meter shows no invented $0


def test_a_late_report_reconciles_an_unknown_attempt(tmp_path):
    ledger, store = _ledger(tmp_path)
    ledger.attempt(ModelCallUsage(model=FLASH, call_id="call-3", outcome="cancelled"))
    _record(ledger, ModelCallUsage.from_counters(FLASH, 2_000, 80, 0, call_id="call-3"))
    asyncio.run(ledger.flush())
    [entry] = store.entries(local_day=DAY)
    assert entry.status == UsageStatus.ACTUAL and entry.quantities.prompt_total == 2_000


def test_attempts_have_their_own_channel(tmp_path):
    usage_seen: list[str] = []
    attempts_seen: list[str] = []
    usage_spy = lambda call: usage_seen.append(call.call_id)       # noqa: E731
    attempt_spy = lambda call: attempts_seen.append(call.call_id)   # noqa: E731
    add_usage_observer(usage_spy)
    add_attempt_observer(attempt_spy)
    try:
        report_model_attempt(ModelCallUsage(model=FLASH, call_id="a-1", outcome="failed"))
        report_model_usage(ModelCallUsage.from_counters(FLASH, 10, 1, 0, call_id="u-1"))
    finally:
        remove_usage_observer(usage_spy)
        remove_attempt_observer(attempt_spy)
    # Existing usage observers (the daily cap, the run board) never see a failed attempt.
    assert usage_seen == ["u-1"] and attempts_seen == ["a-1"]


@pytest.mark.parametrize("bad", [{"outcome": "weird"}, {"tool_use_tokens": -1},
                                 {"call_id": "x" * 129}])
def test_the_new_fields_are_validated(bad):
    with pytest.raises(ValueError):
        ModelCallUsage(model=FLASH, **bad)


# -- the Gemini client reports every call and every failed attempt ------------------------

def _client(models):
    from agent_host.gemini_client import GeminiClient

    client = GeminiClient.__new__(GeminiClient)
    client._client = SimpleNamespace(models=models)
    client.resolve_text_model = lambda model=None: model or FLASH
    client.max_retries = 2
    client.retry_delay = 0
    return client


def _observe():
    calls: list[ModelCallUsage] = []
    attempts: list[ModelCallUsage] = []
    add_usage_observer(calls.append)
    add_attempt_observer(attempts.append)
    return calls, attempts, lambda: (remove_usage_observer(calls.append),
                                     remove_attempt_observer(attempts.append))


def test_a_finished_stream_reports_its_call_id_response_id_and_tool_tokens():
    def stream(**_kw):
        yield types.GenerateContentResponse(
            response_id="resp-42", model_version="gemini-3-flash-preview-001",
            candidates=[types.Candidate(content=types.Content(role="model", parts=[
                types.Part(text="done")]), finish_reason="STOP")],
            usage_metadata=types.GenerateContentResponseUsageMetadata(
                prompt_token_count=900, candidates_token_count=20, thoughts_token_count=5,
                tool_use_prompt_token_count=40, total_token_count=965))

    calls, attempts, stop = _observe()
    try:
        _client(SimpleNamespace(generate_content_stream=stream)).send_prompt_with_tools(
            "hi", TOOLS, stream_callback=lambda *_a: None)
    finally:
        stop()
    [call] = calls
    assert call.call_id and call.response_id == "resp-42"
    assert call.model_version == "gemini-3-flash-preview-001"
    assert (call.tool_use_tokens, call.total_tokens) == (40, 965) and attempts == []


def test_a_stream_that_breaks_after_it_was_sent_is_a_possibly_charged_attempt():
    def stream(**_kw):
        yield types.GenerateContentResponse(candidates=[types.Candidate(
            content=types.Content(role="model", parts=[types.Part(text="par")]))])
        raise ConnectionResetError("peer closed")

    calls, attempts, stop = _observe()
    try:
        with pytest.raises(Exception):
            _client(SimpleNamespace(generate_content_stream=stream)).send_prompt_with_tools(
                "hi", TOOLS, stream_callback=lambda *_a: None)
    finally:
        stop()
    assert calls == [] and [a.outcome for a in attempts] == ["failed"]
    assert attempts[0].call_id


def test_each_failed_try_of_a_plain_call_is_an_attempt():
    def generate(**_kw):
        raise genai_errors.ServerError(503, {"error": {"message": "overloaded"}})

    calls, attempts, stop = _observe()
    try:
        with pytest.raises(Exception):
            _client(SimpleNamespace(generate_content=generate)).send_prompt_with_tools("hi", TOOLS)
    finally:
        stop()
    assert calls == [] and len(attempts) == 3              # max_retries 2: three tries
    assert len({a.call_id for a in attempts}) == 3         # one id per HTTP attempt
