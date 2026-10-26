"""Real provider streaming keeps summaries, answer text and signed calls separate."""

import threading
from types import SimpleNamespace

import pytest
from google.genai import types

from agent_host.adapters.llm.gemini_adapter import GeminiAdapter
from agent_host.gemini_client import GeminiClient, GeminiClientError


TOOLS = [{"name": "files", "parameters": {"type": "object", "properties": {}}}]


def chunk(*parts, finish=None):
    return types.GenerateContentResponse(candidates=[types.Candidate(
        content=types.Content(role="model", parts=list(parts)), finish_reason=finish,
    )])


def client_for(stream):
    client = GeminiClient.__new__(GeminiClient)
    calls = []

    def generate(**kwargs):
        calls.append(kwargs)
        return stream()

    client._client = SimpleNamespace(models=SimpleNamespace(generate_content_stream=generate))
    client.resolve_text_model = lambda model=None: model or "gemini-3-flash-preview"
    client.max_retries = 3
    client.retry_delay = 0
    return client, calls


@pytest.mark.parametrize("continuation", [False, True])
def test_streams_before_completion_and_preserves_signed_content(continuation):
    events = []
    signature = b"fixture-signature"
    parts = [
        types.Part(text="Checking the request.", thought=True),
        types.Part(text="Hello "),
        types.Part(text="world", thought_signature=signature),
    ]

    def stream():
        yield chunk(parts[0])
        assert events == [("thought_summary", "Checking the request.")]
        yield chunk(parts[1])
        assert events[-1] == ("answer", "Hello ")
        yield chunk(parts[2], finish="STOP")

    client, calls = client_for(stream)
    method = client.send_continuation if continuation else client.send_prompt_with_tools
    source = [types.Content(role="user", parts=[types.Part(text="Hello")])] if continuation else "Hello"
    result = method(source, TOOLS, stream_callback=lambda kind, text: events.append((kind, text)))
    assert result["text"] == "Hello world"
    assert result["model_content"].parts == parts
    assert result["function_call"] is None
    config = calls[0]["config"]
    assert config.thinking_config.include_thoughts is True
    assert config.thinking_config.thinking_level is None
    assert config.thinking_config.thinking_budget is None
    assert config.automatic_function_calling.disable is True
    assert config.http_options.retry_options.attempts == 1


def test_signed_function_call_is_not_emitted_as_text():
    part = types.Part(function_call=types.FunctionCall(name="files", args={"action": "info"}),
                      thought_signature=b"fixture-tool-signature")
    client, _ = client_for(lambda: iter([chunk(part, finish="STOP")]))
    events = []
    result = client.send_prompt_with_tools("Inspect", TOOLS,
                                          stream_callback=lambda *event: events.append(event))
    assert events == []
    assert result["function_call"] == {"name": "files", "args": {"action": "info"}}
    assert result["model_content"].parts[0].thought_signature == b"fixture-tool-signature"


@pytest.mark.parametrize("finish", [None, "MAX_TOKENS", "SAFETY"])
def test_incomplete_stream_raises_without_retry(finish):
    client, calls = client_for(lambda: iter([chunk(types.Part(text="Partial answer"), finish=finish)]))
    events = []
    with pytest.raises(GeminiClientError, match="[Ii]ncomplete|[Ii]nterrupted"):
        client.send_prompt_with_tools("Hello", TOOLS,
                                      stream_callback=lambda *event: events.append(event))
    assert len(calls) == 1
    assert events == [("answer", "Partial answer")]


def test_cancel_stops_callbacks_and_closes_iterator():
    cancellation = threading.Event()
    events = []
    closed = []

    def stream():
        try:
            yield chunk(types.Part(text="First"))
            yield chunk(types.Part(text="Late"), finish="STOP")
        finally:
            closed.append(True)

    def receive(kind, text):
        events.append((kind, text))
        cancellation.set()

    client, _ = client_for(stream)
    with pytest.raises(GeminiClientError, match="[Cc]ancel"):
        client.send_prompt_with_tools("Hello", TOOLS, stream_callback=receive,
                                      cancellation=cancellation)
    assert events == [("answer", "First")]
    assert closed == [True]


