"""Check real SDK option validation without constructing a network client."""

from types import SimpleNamespace

import pytest

from agent_host import gemini_client as module


@pytest.fixture
def captured(monkeypatch):
    calls = []

    def client(**kwargs):
        calls.append(kwargs)
        return SimpleNamespace()

    monkeypatch.setattr(module.genai, "Client", client)
    return calls


def create(vertex):
    return module.GeminiClient(
        api_key="fixture",
        model_name="fixture-model",
        require_no_training=vertex,
        use_vertexai=vertex,
        vertex_project="fixture-project" if vertex else None,
    )


@pytest.mark.parametrize("vertex", [False, True])
@pytest.mark.parametrize(
    "variable",
    [
        "AI_AGENT_GEMINI_HTTP_TIMEOUT_SECONDS",
        "AI_AGENT_MODEL_TIMEOUT_SECONDS",
    ],
)
@pytest.mark.parametrize(
    "seconds,milliseconds",
    [
        ("180", 180000),
        ("0.25", 250),
        ("0.00001", 1),
        ("0.00125", 2),
    ],
)
def test_seconds_are_converted_once_to_sdk_integer_milliseconds(
    captured,
    monkeypatch,
    vertex,
    variable,
    seconds,
    milliseconds,
):
    monkeypatch.setenv(variable, seconds)
    client = create(vertex)
    assert client.http_timeout_seconds == float(seconds)
    assert len(captured) == 1
    assert captured[0]["http_options"].timeout == milliseconds


@pytest.mark.parametrize("vertex", [False, True])
@pytest.mark.parametrize(
    "variable",
    [
        "AI_AGENT_GEMINI_HTTP_TIMEOUT_SECONDS",
        "AI_AGENT_MODEL_TIMEOUT_SECONDS",
    ],
)
@pytest.mark.parametrize("value", ["invalid", "0", "-1", "nan", "inf", "-inf", "1e309", "1e308"])
def test_invalid_explicit_timeout_fails_before_client_creation(
    captured,
    monkeypatch,
    vertex,
    variable,
    value,
):
    monkeypatch.setenv(variable, value)
    with pytest.raises(module.GeminiClientError, match=variable):
        create(vertex)
    assert captured == []


@pytest.mark.parametrize("vertex", [False, True])
def test_unset_timeout_keeps_sdk_default(captured, vertex):
    client = create(vertex)
    assert client.http_timeout_seconds is None
    # Session 6: the options always carry the keep-alive pool; the timeout stays the SDK's.
    assert captured[0]["http_options"].timeout is None
    limits = captured[0]["http_options"].client_args["limits"]
    assert limits.keepalive_expiry == module.GeminiClient.KEEPALIVE_SECONDS


def test_specific_http_timeout_takes_precedence(captured, monkeypatch):
    monkeypatch.setenv("AI_AGENT_GEMINI_HTTP_TIMEOUT_SECONDS", "30")
    monkeypatch.setenv("AI_AGENT_MODEL_TIMEOUT_SECONDS", "180")
    create(False)
    assert captured[0]["http_options"].timeout == 30000


def test_invalid_primary_does_not_silently_use_valid_secondary(captured, monkeypatch):
    monkeypatch.setenv("AI_AGENT_GEMINI_HTTP_TIMEOUT_SECONDS", "invalid")
    monkeypatch.setenv("AI_AGENT_MODEL_TIMEOUT_SECONDS", "180")
    with pytest.raises(module.GeminiClientError, match="AI_AGENT_GEMINI_HTTP_TIMEOUT_SECONDS"):
        create(False)
    assert captured == []
