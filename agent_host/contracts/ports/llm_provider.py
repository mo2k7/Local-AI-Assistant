"""Port interface for LLM providers.

Abstracts the concrete LLM client (currently GeminiClient) so the core
domain never depends on a specific API SDK.
"""

from __future__ import annotations

from typing import Any, Callable, Literal, Protocol, runtime_checkable


StreamCallback = Callable[[Literal["answer", "thought_summary"], str], None]


class CancellationSignal(Protocol):
    """Cooperative cancellation shared with a provider's worker thread."""

    def is_set(self) -> bool: ...


@runtime_checkable
class LLMProvider(Protocol):
    """Abstract interface for language model providers."""

    def send_prompt_with_tools(
        self,
        prompt: str,
        tools: list[dict[str, Any]],
        *,
        system_instruction: str = "",
        model: str | None = None,
        temperature: float | None = None,
        max_output_tokens: int | None = None,
        thinking_config: dict[str, Any] | None = None,
        deep_think: bool = False,
        stream_callback: StreamCallback | None = None,
        cancellation: CancellationSignal | None = None,
    ) -> Any:
        """Send a prompt with tool definitions and return the model response."""
        ...

    def send_continuation(
        self,
        contents: list[Any],
        tools: list[dict[str, Any]],
        *,
        system_instruction: str = "",
        model: str | None = None,
        temperature: float | None = None,
        max_output_tokens: int | None = None,
        thinking_config: dict[str, Any] | None = None,
        deep_think: bool = False,
        stream_callback: StreamCallback | None = None,
        cancellation: CancellationSignal | None = None,
    ) -> Any:
        """Continue a multi-turn conversation with tool results."""
        ...

    def resolve_text_model(self, model_override: str | None = None) -> str:
        """Resolve the best available text model name."""
        ...

    def list_models(self, *, filter_action: str | None = None) -> list[dict[str, Any]]:
        """List available models, optionally filtered by action."""
        ...
