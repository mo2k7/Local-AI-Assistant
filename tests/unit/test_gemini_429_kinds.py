"""Google's 429 RESOURCE_EXHAUSTED, classified by its body (owner-reported 2026-10-27: "Backend
error (-32000): Rate limit: Streaming request failed; retry explicitly." was really the AI Studio
project's monthly spending cap). A spending cap or an exhausted daily quota is not a brief rate
limit: never retried, worded plainly and apart from the app's own daily cap, and background
embedding and recall pause quietly for a few minutes. A per-minute limit still backs off."""

from __future__ import annotations

import ast
import asyncio
from pathlib import Path
from types import SimpleNamespace

import pytest
from google.genai import errors as genai_errors
from google.genai import types

from agent_host.contracts.types import provider_limits
from agent_host.contracts.types.errors import (
    PROVIDER_SPEND_CAP_MESSAGE, GeminiQuotaExhaustedError, GeminiRateLimitError,
    GeminiSpendCapError,
)
from agent_host.gemini_client import GeminiClient, classify_429

ROOT = Path(__file__).resolve().parents[2]

SPEND_CAP = {"error": {"code": 429, "status": "RESOURCE_EXHAUSTED", "message": (
    "Your project has exceeded its monthly spending cap. Please go to AI Studio at "
    "https://ai.studio/spend to manage your project spend cap.")}}


def _quota(quota_id: str, delay: str = "21s") -> dict:
    return {"error": {"code": 429, "status": "RESOURCE_EXHAUSTED", "message": (
        "You exceeded your current quota, please check your plan and billing details. For more "
        "information on this error, head to: https://ai.google.dev/gemini-api/docs/rate-limits."),
        "details": [
            {"@type": "type.googleapis.com/google.rpc.QuotaFailure", "violations": [{
                "quotaMetric": "generativelanguage.googleapis.com/generate_content_requests",
                "quotaId": quota_id}]},
            {"@type": "type.googleapis.com/google.rpc.RetryInfo", "retryDelay": delay}]}}


PER_MINUTE = _quota("GenerateRequestsPerMinutePerProjectPerModel", "2s")
PER_DAY = _quota("GenerateRequestsPerDayPerProjectPerModel-FreeTier")


@pytest.fixture(autouse=True)
def _no_pause():
    provider_limits.clear_provider_pause()
    yield
    provider_limits.clear_provider_pause()


def _error(body: dict) -> genai_errors.APIError:
    return genai_errors.APIError(429, body)


def test_the_body_says_which_429_it_is():
    assert classify_429(_error(SPEND_CAP)) == "spend_cap"
    assert classify_429(_error(PER_DAY)) == "quota"
    assert classify_429(_error(PER_MINUTE)) == "rate_limit"     # billing words, yet per-minute
    assert classify_429(_error({"error": {"code": 429, "message": "Resource exhausted."}})) \
        == "rate_limit"


def _client(**models) -> GeminiClient:
    client = GeminiClient.__new__(GeminiClient)
    client._client = SimpleNamespace(models=SimpleNamespace(**models),
                                     aio=SimpleNamespace(models=SimpleNamespace(**models)))
    client.max_retries = 2
    client.retry_delay = 0.01
    client._interruptible_sleep = lambda seconds: None
    return client


def _raising(body: dict, calls: list):
    def call(**kwargs):
        calls.append(kwargs)
        raise _error(body)
    return call


def test_the_spending_cap_is_never_retried_and_pauses_background_calls():
    calls: list = []
    client = _client(generate_content=_raising(SPEND_CAP, calls))
    with pytest.raises(GeminiSpendCapError) as raised:
        client._execute_with_retry(model_name="gemini-pro-latest", contents="hi",
                                   config=types.GenerateContentConfig())
    assert len(calls) == 1 and str(raised.value) == PROVIDER_SPEND_CAP_MESSAGE
    assert not isinstance(raised.value, GeminiRateLimitError)
    assert provider_limits.provider_paused()


def test_an_exhausted_daily_quota_is_never_retried():
    calls: list = []
    client = _client(generate_content=_raising(PER_DAY, calls))
    with pytest.raises(GeminiQuotaExhaustedError):
        client._execute_with_retry(model_name="m", contents="hi",
                                   config=types.GenerateContentConfig())
    assert len(calls) == 1 and provider_limits.provider_paused()


def test_a_per_minute_limit_still_backs_off_boundedly_with_googles_delay():
    calls: list = []
    slept: list = []
    client = _client(generate_content=_raising(PER_MINUTE, calls))
    client._interruptible_sleep = slept.append
    with pytest.raises(GeminiRateLimitError) as raised:
        client._execute_with_retry(model_name="m", contents="hi",
                                   config=types.GenerateContentConfig())
    assert len(calls) == 3 and slept and all(2.0 <= s <= 30.0 for s in slept)
    assert "rate-limiting" in str(raised.value) and not provider_limits.provider_paused()


def test_the_stream_and_async_paths_classify_the_same_way():
    calls: list = []
    stream = _client(generate_content_stream=_raising(SPEND_CAP, calls))
    with pytest.raises(GeminiSpendCapError):
        stream._execute_stream(model_name="m", contents="hi",
                               config=types.GenerateContentConfig(),
                               stream_callback=lambda kind, delta: None, cancellation=None)

    async def refuse(**kwargs):
        calls.append(kwargs)
        raise _error(PER_DAY)

    aio = _client(generate_content=refuse)
    with pytest.raises(GeminiQuotaExhaustedError):
        asyncio.run(aio._aio_generate_with_retry(model_name="m", contents=["hi"],
                                                 config=types.GenerateContentConfig(),
                                                 label="t"))
    assert len(calls) == 2                                      # one each, no retries


def test_the_orchestrator_answers_a_provider_stop_before_the_rate_limit_path():
    tree = ast.parse((ROOT / "agent_host/core/orchestrator.py").read_text())
    func = next(node for node in ast.walk(tree)
                if isinstance(node, ast.AsyncFunctionDef) and node.name == "process_prompt")
    handlers = [h for node in ast.walk(func) if isinstance(node, ast.Try) for h in node.handlers]

    def names(handler) -> list[str]:
        kinds = handler.type.elts if isinstance(handler.type, ast.Tuple) else [handler.type]
        return [k.id for k in kinds if isinstance(k, ast.Name)]

    flat = [(i, name) for i, h in enumerate(handlers) for name in names(h)]
    stop = next(i for i, name in flat if name == "GeminiSpendCapError")
    rate = next(i for i, name in flat if name == "GeminiRateLimitError")
    assert stop < rate
    assert "provider_stop_error_data" in ast.unparse(handlers[stop])
    assert any(name == "GeminiQuotaExhaustedError" for i, name in flat if i == stop)
