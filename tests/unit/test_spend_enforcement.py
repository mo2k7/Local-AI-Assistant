"""Session 3: the daily cap refuses new prompts and stops model calls before they start."""

import ast
import asyncio
import json
from pathlib import Path
from types import SimpleNamespace

import pytest
from google.genai import types

from agent_host.adapters.llm.gemini_adapter import GeminiAdapter
from agent_host.contracts.types.errors import SpendLimitReachedError
from agent_host.contracts.types.ipc_errors import ERROR_REASONS, REASON_CODES
from agent_host.contracts.types.mission import SpendCheck, SpendStatus
from agent_host.contracts.types.usage import install_model_call_guard
from agent_host.core.mission.spend import spend_limit_error_data
from agent_host.gemini_client import GeminiClient
from tests.unit.test_cu_live_ipc import Model, make

ROOT = Path(__file__).resolve().parents[2]


class Gate:
    def __init__(self, allowed: bool) -> None:
        self.allowed = allowed

    def check(self) -> SpendCheck:
        status = SpendStatus("2026-10-26", 2.5, 2.0, not self.allowed, False, False)
        return SpendCheck(self.allowed, status)


def _blocked() -> None:
    raise SpendLimitReachedError(2.5, 2.0)


@pytest.fixture
def guard_blocks():
    install_model_call_guard(_blocked)
    yield
    install_model_call_guard(None)


def test_reason_is_registered_as_a_refusal():
    assert "spend_limit_reached" in ERROR_REASONS
    assert REASON_CODES["spend_limit_reached"] == -32600


def test_error_data_names_reason_and_amounts():
    data = spend_limit_error_data(SpendLimitReachedError(2.5, 2.0))
    assert data == {"reason": "spend_limit_reached", "spent_usd": 2.5, "limit_usd": 2.0}


@pytest.mark.asyncio
async def test_prompt_refused_with_reason_when_over_limit():
    infra, _, _, client = make(Model([]))
    infra._spend_gate = Gate(allowed=False)
    infra._runtime = SimpleNamespace(extract_correlation_id=lambda request: "corr-1")
    request = SimpleNamespace(id="req-1", method="prompt",
                              params={"prompt": "hello", "session_id": "s1"})
    await infra.handle_prompt(request, client)
    error, = client.errors()
    assert error["error"]["data"] == {"reason": "spend_limit_reached", "spent_usd": 2.5,
                                      "limit_usd": 2.0}
    assert "spend limit" in error["error"]["message"]
    assert not infra._prompt_admissions and not infra._active_prompt_tasks


def _client(**models) -> GeminiClient:
    client = GeminiClient.__new__(GeminiClient)
    client._client = SimpleNamespace(models=SimpleNamespace(**models),
                                     aio=SimpleNamespace(models=SimpleNamespace(**models)))
    client.max_retries = 0
    client.retry_delay = 0
    return client


def test_sync_path_checks_guard_before_sdk_call(guard_blocks):
    called = []
    client = _client(generate_content=lambda **kw: called.append(kw))
    with pytest.raises(SpendLimitReachedError):
        client._execute_with_retry(model_name="gemini-2.5-flash", contents="hi",
                                   config=types.GenerateContentConfig())
    assert called == []


def test_stream_path_checks_guard_before_sdk_call(guard_blocks):
    called = []
    client = _client(generate_content_stream=lambda **kw: called.append(kw))
    with pytest.raises(SpendLimitReachedError):
        client._execute_stream(model_name="gemini-2.5-flash", contents="hi",
                               config=types.GenerateContentConfig(),
                               stream_callback=lambda kind, delta: None, cancellation=None)
    assert called == []


def test_aio_path_checks_guard_before_sdk_call(guard_blocks):
    called = []

    async def generate(**kw):
        called.append(kw)

    client = _client(generate_content=generate)
    with pytest.raises(SpendLimitReachedError):
        asyncio.run(client._aio_generate_with_retry(
            model_name="gemini-2.5-flash", contents=[], config=types.GenerateContentConfig(),
            label="test"))
    assert called == []


def test_guard_unset_is_noop():
    called = []
    client = _client(generate_content=lambda **kw: called.append(kw) or SimpleNamespace())
    client._report_usage = lambda *a: None
    client._parse_response = lambda response: {"text": "ok"}
    client._execute_with_retry(model_name="gemini-2.5-flash", contents="hi",
                               config=types.GenerateContentConfig())
    assert len(called) == 1


def test_gemini_adapter_passes_spend_error_through():
    inner = SimpleNamespace(send_prompt_with_tools=lambda *a, **kw: _blocked())
    with pytest.raises(SpendLimitReachedError):
        GeminiAdapter(inner).send_prompt_with_tools(prompt="hi", tools=[])


def test_orchestrator_maps_spend_error_before_api_errors():
    """process_prompt answers SpendLimitReachedError with the spend reason (no harness runs
    process_prompt end to end, so the handler's shape and order are checked here)."""
    tree = ast.parse((ROOT / "agent_host/core/orchestrator.py").read_text())
    func = next(node for node in ast.walk(tree)
                if isinstance(node, ast.AsyncFunctionDef) and node.name == "process_prompt")
    handlers = [h for node in ast.walk(func) if isinstance(node, ast.Try)
                for h in node.handlers if isinstance(h.type, ast.Name)]
    names = [h.type.id for h in handlers]
    assert "SpendLimitReachedError" in names
    assert names.index("SpendLimitReachedError") < names.index("GeminiAPIError")
    spend = handlers[names.index("SpendLimitReachedError")]
    assert "spend_limit_error_data" in ast.unparse(spend)


def test_doc_example_matches_the_prompt_refusal():
    from agent_host.contracts.types.ipc_errors import reason_error
    from tests.unit.test_redesign_protocol_doc import doc_examples

    example = doc_examples()["error.spend_limit_reached.prompt"]
    built = reason_error("req-2", "spend_limit_reached",
                         "Today's spend limit ($2.00) is reached. Raise it to continue.",
                         extra={"spent_usd": 2.5, "limit_usd": 2.0})
    assert example == json.loads(built.to_json())
    assert str(SpendLimitReachedError(2.5, 2.0)) == example["error"]["message"]


@pytest.mark.asyncio
async def test_run_prompts_pass_the_prompt_gate_and_wait_on_the_run_gate():
    """A run's own prompt is not refused here: the run manager's spend gate parks the run
    in needs_you ("Daily limit reached") instead of failing it."""
    infra, _, _, client = make(Model([]))
    infra._spend_gate = Gate(allowed=False)
    infra._runtime = SimpleNamespace(extract_correlation_id=lambda request: "corr-1")
    client.run_admitted = True
    request = SimpleNamespace(id="req-run", method="prompt",
                              params={"prompt": "hello", "session_id": "s1"})
    try:
        await infra.handle_prompt(request, client)
    except Exception:
        pass   # the bare harness can't run a prompt; only the spend refusal matters here
    assert not any(e.get("error", {}).get("data", {}).get("reason") == "spend_limit_reached"
                   for e in client.errors())