def test_cancel_before_start_makes_no_provider_call():
    cancellation = threading.Event()
    cancellation.set()
    client, calls = client_for(lambda: iter([]))
    with pytest.raises(GeminiClientError, match="[Cc]ancel"):
        client.send_prompt_with_tools("Hello", TOOLS, stream_callback=lambda *_: None,
                                      cancellation=cancellation)
    assert calls == []


def test_partial_function_arguments_are_refused():
    part = types.Part(function_call=types.FunctionCall(name="files", args={}, will_continue=True))
    client, _ = client_for(lambda: iter([chunk(part, finish="STOP")]))
    with pytest.raises(GeminiClientError, match="[Pp]artial"):
        client.send_prompt_with_tools("Inspect", TOOLS, stream_callback=lambda *_: None)


def test_fallback_parser_excludes_thought_text():
    response = SimpleNamespace(candidates=[SimpleNamespace(content=SimpleNamespace(parts=[
        SimpleNamespace(text="Summary only", thought=True),
        SimpleNamespace(text="Visible answer", thought=False),
    ]))])
    parsed = GeminiClient.__new__(GeminiClient)._parse_response(response)
    assert parsed["text"] == "Visible answer"


def test_adapter_forwards_stream_options_to_real_client():
    client, _ = client_for(lambda: iter([chunk(types.Part(text="Hello"), finish="STOP")]))
    events = []
    result = GeminiAdapter(client).send_prompt_with_tools(
        "Hello", TOOLS, stream_callback=lambda *event: events.append(event),
        cancellation=threading.Event(),
    )
    assert result["text"] == "Hello"
    assert events == [("answer", "Hello")]


def test_parser_does_not_trust_combined_text_when_thought_parts_are_present():
    response = SimpleNamespace(text="Summary onlyVisible answer", candidates=[
        SimpleNamespace(content=types.Content(role="model", parts=[
            types.Part(text="Summary only", thought=True),
            types.Part(text="Visible answer"),
        ])),
    ])
    assert GeminiClient.__new__(GeminiClient)._parse_response(response)["text"] == "Visible answer"


def test_transport_failure_after_first_chunk_does_not_retry():
    def stream():
        yield chunk(types.Part(text="Partial answer"))
        raise OSError("fixture transport failure")

    client, calls = client_for(stream)
    events = []
    with pytest.raises(GeminiClientError, match="Interrupted"):
        client.send_prompt_with_tools("Hello", TOOLS,
                                      stream_callback=lambda *event: events.append(event))
    assert len(calls) == 1
    assert events == [("answer", "Partial answer")]


def test_streaming_keeps_deep_think_effort(monkeypatch):
    monkeypatch.setenv("AI_AGENT_DEEP_THINK_LEVEL_GEMINI3", "medium")
    client, calls = client_for(lambda: iter([chunk(types.Part(text="Hello"), finish="STOP")]))
    client.send_prompt_with_tools("Hello", TOOLS, deep_think=True, stream_callback=lambda *_: None)
    config = calls[0]["config"].thinking_config
    assert config.thinking_level == types.ThinkingLevel.MEDIUM
    assert config.include_thoughts is True


def test_older_model_streams_without_unsupported_thinking_config():
    client, calls = client_for(lambda: iter([chunk(types.Part(text="Hello"), finish="STOP")]))
    client.send_prompt_with_tools("Hello", TOOLS, model="gemini-2.0-flash",
                                  stream_callback=lambda *_: None)
    assert calls[0]["config"].thinking_config is None


def test_nonstreaming_path_remains_valid():
    client, calls = client_for(lambda: pytest.fail("Unexpected streaming request"))
    client._client.models.generate_content = lambda **_: chunk(types.Part(text="Whole answer"),
                                                               finish="STOP")
    assert client.send_prompt_with_tools("Hello", TOOLS)["text"] == "Whole answer"
    assert calls == []
