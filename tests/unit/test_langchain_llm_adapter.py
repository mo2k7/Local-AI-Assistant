"""Tests for the LangChain LLM adapter.

Covers ``LangChainLLMAdapter`` initialisation, property access, tool
binding delegation, and immutable configuration overrides.  The
underlying ``ChatGoogleGenerativeAI`` is mocked to avoid real API calls.
"""

from __future__ import annotations

from typing import Any
from unittest.mock import MagicMock, call, patch

import pytest

from agent_host.adapters.langchain.llm import LangChainLLMAdapter


# ---------------------------------------------------------------------------
# Shared mock setup
# ---------------------------------------------------------------------------

_MOCK_CHAT_MODEL_PATH = "agent_host.adapters.langchain.llm.ChatGoogleGenerativeAI"


def _make_adapter(
    *,
    api_key: str = "test-api-key",
    model_name: str = "gemini-2.5-pro",
    use_vertexai: bool = False,
    vertex_project: str | None = None,
    vertex_location: str = "us-central1",
    temperature: float = 0.7,
    max_retries: int = 3,
    max_output_tokens: int | None = None,
    http_timeout: float | None = None,
) -> tuple[LangChainLLMAdapter, MagicMock]:
    """Create an adapter with a mocked ChatGoogleGenerativeAI."""
    with patch(_MOCK_CHAT_MODEL_PATH) as mock_cls:
        mock_instance = MagicMock()
        mock_cls.return_value = mock_instance
        adapter = LangChainLLMAdapter(
            api_key=api_key,
            model_name=model_name,
            use_vertexai=use_vertexai,
            vertex_project=vertex_project,
            vertex_location=vertex_location,
            temperature=temperature,
            max_retries=max_retries,
            max_output_tokens=max_output_tokens,
            http_timeout=http_timeout,
        )
        return adapter, mock_cls


# =========================================================================
# LangChainLLMAdapter tests
# =========================================================================


class TestLangChainLLMAdapter:
    def test_init_with_api_key(self):
        adapter, mock_cls = _make_adapter(api_key="my-key", model_name="gemini-2.5-flash")
        assert adapter.model_name == "gemini-2.5-flash"
        # Verify ChatGoogleGenerativeAI was constructed with API key kwargs
        mock_cls.assert_called_once()
        call_kwargs = mock_cls.call_args[1]
        assert call_kwargs["google_api_key"] == "my-key"
        assert call_kwargs["model"] == "gemini-2.5-flash"
        assert call_kwargs["temperature"] == 0.7
        assert "project" not in call_kwargs
        assert "location" not in call_kwargs

    def test_init_with_vertexai(self):
        adapter, mock_cls = _make_adapter(
            use_vertexai=True,
            vertex_project="my-project",
            vertex_location="europe-west1",
        )
        call_kwargs = mock_cls.call_args[1]
        assert call_kwargs["project"] == "my-project"
        assert call_kwargs["location"] == "europe-west1"
        assert "google_api_key" not in call_kwargs

    def test_init_vertexai_without_project(self):
        """Vertex AI mode without project should still work (uses ADC defaults)."""
        adapter, mock_cls = _make_adapter(
            use_vertexai=True,
            vertex_project=None,
        )
        call_kwargs = mock_cls.call_args[1]
        assert "project" not in call_kwargs
        assert call_kwargs["location"] == "us-central1"

    def test_init_with_max_output_tokens(self):
        adapter, mock_cls = _make_adapter(max_output_tokens=4096)
        call_kwargs = mock_cls.call_args[1]
        assert call_kwargs["max_output_tokens"] == 4096

    def test_init_without_max_output_tokens(self):
        adapter, mock_cls = _make_adapter(max_output_tokens=None)
        call_kwargs = mock_cls.call_args[1]
        assert "max_output_tokens" not in call_kwargs

    def test_init_with_http_timeout(self):
        adapter, mock_cls = _make_adapter(http_timeout=30.0)
        call_kwargs = mock_cls.call_args[1]
        assert call_kwargs["timeout"] == 30.0

    def test_init_without_http_timeout(self):
        adapter, mock_cls = _make_adapter(http_timeout=None)
        call_kwargs = mock_cls.call_args[1]
        assert "timeout" not in call_kwargs

    def test_init_convert_system_message_to_human_false(self):
        adapter, mock_cls = _make_adapter()
        call_kwargs = mock_cls.call_args[1]
        assert call_kwargs["convert_system_message_to_human"] is False

    def test_chat_model_property(self):
        adapter, mock_cls = _make_adapter()
        model = adapter.chat_model
        assert model is mock_cls.return_value

    def test_model_name_property(self):
        adapter, _ = _make_adapter(model_name="gemini-2.5-pro")
        assert adapter.model_name == "gemini-2.5-pro"

    def test_bind_tools_delegates(self):
        adapter, mock_cls = _make_adapter()
        mock_model = mock_cls.return_value
        mock_model.bind_tools.return_value = "bound_model"

        fake_tools = [MagicMock(), MagicMock()]
        result = adapter.bind_tools(fake_tools)

        assert result == "bound_model"
        mock_model.bind_tools.assert_called_once_with(fake_tools)

    def test_with_model_override(self):
        adapter, _ = _make_adapter(model_name="gemini-2.5-pro", temperature=0.5)

        with patch(_MOCK_CHAT_MODEL_PATH) as mock_cls2:
            mock_cls2.return_value = MagicMock()
            new_adapter = adapter.with_model_override("gemini-2.5-flash")

        assert new_adapter.model_name == "gemini-2.5-flash"
        assert new_adapter is not adapter

    def test_with_model_override_preserves_other_settings(self):
        adapter, _ = _make_adapter(
            api_key="key1",
            model_name="gemini-2.5-pro",
            temperature=0.3,
            max_retries=5,
        )

        with patch(_MOCK_CHAT_MODEL_PATH) as mock_cls2:
            mock_cls2.return_value = MagicMock()
            new_adapter = adapter.with_model_override("gemini-2.5-flash")
            call_kwargs = mock_cls2.call_args[1]

        assert call_kwargs["model"] == "gemini-2.5-flash"
        assert call_kwargs["temperature"] == 0.3
        assert call_kwargs["max_retries"] == 5

    def test_with_temperature(self):
        adapter, _ = _make_adapter(temperature=0.7)

        with patch(_MOCK_CHAT_MODEL_PATH) as mock_cls2:
            mock_cls2.return_value = MagicMock()
            new_adapter = adapter.with_temperature(0.2)

        assert new_adapter is not adapter
        # Verify the new adapter was constructed with the new temperature
        call_kwargs = mock_cls2.call_args[1]
        assert call_kwargs["temperature"] == 0.2

    def test_with_temperature_preserves_model_name(self):
        adapter, _ = _make_adapter(model_name="gemini-2.5-pro")

        with patch(_MOCK_CHAT_MODEL_PATH) as mock_cls2:
            mock_cls2.return_value = MagicMock()
            new_adapter = adapter.with_temperature(0.0)
            call_kwargs = mock_cls2.call_args[1]

        assert new_adapter.model_name == "gemini-2.5-pro"
        assert call_kwargs["model"] == "gemini-2.5-pro"

    def test_max_retries_passed_through(self):
        adapter, mock_cls = _make_adapter(max_retries=7)
        call_kwargs = mock_cls.call_args[1]
        assert call_kwargs["max_retries"] == 7
