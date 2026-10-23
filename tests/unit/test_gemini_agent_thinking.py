"""Task A1: the computer-use step's thinking follows the deep-think toggle.

Off (the default) means a small, fast thinking budget so each step is quick; on reuses the
chat path's high-thinking config. The model is never changed, only how long it thinks.
Nothing here calls Gemini: a bare client captures the request config.
"""

import asyncio
from types import SimpleNamespace
from typing import Any

import pytest
from google.genai import types

from agent_host.gemini_client import GeminiClient

GEMINI3 = "gemini-3.8-flash"
GEMINI25 = "gemini-2.5-flash"
OLDER = "gemini-2.0-flash"


@pytest.fixture(autouse=True)
def _clean_env(monkeypatch: pytest.MonkeyPatch) -> None:
    for name in (
        "AI_AGENT_CU_THINKING_LEVEL",
        "AI_AGENT_CU_THINKING_BUDGET",
        "AI_AGENT_DEEP_THINK_LEVEL_GEMINI3",
        "AI_AGENT_DEEP_THINK_BUDGET_GEMINI25",
    ):
        monkeypatch.delenv(name, raising=False)


def _bare_client(captured: list[dict[str, Any]]) -> GeminiClient:
    client = GeminiClient.__new__(GeminiClient)
    client.model_name = "gemini-default-should-not-be-used"
    client.max_retries = 0
    client.retry_delay = 0.0

    async def generate_content(*, model: str, contents: list, config: Any) -> Any:
        captured.append({"model": model, "config": config})
        return SimpleNamespace(text="ok")

    client._client = SimpleNamespace(
        aio=SimpleNamespace(models=SimpleNamespace(generate_content=generate_content))
    )
    return client


def _thinking_for(model: str, **kwargs: Any) -> tuple[str, types.ThinkingConfig | None]:
    captured: list[dict[str, Any]] = []
    client = _bare_client(captured)
    asyncio.run(
        client.agent_step_generate(
            [{"role": "user", "parts": [{"text": "x"}]}],
            tools=[],
            system_instruction="sys",
            model=model,
            **kwargs,
        )
    )
    return captured[0]["model"], captured[0]["config"].thinking_config


def test_agent_thinking_low_when_off_gemini3() -> None:
    sent_model, thinking = _thinking_for(GEMINI3, deep_think=False)
    assert sent_model == GEMINI3  # the owner's model is never swapped for speed
    assert thinking is not None
    assert thinking.thinking_level == types.ThinkingLevel.LOW
    assert thinking.thinking_budget is None
    assert thinking.include_thoughts is False


def test_agent_thinking_defaults_to_off() -> None:
    _, thinking = _thinking_for(GEMINI3)
    assert thinking is not None and thinking.thinking_level == types.ThinkingLevel.LOW


def test_agent_thinking_off_level_follows_env(monkeypatch: pytest.MonkeyPatch) -> None:
    monkeypatch.setenv("AI_AGENT_CU_THINKING_LEVEL", "minimal")
    _, thinking = _thinking_for(GEMINI3, deep_think=False)
    assert thinking is not None and thinking.thinking_level == types.ThinkingLevel.MINIMAL


def test_agent_thinking_off_unknown_level_stays_fast(monkeypatch: pytest.MonkeyPatch) -> None:
    # The chat path maps an unknown name to HIGH; a typo here must not make steps slow.
    monkeypatch.setenv("AI_AGENT_CU_THINKING_LEVEL", "turbo")
    _, thinking = _thinking_for(GEMINI3, deep_think=False)
    assert thinking is not None and thinking.thinking_level == types.ThinkingLevel.LOW


def test_agent_thinking_high_when_on() -> None:
    client = _bare_client([])
    expected = client._build_thinking_config(model_name=GEMINI3, deep_think=True)
    _, thinking = _thinking_for(GEMINI3, deep_think=True)
    assert expected is not None
    assert thinking == expected
    assert thinking.thinking_level == types.ThinkingLevel.HIGH


def test_agent_thinking_on_gemini25_reuses_the_deep_think_budget() -> None:
    client = _bare_client([])
    expected = client._build_thinking_config(model_name=GEMINI25, deep_think=True)
    _, thinking = _thinking_for(GEMINI25, deep_think=True)
    assert thinking == expected
    assert thinking is not None and thinking.thinking_budget == 12288


def test_agent_thinking_small_budget_when_off_gemini25() -> None:
    _, thinking = _thinking_for(GEMINI25, deep_think=False)
    assert thinking is not None
    assert thinking.thinking_budget == 1024
    assert thinking.thinking_level is None
    assert thinking.include_thoughts is False


def test_agent_thinking_off_budget_follows_env(monkeypatch: pytest.MonkeyPatch) -> None:
    monkeypatch.setenv("AI_AGENT_CU_THINKING_BUDGET", "2048")
    _, thinking = _thinking_for(GEMINI25, deep_think=False)
    assert thinking is not None and thinking.thinking_budget == 2048
    monkeypatch.setenv("AI_AGENT_CU_THINKING_BUDGET", "not-a-number")
    _, thinking = _thinking_for(GEMINI25, deep_think=False)
    assert thinking is not None and thinking.thinking_budget == 1024


@pytest.mark.parametrize("deep_think", [False, True])
def test_agent_thinking_unsupported_models_get_no_config(deep_think: bool) -> None:
    # No native thinking controls: send no thinking config rather than fail the step.
    sent_model, thinking = _thinking_for(OLDER, deep_think=deep_think)
    assert sent_model == OLDER
    assert thinking is None
