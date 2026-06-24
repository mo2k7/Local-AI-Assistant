"""LangChain LLM adapter wrapping ChatGoogleGenerativeAI.

Provides a managed wrapper around the ``langchain-google-genai`` chat model,
supporting both API-key authentication and Vertex AI authentication modes.
This adapter is used for text generation within the LangGraph agent graph
and replaces the legacy ``GeminiAdapter`` for prompt-based interactions.
"""

from __future__ import annotations

import logging
from typing import Any

from langchain_google_genai import ChatGoogleGenerativeAI

logger = logging.getLogger(__name__)


class LangChainLLMAdapter:
    """Managed wrapper around ``ChatGoogleGenerativeAI``.

    Encapsulates model construction, authentication branching (API key vs.
    Vertex AI), and convenience methods for tool binding and configuration
    overrides.  Each override method returns a *new* adapter instance so
    the original remains immutable after construction.

    Parameters
    ----------
    api_key:
        Google API key used when *not* in Vertex AI mode.
    model_name:
        Fully-qualified Gemini model name (e.g. ``"gemini-2.5-pro"``).
    max_retries:
        Maximum automatic retries on transient failures.
    temperature:
        Sampling temperature for generation.
    use_vertexai:
        When ``True``, authenticate via Vertex AI (ADC / service account)
        instead of a plain API key.
    vertex_project:
        GCP project ID required when ``use_vertexai`` is ``True``.
    vertex_location:
        GCP region for Vertex AI requests.
    max_output_tokens:
        Optional cap on generated token count.
    http_timeout:
        Optional HTTP request timeout in seconds.
    """

    def __init__(
        self,
        api_key: str,
        model_name: str,
        *,
        max_retries: int = 3,
        temperature: float = 0.7,
        use_vertexai: bool = False,
        vertex_project: str | None = None,
        vertex_location: str = "us-central1",
        max_output_tokens: int | None = None,
        http_timeout: float | None = None,
    ) -> None:
        self._api_key = api_key
        self._model_name = model_name
        self._max_retries = max_retries
        self._temperature = temperature
        self._use_vertexai = use_vertexai
        self._vertex_project = vertex_project
        self._vertex_location = vertex_location
        self._max_output_tokens = max_output_tokens
        self._http_timeout = http_timeout

        self._chat_model = self._build_chat_model()
        logger.info(
            "LangChainLLMAdapter initialised: model=%s vertexai=%s",
            self._model_name,
            self._use_vertexai,
        )

    # ------------------------------------------------------------------
    # Internal construction
    # ------------------------------------------------------------------

    def _build_chat_model(self) -> ChatGoogleGenerativeAI:
        """Construct the underlying ``ChatGoogleGenerativeAI`` instance.

        Authentication kwargs differ depending on whether the adapter is
        configured for Vertex AI or standard API-key mode.
        """
        kwargs: dict[str, Any] = {
            "model": self._model_name,
            "temperature": self._temperature,
            "max_retries": self._max_retries,
            "convert_system_message_to_human": False,
        }

        if self._max_output_tokens is not None:
            kwargs["max_output_tokens"] = self._max_output_tokens

        if self._http_timeout is not None:
            kwargs["timeout"] = self._http_timeout

        if self._use_vertexai:
            # Vertex AI mode: use ADC credentials; never pass API key.
            if self._vertex_project:
                kwargs["project"] = self._vertex_project
            kwargs["location"] = self._vertex_location
            logger.debug(
                "Building ChatGoogleGenerativeAI in Vertex AI mode "
                "(project=%s, location=%s)",
                self._vertex_project,
                self._vertex_location,
            )
        else:
            # Standard API-key mode: never pass project/location.
            kwargs["google_api_key"] = self._api_key
            logger.debug(
                "Building ChatGoogleGenerativeAI in API-key mode",
            )

        return ChatGoogleGenerativeAI(**kwargs)

    # ------------------------------------------------------------------
    # Public properties
    # ------------------------------------------------------------------

    @property
    def chat_model(self) -> ChatGoogleGenerativeAI:
        """Return the underlying ``ChatGoogleGenerativeAI`` instance."""
        return self._chat_model

    @property
    def model_name(self) -> str:
        """Return the resolved model name string."""
        return self._model_name

    # ------------------------------------------------------------------
    # Tool binding
    # ------------------------------------------------------------------

    def bind_tools(self, tools: list[Any]) -> Any:
        """Bind tool definitions to the chat model.

        Returns a *runnable* (the model with tools attached) suitable for
        use in a LangGraph node or chain.

        Parameters
        ----------
        tools:
            A list of LangChain tool objects, OpenAI-format dicts, or
            Pydantic models describing callable tools.
        """
        return self._chat_model.bind_tools(tools)

    # ------------------------------------------------------------------
    # Configuration overrides (immutable — return new instances)
    # ------------------------------------------------------------------

    def with_model_override(self, model_name: str) -> LangChainLLMAdapter:
        """Return a new adapter targeting a different model.

        All other configuration (API key, retries, temperature, Vertex
        settings) is preserved from the current instance.

        Parameters
        ----------
        model_name:
            The new model identifier (e.g. ``"gemini-2.5-flash"``).
        """
        logger.debug(
            "Creating model override: %s -> %s",
            self._model_name,
            model_name,
        )
        return LangChainLLMAdapter(
            api_key=self._api_key,
            model_name=model_name,
            max_retries=self._max_retries,
            temperature=self._temperature,
            use_vertexai=self._use_vertexai,
            vertex_project=self._vertex_project,
            vertex_location=self._vertex_location,
            max_output_tokens=self._max_output_tokens,
            http_timeout=self._http_timeout,
        )

    def with_temperature(self, temperature: float) -> LangChainLLMAdapter:
        """Return a new adapter with a different sampling temperature.

        All other configuration is preserved from the current instance.

        Parameters
        ----------
        temperature:
            The new sampling temperature (typically 0.0 -- 2.0).
        """
        logger.debug(
            "Creating temperature override: %s -> %s",
            self._temperature,
            temperature,
        )
        return LangChainLLMAdapter(
            api_key=self._api_key,
            model_name=self._model_name,
            max_retries=self._max_retries,
            temperature=temperature,
            use_vertexai=self._use_vertexai,
            vertex_project=self._vertex_project,
            vertex_location=self._vertex_location,
            max_output_tokens=self._max_output_tokens,
            http_timeout=self._http_timeout,
        )
