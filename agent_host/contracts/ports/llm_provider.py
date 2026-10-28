"""Port interface for LLM providers.

Abstracts the concrete LLM client (currently GeminiClient) so the core
domain never depends on a specific API SDK.
"""

from __future__ import annotations

import threading
from typing import Any, Callable, Literal, Protocol, runtime_checkable


StreamCallback = Callable[[Literal["answer", "thought_summary"], str], None]


class AbortableCancellation(threading.Event):
    """A provider call's cancellation that also aborts what the provider registered with it
    (its in-flight HTTP response) the moment it is set, so a blocked read ends at once instead
    of at the next chunk or the HTTP timeout (Session 6, Stop is instant). Aborts run on the
    thread that sets it and never raise."""

    def __init__(self) -> None:
        super().__init__()
        self._aborts: list[Callable[[], None]] = []
        self._abort_lock = threading.Lock()

    def on_abort(self, abort: Callable[[], None]) -> None:
        """Run ``abort`` when cancelled (at once if it already is)."""
        with self._abort_lock:
            if not self.is_set():
                self._aborts.append(abort)
                return
        self._run(abort)

    def set(self) -> None:
        super().set()
        with self._abort_lock:
            aborts, self._aborts = self._aborts, []
        for abort in aborts:
            self._run(abort)

    @staticmethod
    def _run(abort: Callable[[], None]) -> None:
        try:
            abort()
        except Exception:  # an abort is best effort; cancellation itself already happened
            pass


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
