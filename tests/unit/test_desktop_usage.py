import asyncio
from concurrent.futures import ThreadPoolExecutor

import pytest


def test_usage_preserves_unknowns_and_freezes_thread_safe_totals():
    from agent_host.contracts.types.usage import ModelCallUsage
    from agent_host.core.services.usage_meter import UsageMeter
    now = [1000]
    meter = UsageMeter(key='r', mode='direct', deep_think=True, monotonic_ms=lambda: now[0])
    with ThreadPoolExecutor(max_workers=4) as pool:
        list(pool.map(lambda _: meter.record(ModelCallUsage('gemini-test', 2, None, 1)), range(100)))
    now[0] = 1500
    wire = meter.freeze().to_wire()
    assert wire['tokens_in'] == 200 and wire['tokens_thinking'] == 100
    assert 'tokens_out' not in wire and 'steps_run' not in wire
    assert wire['model_calls'] == wire['calls_reported'] == 100
    assert wire['duration_ms'] == 500
    meter.record(ModelCallUsage('late', 500))
    now[0] = 2000
    assert meter.freeze().to_wire() == wire


@pytest.mark.asyncio
async def test_usage_context_crosses_to_thread_and_resets():
    from agent_host.contracts.types.usage import ModelCallUsage, bind_usage_sink, report_model_usage, reset_usage_sink
    from agent_host.core.services.usage_meter import UsageMeter
    meter = UsageMeter(key='r', mode='plan', deep_think=False)
    token = bind_usage_sink(meter)
    try:
        await asyncio.to_thread(report_model_usage, ModelCallUsage.from_counters('test', True, -1, 0))
    finally:
        reset_usage_sink(token)
    report_model_usage(ModelCallUsage('outside', 100))
    wire = meter.snapshot().to_wire()
    assert wire['model_calls'] == wire['calls_reported'] == 1
    assert wire['tokens_thinking'] == 0 and 'tokens_in' not in wire


def test_result_usage_is_additive():
    from agent_host.contracts.types.ipc_messages import ResultMessage
    assert ResultMessage.create('r', 'ok', usage={'model_calls': 0}).result['usage'] == {'model_calls': 0}


def test_completed_provider_stream_reports_once_and_includes_thoughts():
    from google.genai import types
    from agent_host.contracts.types.usage import bind_usage_sink, reset_usage_sink
    from agent_host.core.services.usage_meter import UsageMeter
    from tests.unit.test_gemini_streaming import TOOLS, client_for, chunk
    last = chunk(types.Part(text='answer'), finish='STOP')
    last.usage_metadata = types.GenerateContentResponseUsageMetadata(
        prompt_token_count=12, candidates_token_count=3, thoughts_token_count=7)
    client, _ = client_for(lambda: iter([last]))
    meter = UsageMeter(key='r', mode='direct', deep_think=True)
    token = bind_usage_sink(meter)
    try:
        client.send_prompt_with_tools('hello', TOOLS, stream_callback=lambda *_: None)
    finally:
        reset_usage_sink(token)
    wire = meter.freeze().to_wire()
    assert wire['model_calls'] == 1 and wire['tokens_thinking'] == 7
