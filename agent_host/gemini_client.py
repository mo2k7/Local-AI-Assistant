"""Gemini API client wrapper with retry logic.

This module provides a wrapper around the Google Gen AI SDK
for interacting with the Gemini API, including function calling support
and robust error handling with exponential backoff.

Uses the new `google.genai` Client API which allows per-request model selection.
"""

import asyncio
import contextlib
import importlib.util
import logging
import math
import os
import re
import socket
import sys
import threading
import time
import uuid

import httpx
from typing import Any, Dict, List, Optional, Union

from google import genai
from google.genai import types
from google.genai import errors as genai_errors

from agent_host.contracts.ports.llm_provider import CancellationSignal, StreamCallback
from agent_host.contracts.types.usage import check_model_call, model_call_hold

# Canonical definitions in contracts/types/errors.py; re-exported for backward compat.
from agent_host.contracts.types.errors import (  # noqa: F401
    GeminiClientError,
    GeminiAPIError,
    GeminiRateLimitError,
    GeminiServerError,
)

logger = logging.getLogger(__name__)

# Names ``GeminiClient._resolve_thinking_level`` understands (anything else maps to HIGH).
_THINKING_LEVEL_NAMES = frozenset({"minimal", "low", "medium", "high"})
#: Invalid ``AI_AGENT_CU_THINKING_LEVEL`` values already warned about (once each, not per step).
_WARNED_CU_THINKING_LEVELS: set[str] = set()
#: Longest part of an invalid env value echoed in that warning.
_MAX_ECHOED_ENV_CHARS = 32


def _warn_invalid_cu_thinking_level(value: str) -> None:
    """Say once per value that ``AI_AGENT_CU_THINKING_LEVEL`` is invalid; never log a long
    value verbatim (only its first characters and its length)."""
    if value in _WARNED_CU_THINKING_LEVELS:
        return
    if len(_WARNED_CU_THINKING_LEVELS) < 16:  # bounded: an env value rarely changes
        _WARNED_CU_THINKING_LEVELS.add(value)
    shown = value[:_MAX_ECHOED_ENV_CHARS]
    if len(value) > _MAX_ECHOED_ENV_CHARS:
        shown += f"...(+{len(value) - _MAX_ECHOED_ENV_CHARS} chars)"
    logger.warning(
        "AI_AGENT_CU_THINKING_LEVEL=%r is not one of %s; using 'low'",
        shown, ", ".join(sorted(_THINKING_LEVEL_NAMES)),
    )


def http2_available() -> bool:
    """The optional ``h2`` package is installed (httpx needs it to speak HTTP/2)."""
    try:
        return importlib.util.find_spec("h2") is not None
    except (ImportError, ValueError):
        return False


# Session 6 (Stop is instant): the cancellation of the model call this worker thread makes;
# the response hook registers each response with it, so cancelling aborts the HTTP request.
_ABORT_CONTEXT = threading.local()


def abort_response(response: httpx.Response) -> None:
    """Ends ``response`` now, from any thread. An HTTP/1.1 connection carries only this request,
    so its socket is shut down (a blocked read returns at once; closing alone does not wake it on
    macOS); an HTTP/2 stream is reset without touching the calls sharing its connection."""
    if response.http_version == "HTTP/1.1":
        stream = response.extensions.get("network_stream")
        sock = stream.get_extra_info("socket") if stream is not None else None
        if isinstance(sock, socket.socket):
            with contextlib.suppress(OSError):
                sock.shutdown(socket.SHUT_RDWR)
    with contextlib.suppress(Exception):
        response.close()


def _register_for_abort(response: httpx.Response) -> None:
    on_abort = getattr(getattr(_ABORT_CONTEXT, "cancellation", None), "on_abort", None)
    if callable(on_abort):
        on_abort(lambda: abort_response(response))


def http_client_args(keepalive_seconds: float) -> Dict[str, Any]:
    """httpx arguments for the provider connection (Session 6, time to first token): a pool
    whose idle connections live ``keepalive_seconds``, and HTTP/2 when ``h2`` is installed, so
    every concurrent model call shares one connection (negotiated by ALPN; a server that only
    speaks HTTP/1.1 still gets HTTP/1.1). Without ``h2`` the same pool speaks HTTP/1.1: a
    missing optional package never breaks a model call."""
    return {
        "limits": httpx.Limits(max_keepalive_connections=32, keepalive_expiry=keepalive_seconds),
        "http2": http2_available(),
        "event_hooks": {"response": [_register_for_abort]},
    }


_SPEND_CAP_MARKERS = ("spending cap", "spend cap", "ai.studio/spend")
_DAILY_QUOTA_MARKERS = ("perday", "per day", "per-day", "daily")
_BILLING_MARKERS = ("billing", "your plan", "plan and billing")
RATE_LIMIT_MAX_WAIT_S = 30.0


def _error_text(exc: BaseException) -> str:
    parts = [str(getattr(exc, "message", "") or ""), str(getattr(exc, "status", "") or ""),
             str(getattr(exc, "details", "") or ""), str(exc)]
    return " ".join(parts).lower()


def classify_429(exc: BaseException) -> str:
    """Session 7 (2026-10-27): what kind of 429 Google sent, from its body. ``spend_cap``: the
    AI Studio project's monthly spending cap; ``quota``: a per-day or plan quota used up;
    ``rate_limit``: a per-minute limit or anything unnamed (brief: retried with backoff). A
    per-minute quota body also says "check your plan and billing", so per-minute wins."""
    text = _error_text(exc)
    if any(marker in text for marker in _SPEND_CAP_MARKERS):
        return "spend_cap"
    squeezed = text.replace(" ", "")
    if "perminute" in squeezed:
        return "rate_limit"
    if any(marker in squeezed or marker in text for marker in _DAILY_QUOTA_MARKERS):
        return "quota"
    if any(marker in text for marker in _BILLING_MARKERS) and "quota" in text:
        return "quota"
    return "rate_limit"


def _retry_delay_hint(exc: BaseException) -> float | None:
    """Google's RetryInfo ``retryDelay`` ("21s"), when the 429 carries one."""
    import re

    found = re.search(r"retrydelay['\"]?\s*[:=]\s*['\"]?(\d+(?:\.\d+)?)s", _error_text(exc))
    return float(found.group(1)) if found else None


def _raise_if_provider_stop(exc: BaseException) -> None:
    """A spending cap or an exhausted quota is not transient: raised at once (never retried),
    and background embedding and recall pause for a few minutes (no 429 storm)."""
    from agent_host.contracts.types.errors import GeminiQuotaExhaustedError, GeminiSpendCapError
    from agent_host.contracts.types.provider_limits import note_provider_stop

    kind = classify_429(exc)
    if kind == "spend_cap":
        note_provider_stop()
        raise GeminiSpendCapError() from exc
    if kind == "quota":
        note_provider_stop()
        raise GeminiQuotaExhaustedError() from exc


class GeminiClient:
    """Client for interacting with the Gemini API.
    
    This class wraps the Google Gen AI SDK and provides:
    - Configuration of API credentials
    - Function/tool calling support
    - Per-request model selection (no restart needed to change models)
    - Automatic retry with exponential backoff
    - Error handling for rate limits and server errors
    
    Attributes:
        model_name: Default model name to use.
        max_retries: Maximum number of retry attempts.
        retry_delay: Initial delay between retries in seconds.
    
    Example:
        >>> client = GeminiClient(api_key="your-api-key")
        >>> tools = [{"name": "files", "description": "Search files", "parameters": {...}}]
        >>> response = client.send_prompt_with_tools("Find my Python files", tools)
        >>> # Use a different model for this request
        >>> response = client.send_prompt_with_tools("...", tools, model="gemini-2.5-pro")
    """
    
    # HTTP status codes for retry logic
    RATE_LIMIT_STATUS = 429
    SERVER_ERROR_STATUSES = (500, 502, 503, 504)
    
    # Backoff configuration
    MAX_BACKOFF_DELAY = 60.0  # Maximum delay in seconds
    BACKOFF_MULTIPLIER = 2.0  # Exponential backoff multiplier
    _IMAGE_SUPPORTED_ACTION_HINTS: tuple[str, ...] = (
        "image",
        "predict",
        "generate",
    )

    @staticmethod
    def _resolve_http_timeout_seconds() -> Optional[float]:
        """Resolve seconds; reject invalid explicit configuration before SDK setup."""
        timeout_source = "AI_AGENT_GEMINI_HTTP_TIMEOUT_SECONDS"
        raw_timeout = os.environ.get(timeout_source, "").strip()
        if not raw_timeout:
            timeout_source = "AI_AGENT_MODEL_TIMEOUT_SECONDS"
            raw_timeout = os.environ.get(timeout_source, "").strip()
        if not raw_timeout:
            return None
        try:
            timeout_seconds = float(raw_timeout)
        except (TypeError, ValueError):
            raise GeminiClientError(
                f"{timeout_source} must be a finite positive number of seconds"
            ) from None
        if (not math.isfinite(timeout_seconds) or timeout_seconds <= 0
                or not math.isfinite(timeout_seconds * 1000)):
            raise GeminiClientError(
                f"{timeout_source} must be finite, positive, and representable in milliseconds"
            )
        return timeout_seconds
    
    def __init__(
        self,
        api_key: str,
        model_name: str | None = None,
        max_retries: int = 3,
        retry_delay: float = 1.0,
        *,
        require_no_training: bool = True,
        use_vertexai: bool = False,
        vertex_project: Optional[str] = None,
        vertex_location: str = "us-central1",
        base_url: Optional[str] = None,
    ) -> None:
        """Initialize the Gemini client.
        
        Args:
            api_key: Google API key for authentication.
            model_name: Default model name to use (can be overridden per request).
                When omitted, the client resolves the best available text model
                dynamically from the live Gemini catalog.
            max_retries: Maximum number of retry attempts for failed requests.
            retry_delay: Initial delay in seconds between retry attempts.
            require_no_training: Fail closed unless backend mode can enforce no-training policy.
            use_vertexai: Route requests through Vertex AI.
            vertex_project: GCP project id when using Vertex AI.
            vertex_location: GCP location when using Vertex AI.
        
        Raises:
            GeminiClientError: If the API key is empty or invalid.
        """
        if not use_vertexai and not api_key:
            raise GeminiClientError("API key cannot be empty")

        if require_no_training and not use_vertexai:
            raise GeminiClientError(
                "No-training mode is enabled, but API-key Gemini Developer API is in use. "
                "Switch to Vertex AI by setting AI_AGENT_USE_VERTEXAI=true and "
                "AI_AGENT_VERTEX_PROJECT=<your-project-id>."
            )
        if use_vertexai and (not vertex_project or not vertex_project.strip()):
            raise GeminiClientError("vertex_project is required when use_vertexai is enabled")
        
        self.model_name = self._normalize_model_name(model_name) if model_name else ""
        self.max_retries = max_retries
        self.retry_delay = retry_delay
        self.require_no_training = require_no_training
        self.use_vertexai = use_vertexai
        self.vertex_project = vertex_project.strip() if isinstance(vertex_project, str) else None
        self.vertex_location = vertex_location.strip() if vertex_location else "us-central1"
        self.http_timeout_seconds = self._resolve_http_timeout_seconds()
        # Session 6 (time to first token): one client per process keeps its HTTPS connection
        # to the provider open between prompts. httpx drops an idle connection after 5 s by
        # default, so a prompt typed after a pause paid a new TCP + TLS handshake; idle
        # connections now live KEEPALIVE_SECONDS (a server-closed one is detected and replaced).
        # `base_url` is for offline tests against a local mock of the API.
        self._last_warm = float("-inf")
        self._warm_lock = threading.Lock()
        http_options: Optional[types.HttpOptions] = types.HttpOptions(
            # The SDK accepts integer milliseconds, while our configuration is
            # seconds. Round up so sub-millisecond positive settings stay finite.
            timeout=(math.ceil(self.http_timeout_seconds * 1000)
                     if self.http_timeout_seconds is not None else None),
            base_url=base_url,
            client_args=http_client_args(self.KEEPALIVE_SECONDS),
        )

        if self.use_vertexai:
            client_kwargs: Dict[str, Any] = {
                "vertexai": True,
                "project": self.vertex_project,
                "location": self.vertex_location,
            }
            if http_options is not None:
                client_kwargs["http_options"] = http_options
            self._client = genai.Client(
                **client_kwargs,
            )
            logger.info(
                "Initialized GeminiClient (Vertex AI) with default model: %s, project=%s, location=%s, http_timeout=%s",
                self.model_name or "<auto>",
                self.vertex_project,
                self.vertex_location,
                self.http_timeout_seconds if self.http_timeout_seconds is not None else "default",
            )
        else:
            client_kwargs = {"api_key": api_key}
            if http_options is not None:
                client_kwargs["http_options"] = http_options
            self._client = genai.Client(**client_kwargs)
            logger.info(
                "Initialized GeminiClient with default model: %s, http_timeout=%s",
                self.model_name or "<auto>",
                self.http_timeout_seconds if self.http_timeout_seconds is not None else "default",
            )
        self._cached_models: list[dict[str, Any]] = []
        self._cached_models_expires_at = 0.0
    
    _MODEL_CACHE_TTL_SECONDS = 600.0
    KEEPALIVE_SECONDS = 240.0
    WARM_INTERVAL_SECONDS = 30.0

    def warm_connection(self) -> bool:
        """Open (or keep open) the connection the next prompt will use, so it doesn't pay the
        handshake: a one-row model list, which costs no tokens. At most once per
        ``WARM_INTERVAL_SECONDS``; never raises. True when a request was made and answered."""
        with self._warm_lock:
            now = time.monotonic()
            if now - self._last_warm < self.WARM_INTERVAL_SECONDS:
                return False
            self._last_warm = now
        try:
            self._client.models.list(config=types.ListModelsConfig(page_size=1))
            return True
        except Exception as exc:  # warming is a hint; the prompt itself reports real errors
            logger.info("Model connection warm-up skipped: %s", type(exc).__name__)
            return False

    def list_models(
        self,
        *,
        filter_action: str | None = None,
        force_refresh: bool = False,
    ) -> list[dict[str, Any]]:
        """List all available Gemini models.

        Args:
            filter_action: Optional action to filter by (e.g. ``"generateContent"``,
                ``"embedContent"``).  Only models whose ``supported_actions`` include
                the given action are returned.
            force_refresh: Bypass the cache and re-fetch from the API.

        Returns:
            List of model info dicts with keys: ``name``, ``display_name``,
            ``description``, ``supported_actions``, ``input_token_limit``,
            ``output_token_limit``.
        """
        now = time.time()
        if not force_refresh and self._cached_models:
            if now >= self._cached_models_expires_at:
                # Stale: answer from the cache and refresh off the request path, so a prompt
                # never waits on ``GET /models`` (time to first token, Session 6).
                self._refresh_models_in_background()
            models = self._cached_models
        else:
            models = self._fetch_model_catalog(now)

        if filter_action:
            lowered_filter = filter_action.strip().lower()
            return [
                m for m in models
                if any(lowered_filter in str(a).lower() for a in m["supported_actions"])
            ]
        return list(models)

    def _refresh_models_in_background(self) -> None:
        """One refresh at a time; a failed refresh keeps the last good catalog."""
        lock = self.__dict__.setdefault("_models_refresh_lock", threading.Lock())
        if not lock.acquire(blocking=False):
            return

        def refresh() -> None:
            try:
                self._fetch_model_catalog(time.time())
            except Exception as exc:  # the cached list stays until the next refresh
                logger.warning("Background model catalog refresh failed: %s", type(exc).__name__)
            finally:
                lock.release()

        threading.Thread(target=refresh, name="gemini-model-catalog", daemon=True).start()

    def _fetch_model_catalog(self, now: float) -> list[dict[str, Any]]:
        """``GET /models``: replaces the cached catalog and returns it."""
        try:
            try:
                pager = self._client.models.list(
                    config=types.ListModelsConfig(page_size=200),
                )
            except TypeError:
                pager = self._client.models.list()
        except Exception as exc:
            raise GeminiClientError(f"Failed to list models: {exc}") from exc

        models = []
        for model in pager:
            raw_name = str(getattr(model, "name", "") or "").strip()
            if not raw_name:
                continue
            normalized_name = self._normalize_model_name(raw_name)
            supported_actions = getattr(model, "supported_actions", None) or []
            if not isinstance(supported_actions, (list, tuple)):
                supported_actions = []
            record = {
                "name": normalized_name,
                "display_name": str(getattr(model, "display_name", "") or ""),
                "description": str(getattr(model, "description", "") or ""),
                "supported_actions": [str(a) for a in supported_actions],
                "input_token_limit": int(getattr(model, "input_token_limit", 0) or 0),
                "output_token_limit": int(getattr(model, "output_token_limit", 0) or 0),
            }
            record.update(self._derive_model_metadata(record))
            models.append(record)
        self._cached_models = self._sort_model_catalog(models)
        self._cached_models_expires_at = now + self._MODEL_CACHE_TTL_SECONDS
        return self._cached_models

    @classmethod
    def _extract_model_version(cls, model_name: str) -> tuple[int, int, int]:
        lowered = model_name.strip().lower()
        match = re.search(r"gemini-(\d+)(?:\.(\d+))?(?:[.-](\d+))?", lowered)
        if match is None:
            match = re.search(r"imagen-(\d+)(?:\.(\d+))?(?:[.-](\d+))?", lowered)
        if match is None:
            return (0, 0, 0)
        major = int(match.group(1) or 0)
        minor = int(match.group(2) or 0)
        patch = int(match.group(3) or 0)
        return (major, minor, patch)

    @classmethod
    def _looks_like_preview_model(cls, value: str) -> bool:
        lowered = value.strip().lower()
        return any(token in lowered for token in ("preview", "experimental", "exp"))

    @classmethod
    def _supports_native_deep_think(cls, model_name: str) -> bool:
        lowered = model_name.strip().lower()
        major, minor, _ = cls._extract_model_version(lowered)
        if not lowered.startswith("gemini-"):
            return False
        if major >= 3:
            return True
        return major == 2 and minor >= 5

    @classmethod
    def _derive_model_metadata(cls, model_info: dict[str, Any]) -> dict[str, Any]:
        normalized_name = str(model_info.get("name", "") or "").strip()
        display_name = str(model_info.get("display_name", "") or "").strip()
        description = str(model_info.get("description", "") or "").strip()
        supported_actions = model_info.get("supported_actions", []) or []
        lowered_actions = [str(action).lower() for action in supported_actions]
        lowered_name = normalized_name.lower()
        return {
            "is_preview": cls._looks_like_preview_model(normalized_name)
            or cls._looks_like_preview_model(display_name)
            or cls._looks_like_preview_model(description),
            "supports_deep_think": cls._supports_native_deep_think(normalized_name),
            "is_text_generation_model": cls._is_selectable_text_model_name(
                lowered_name,
                lowered_actions,
            ),
            "is_image_generation_model": cls._is_image_generation_model_name(
                lowered_name,
                lowered_actions,
            ),
        }

    @classmethod
    def _sort_model_catalog(cls, models: list[dict[str, Any]]) -> list[dict[str, Any]]:
        return sorted(
            models,
            key=lambda model: (
                1 if model.get("is_text_generation_model") else 0,
                1 if not model.get("is_preview") else 0,
                cls._extract_model_version(str(model.get("name", ""))),
                int(model.get("output_token_limit", 0) or 0),
                int(model.get("input_token_limit", 0) or 0),
                str(model.get("display_name", "") or model.get("name", "")).lower(),
            ),
            reverse=True,
        )

    @classmethod
    def _is_selectable_text_model_name(
        cls,
        lowered_name: str,
        lowered_actions: list[str],
    ) -> bool:
        if not lowered_name.startswith("gemini-"):
            return False
        if any(token in lowered_name for token in ("image", "embedding", "embed", "tts", "aqa")):
            return False
        if not lowered_actions:
            return True
        return any("generatecontent" in action for action in lowered_actions)

    @classmethod
    def _is_image_generation_model_name(
        cls,
        lowered_name: str,
        lowered_actions: list[str],
    ) -> bool:
        if lowered_name.startswith("gemini-") and "image" in lowered_name:
            return True
        if lowered_name.startswith("imagen-"):
            return True
        if not lowered_actions:
            return False
        if lowered_name.startswith("gemini-") and any(
            any(hint in action for hint in cls._IMAGE_SUPPORTED_ACTION_HINTS)
            for action in lowered_actions
        ):
            return "image" in lowered_name
        return False

    def list_text_models(self, *, force_refresh: bool = False) -> list[dict[str, Any]]:
        return [
            model
            for model in self.list_models(force_refresh=force_refresh)
            if model.get("is_text_generation_model")
        ]

    def resolve_text_model(self, model_override: str | None = None) -> str:
        available_models = self.list_text_models()
        if not available_models:
            raise GeminiClientError("No text-generation Gemini models are available for this account/project.")

        requested_model = (model_override or self.model_name or "").strip()
        if requested_model:
            normalized = self._normalize_model_name(requested_model)
            available_names = {str(model["name"]) for model in available_models}
            if normalized not in available_names:
                raise GeminiClientError(
                    f"Configured model '{requested_model}' is unavailable. "
                    f"Available text models: {', '.join(sorted(available_names))}"
                )
            return normalized

        ranked_models = sorted(
            available_models,
            key=self._text_model_sort_key,
            reverse=True,
        )
        resolved = str(ranked_models[0]["name"])
        self.model_name = resolved
        return resolved

    @classmethod
    def _text_model_sort_key(cls, model_info: dict[str, Any]) -> tuple[Any, ...]:
        normalized_name = str(model_info.get("name", "") or "").strip().lower()
        version = cls._extract_model_version(normalized_name)
        stable_rank = 1 if not model_info.get("is_preview") else 0
        latency_rank = 2 if "flash" in normalized_name else 1 if "pro" in normalized_name else 0
        return (
            stable_rank,
            version,
            latency_rank,
            int(model_info.get("output_token_limit", 0) or 0),
            int(model_info.get("input_token_limit", 0) or 0),
            normalized_name,
        )

    def send_prompt_with_tools(
        self,
        prompt: str,
        tools: List[Dict[str, Any]],
        system_instruction: Optional[str] = None,
        model: Optional[str] = None,
        deep_think: bool = False,
        *,
        stream_callback: StreamCallback | None = None,
        cancellation: CancellationSignal | None = None,
        temperature: float | None = None,
        max_output_tokens: int | None = None,
        thinking_config: dict[str, Any] | None = None,
    ) -> Dict[str, Any]:
        """Send a prompt to Gemini with function calling configuration.
        
        Sends the user prompt along with tool definitions, allowing Gemini
        to respond with a function call if appropriate. Implements retry
        logic with exponential backoff for rate limits and server errors.
        
        The model can be changed per-request without restarting the client.
        
        Args:
            prompt: The user prompt to send.
            tools: List of tool definitions with 'name', 'description', and 'parameters'.
            system_instruction: Optional system instruction to guide model behavior.
            model: Optional model name for this request. If not provided,
                   uses the default model_name from the client instance.
            deep_think: Enable deeper reasoning controls when supported by the model.
        
        Returns:
            A dictionary containing the parsed response with fields:
            - 'text': Text response if any (may be None)
            - 'function_call': Function call data if any (may be None)
              - 'name': Name of the function to call
              - 'args': Arguments for the function
            - 'raw_response': The raw Gemini response object
        
        Raises:
            GeminiRateLimitError: If rate limited after all retries.
            GeminiServerError: If server error after all retries.
            GeminiAPIError: For other API errors.
            GeminiClientError: For client-side errors.
        
        Example:
            >>> tools = [{"name": "files", "parameters": {"type": "object", ...}}]
            >>> # Use default model
            >>> result = client.send_prompt_with_tools("Find Python files", tools)
            >>> # Use specific model for this request
            >>> result = client.send_prompt_with_tools("Find files", tools, model="gemini-2.5-flash")
        """
        if not prompt:
            raise GeminiClientError("Prompt cannot be empty")
        
        if not tools:
            raise GeminiClientError("Tools list cannot be empty")
        
        # Use provided model or fall back to instance default
        model_name = self.resolve_text_model(model)
        
        # Convert tools to new Gemini format
        gemini_tools = self._convert_tools_to_gemini_format(tools)
        
        # Build generation config
        config_kwargs: Dict[str, Any] = {
            "temperature": 0.1 if temperature is None else temperature,
            "tools": gemini_tools,
        }
        
        if system_instruction:
            config_kwargs["system_instruction"] = system_instruction
        
        resolved_thinking = self._build_thinking_config(
            model_name=model_name,
            deep_think=deep_think,
        ) if thinking_config is None else types.ThinkingConfig(**thinking_config)
        if stream_callback is not None and self._supports_native_deep_think(model_name):
            resolved_thinking = (resolved_thinking or types.ThinkingConfig()).model_copy(
                update={"include_thoughts": True},
            )
        if resolved_thinking is not None:
            config_kwargs["thinking_config"] = resolved_thinking
        if max_output_tokens is not None:
            config_kwargs["max_output_tokens"] = max_output_tokens
        if stream_callback is not None:
            config_kwargs["automatic_function_calling"] = types.AutomaticFunctionCallingConfig(
                disable=True,
            )

        config = types.GenerateContentConfig(**config_kwargs)
        
        logger.info(f"Sending request with model: {model_name}")
        logger.debug(f"Full model name being used: '{model_name}'")
        
        if stream_callback is not None:
            return self._execute_stream(
                model_name=model_name, contents=prompt, config=config,
                stream_callback=stream_callback, cancellation=cancellation,
            )

        # Non-streaming callers retain the existing retry behavior.
        return self._execute_with_retry(
            model_name=model_name,
            contents=prompt,
            config=config,
        )

    def send_continuation(
        self,
        contents: List[Any],
        tools: List[Dict[str, Any]],
        system_instruction: Optional[str] = None,
        model: Optional[str] = None,
        deep_think: bool = False,
        *,
        stream_callback: StreamCallback | None = None,
        cancellation: CancellationSignal | None = None,
        temperature: float | None = None,
        max_output_tokens: int | None = None,
        thinking_config: dict[str, Any] | None = None,
    ) -> Dict[str, Any]:
        """Continue a multi-turn conversation with tool results.

        Used by the tool chaining loop to feed function call results back
        to the model so it can decide on follow-up actions (e.g. calling
        ``files`` action=apply after action=propose).

        Args:
            contents: Conversation history as a list of ``types.Content``
                objects, including the original user prompt, model function
                calls, and function responses.
            tools: Tool definitions (same format as ``send_prompt_with_tools``).
            system_instruction: Optional system instruction.
            model: Optional model override.
            deep_think: Enable deeper reasoning controls when supported by the model.

        Returns:
            Parsed response dictionary (same shape as ``send_prompt_with_tools``).
        """
        if not contents:
            raise GeminiClientError("Contents list cannot be empty")
        if not tools:
            raise GeminiClientError("Tools list cannot be empty")

        model_name = self.resolve_text_model(model)
        gemini_tools = self._convert_tools_to_gemini_format(tools)

        config_kwargs: Dict[str, Any] = {
            "temperature": 0.1 if temperature is None else temperature,
            "tools": gemini_tools,
        }
        if system_instruction:
            config_kwargs["system_instruction"] = system_instruction

        resolved_thinking = self._build_thinking_config(
            model_name=model_name,
            deep_think=deep_think,
        ) if thinking_config is None else types.ThinkingConfig(**thinking_config)
        if stream_callback is not None and self._supports_native_deep_think(model_name):
            resolved_thinking = (resolved_thinking or types.ThinkingConfig()).model_copy(
                update={"include_thoughts": True},
            )
        if resolved_thinking is not None:
            config_kwargs["thinking_config"] = resolved_thinking
        if max_output_tokens is not None:
            config_kwargs["max_output_tokens"] = max_output_tokens
        if stream_callback is not None:
            config_kwargs["automatic_function_calling"] = types.AutomaticFunctionCallingConfig(
                disable=True,
            )

        config = types.GenerateContentConfig(**config_kwargs)

        logger.info(f"Sending continuation with model: {model_name} ({len(contents)} turns)")

        if stream_callback is not None:
            return self._execute_stream(
                model_name=model_name, contents=contents, config=config,
                stream_callback=stream_callback, cancellation=cancellation,
            )

        return self._execute_with_retry(
            model_name=model_name,
            contents=contents,
            config=config,
        )

    async def agent_step_generate(
        self,
        contents: List[Any],
        *,
        tools: List[Dict[str, Any]],
        system_instruction: str,
        model: str,
        deep_think: bool = False,
    ) -> Any:
        """Async single turn of the live computer-use agent on the SELECTED model.

        Plain function calling (no predefined computer-use tool), so it works on
        any multimodal model with function calling. ``tools`` are flat JSON-Schema
        declarations (``computer_use.actions.function_declarations()``);
        ``contents`` are plain dicts built by the computer-use reasoner. Function
        calling is forced (``mode=ANY``): every reply must be a function call.

        Thinking follows the chat's deep-think toggle (``deep_think``): off (the
        default) keeps each step quick with a small thinking budget, on uses the same
        high-thinking config as a deep-think chat turn. Only how long the model thinks
        changes; never which model runs. See ``_build_agent_thinking_config``.

        ``model`` is required and used verbatim: there is no fallback to the
        client default or an env override (the session runs only on the model the
        user picked). Retries 429/5xx with backoff; other API errors name the model.
        Returns the raw SDK response.
        """
        if not contents:
            raise GeminiClientError("Contents list cannot be empty")
        model_name = self._normalize_model_name(model or "")
        if not model_name:
            raise GeminiClientError(
                "Computer use needs a selected model, but no model was given."
            )

        config_kwargs: Dict[str, Any] = {
            "tools": self._convert_tools_to_gemini_format(tools) if tools else None,
            "tool_config": types.ToolConfig(
                function_calling_config=types.FunctionCallingConfig(
                    mode=types.FunctionCallingConfigMode.ANY,
                ),
            ),
        }
        if system_instruction:
            config_kwargs["system_instruction"] = system_instruction
        thinking_config = self._build_agent_thinking_config(
            model_name=model_name, deep_think=deep_think
        )
        if thinking_config is not None:
            config_kwargs["thinking_config"] = thinking_config
        config = types.GenerateContentConfig(**config_kwargs)
        return await self._aio_generate_with_retry(
            model_name=model_name, contents=contents, config=config, label="agent_step_generate",
        )

    async def classify_text(self, *, model: str, instruction: str, text: str,
                            choices: List[str]) -> Optional[str]:
        """One label from ``choices`` for ``text`` (Session 3's layout hint).

        The reply is constrained to the enum and checked again here. The spend cap and
        usage accounting apply like any other call.
        """
        config = types.GenerateContentConfig(
            system_instruction=instruction,
            response_mime_type="text/x.enum",
            response_schema={"type": "STRING", "enum": list(choices)},
            temperature=0.0,
            max_output_tokens=16,
        )
        response = await self._aio_generate_with_retry(
            model_name=self._normalize_model_name(model), contents=[text], config=config,
            label="classify_text",
        )
        reply = (getattr(response, "text", None) or "").strip()
        return reply if reply in choices else None

    async def _aio_generate_with_retry(
        self,
        *,
        model_name: str,
        contents: List[Any],
        config: types.GenerateContentConfig,
        label: str,
    ) -> Any:
        """``aio.models.generate_content`` with 429/5xx retry and backoff.

        Runs on the event loop (never blocks it), so a cancelled task cancels the
        call in flight. Non-retryable API errors are raised as ``GeminiAPIError``
        with the model named, so the user knows what to change.
        """
        check_model_call()  # the daily spend cap (raises SpendLimitReachedError)
        last_exc: Optional[Exception] = None
        delay = self.retry_delay
        for attempt in range(self.max_retries + 1):
            try:
                with model_call_hold(model_name, contents, config):   # Session 7 (M9)
                    response = await self._client.aio.models.generate_content(
                        model=model_name, contents=contents, config=config,
                    )
                self._report_usage(model_name, response)
                return response
            except genai_errors.APIError as e:
                self._report_attempt(model_name, e)   # Session 7: possibly charged
                code = getattr(e, "code", None)
                msg = getattr(e, "message", None) or str(e)
                if code == self.RATE_LIMIT_STATUS:
                    _raise_if_provider_stop(e)        # spending cap / used-up quota: no retry
                    last_exc = GeminiRateLimitError(
                        f"Google is rate-limiting model '{model_name}'. Send again in a "
                        f"minute. ({msg})", status_code=429
                    )
                    hint = _retry_delay_hint(e)
                    if hint is not None:
                        delay = min(max(delay, hint), RATE_LIMIT_MAX_WAIT_S)
                elif code in self.SERVER_ERROR_STATUSES:
                    last_exc = GeminiServerError(
                        f"Server error ({code}) from model '{model_name}': {msg}", status_code=code
                    )
                else:
                    # e.g. 400 when the selected model can't do computer use:
                    # name the model so the user knows what to change.
                    raise GeminiAPIError(
                        f"API error ({code}) from model '{model_name}': {msg}", status_code=code
                    )
                logger.warning(
                    "%s retryable error on %s (attempt %d): %s",
                    label, model_name, attempt + 1, msg,
                )
            if attempt < self.max_retries:
                await asyncio.sleep(delay)
                delay = min(delay * self.BACKOFF_MULTIPLIER, self.MAX_BACKOFF_DELAY)
        if last_exc:
            raise last_exc
        raise GeminiClientError(f"All retry attempts failed for model '{model_name}'")

    def supports_computer_agent(self, model: str) -> tuple[bool, str]:
        """Can ``model`` run the live computer-use agent (image input + function calling)?

        Reads ONLY the cached model catalog (filled by ``list_models``); it never
        fetches, so it is safe to call from the event loop. The catalog has no
        explicit capability fields, so this is a proxy check that fails closed only
        when the catalog positively identifies the model as unable:

        * it is not a selectable Gemini text-generation model (embedding, TTS, AQA,
          Imagen, image-generation, non-Gemini such as Gemma), or
        * it lists its supported actions and ``generateContent`` is not among them
          (e.g. Live-API-only models).

        A model missing from the cache is allowed, with a warning and an
        "unverified" reason; the first API error will then name the model.
        Returns ``(ok, reason)``; ``reason`` names the model whenever ``ok`` is False.
        """
        name = self._normalize_model_name(model or "")
        if not name:
            return False, "Computer use needs a selected model, but no model was selected."

        catalog = getattr(self, "_cached_models", None) or []
        entry = next((m for m in catalog if str(m.get("name", "")) == name), None)
        if entry is None:
            logger.warning(
                "Computer use: model '%s' is not in the cached model catalog; "
                "image input and function calling are unverified.",
                name,
            )
            return True, (
                f"Model '{name}' is not in the cached model catalog, so image input and "
                "function calling are unverified."
            )

        refusal = (
            f"The selected model '{name}' can't run computer use: it needs image input and "
            "function calling"
        )
        actions = [str(a).lower() for a in entry.get("supported_actions", []) or []]
        if actions and not any("generatecontent" == a for a in actions):
            return False, f"{refusal}, and it does not support generateContent."
        if not entry.get("is_text_generation_model"):
            return False, (
                f"{refusal}, and it is not a multimodal text-generation model "
                "(e.g. an embedding, speech or image-generation model)."
            )
        return True, ""

    def _build_thinking_config(
        self,
        *,
        model_name: str,
        deep_think: bool,
    ) -> Optional[types.ThinkingConfig]:
        """Return model-native thinking controls for deep-think mode when supported."""
        if not deep_think:
            return None

        normalized = model_name.strip().lower()
        major, minor, _ = self._extract_model_version(normalized)
        if major >= 3:
            level_name = os.environ.get("AI_AGENT_DEEP_THINK_LEVEL_GEMINI3", "high")
            level = self._resolve_thinking_level(level_name)
            return types.ThinkingConfig(
                include_thoughts=False,
                thinking_level=level,
            )

        if major == 2 and minor >= 5:
            budget = self._parse_int_env(
                "AI_AGENT_DEEP_THINK_BUDGET_GEMINI25",
                default=12288,
                minimum=128,
                maximum=32768,
            )
            return types.ThinkingConfig(
                include_thoughts=False,
                thinking_budget=budget,
            )

        raise GeminiClientError(
            "Deep-think mode requires a reasoning-enabled model with native thinking controls "
            f"(got '{model_name}'). Use Gemini 3 or Gemini 2.5."
        )

    def _build_agent_thinking_config(
        self,
        *,
        model_name: str,
        deep_think: bool,
    ) -> Optional[types.ThinkingConfig]:
        """Thinking controls for one computer-use step; ``None`` sends no thinking config.

        On: the chat path's deep-think config (``_build_thinking_config``), for models
        with native thinking controls. Off: a small, fast setting, a thinking level on
        Gemini 3+ (``AI_AGENT_CU_THINKING_LEVEL``, default ``low``) or a token budget on
        Gemini 2.5 (``AI_AGENT_CU_THINKING_BUDGET``, default 1024). Any other model has
        no native controls, so it gets no config (and a step never fails over it).
        """
        if not self._supports_native_deep_think(model_name):
            return None
        if deep_think:
            return self._build_thinking_config(model_name=model_name, deep_think=True)

        major, _, _ = self._extract_model_version(model_name.strip().lower())
        if major >= 3:
            level_name = os.environ.get("AI_AGENT_CU_THINKING_LEVEL", "low").strip().lower()
            if level_name not in _THINKING_LEVEL_NAMES:
                _warn_invalid_cu_thinking_level(level_name)
                level_name = "low"  # a typo must not fall back to the slow HIGH default
            return types.ThinkingConfig(
                include_thoughts=False,
                thinking_level=self._resolve_thinking_level(level_name),
            )
        return types.ThinkingConfig(
            include_thoughts=False,
            thinking_budget=self._parse_int_env(
                "AI_AGENT_CU_THINKING_BUDGET",
                default=1024,
                minimum=128,
                maximum=32768,
            ),
        )

    @staticmethod
    def _resolve_thinking_level(raw_value: str) -> types.ThinkingLevel:
        """Map string values to SDK ThinkingLevel enum with a safe default."""
        normalized = raw_value.strip().lower()
        mapping = {
            "minimal": types.ThinkingLevel.MINIMAL,
            "low": types.ThinkingLevel.LOW,
            "medium": types.ThinkingLevel.MEDIUM,
            "high": types.ThinkingLevel.HIGH,
        }
        return mapping.get(normalized, types.ThinkingLevel.HIGH)

    @staticmethod
    def _parse_int_env(
        name: str,
        *,
        default: int,
        minimum: int,
        maximum: int,
    ) -> int:
        raw = os.environ.get(name, "")
        try:
            parsed = int(str(raw).strip())
        except (TypeError, ValueError):
            return default
        return max(minimum, min(maximum, parsed))

    def _convert_tools_to_gemini_format(
        self,
        tools: List[Dict[str, Any]],
    ) -> List[types.Tool]:
        """Convert tool schemas to Gemini function declaration format.
        
        Args:
            tools: List of tool definitions with JSON Schema parameters.
        
        Returns:
            List of Gemini Tool objects.
        """
        function_declarations = []
        
        for tool in tools:
            # Build function declaration using the new types API
            func_decl = types.FunctionDeclaration(
                name=tool.get("name", tool.get("title", "")),
                description=tool.get("description", ""),
                parameters_json_schema=tool.get("parameters", {}),
            )
            function_declarations.append(func_decl)
        
        return [types.Tool(function_declarations=function_declarations)]

    @staticmethod
    def _normalize_model_name(model_name: str) -> str:
        normalized = model_name.strip()
        if normalized.startswith("models/"):
            normalized = normalized[len("models/") :]
        return normalized




    
    @staticmethod
    def _interruptible_sleep(seconds: float, step: float = 0.5) -> None:
        """Sleep in small increments so thread-pool threads release faster on cancellation."""
        remaining = seconds
        while remaining > 0:
            chunk = min(step, remaining)
            time.sleep(chunk)
            remaining -= chunk

    def _report_usage(self, model_name: str, response: Any) -> None:
        from agent_host.contracts.types.usage import ModelCallUsage, report_model_usage
        metadata = getattr(response, "usage_metadata", None)
        try:
            call = ModelCallUsage.from_counters(
                model_name, getattr(metadata, "prompt_token_count", None),
                getattr(metadata, "candidates_token_count", None),
                getattr(metadata, "thoughts_token_count", None),
                cached=getattr(metadata, "cached_content_token_count", None),
                # Session 7 (M1): the per-call journal's identity and envelope.
                call_id=uuid.uuid4().hex,
                tool_use=getattr(metadata, "tool_use_prompt_token_count", None),
                total=getattr(metadata, "total_token_count", None),
                response_id=getattr(response, "response_id", None),
                model_version=getattr(response, "model_version", None),
            )
        except ValueError:
            return
        report_model_usage(call)

    @staticmethod
    def _report_attempt(model_name: str, failure: BaseException | None) -> None:
        """Session 7 (M1): a call that ended without a usage report. The provider may still
        have billed it, so the usage ledger's journal records it as possibly charged."""
        from agent_host.contracts.types.usage import ModelCallUsage, report_model_attempt
        cancelled = failure is not None and "cancel" in type(failure).__name__.lower()
        try:
            report_model_attempt(ModelCallUsage(
                model=model_name, call_id=uuid.uuid4().hex,
                outcome="cancelled" if cancelled else "failed"))
        except ValueError:
            pass

    @staticmethod
    def _report_usage_progress(model_name: str, response: Any,
                               seen: tuple[object, ...] | None) -> tuple[object, ...] | None:
        """Never raises; reports only when the provider's running counts changed."""
        metadata = getattr(response, "usage_metadata", None)
        if metadata is None:
            return seen
        counts = tuple(getattr(metadata, name, None) for name in (
            "prompt_token_count", "candidates_token_count", "thoughts_token_count",
            "cached_content_token_count"))
        if counts == seen or all(count is None for count in counts):
            return seen
        try:
            from agent_host.contracts.types.usage import ModelCallUsage, report_model_usage_progress
            report_model_usage_progress(ModelCallUsage.from_counters(
                model_name, counts[0], counts[1], counts[2], cached=counts[3]))
        except ValueError:
            pass
        return counts

    def _execute_stream(
        self,
        *,
        model_name: str,
        contents: Union[str, List[Any]],
        config: types.GenerateContentConfig,
        stream_callback: StreamCallback,
        cancellation: CancellationSignal | None,
    ) -> Dict[str, Any]:
        """Deliver provider deltas once, returning only a completed model turn.

        The caller owns safe display of answer deltas and thread-to-loop delivery.
        Tool arguments and signatures never enter callbacks. Cancellation is
        cooperative: a blocked SDK read also remains bounded by its HTTP timeout.
        A partial or failed stream is never retried automatically.
        """
        def check_cancelled() -> None:
            if cancellation is not None and cancellation.is_set():
                raise GeminiClientError("Generation cancelled")

        check_cancelled()
        check_model_call()  # the daily spend cap (raises SpendLimitReachedError)
        # Session 7 (M9): hold the call's expected cost under the daily limit until it ends;
        # entered before the try, so a refusal stays the cap's own error.
        hold = model_call_hold(model_name, contents, config)
        hold.__enter__()
        stream = None
        reported = False
        parts: list[types.Part] = []
        last_response: types.GenerateContentResponse | None = None
        last_candidate: types.Candidate | None = None
        terminal_reason: str | None = None
        retained_size = 0
        try:
            # The SDK otherwise retries the HTTP request up to five times even
            # though this method has no outer retry loop. Explicit continuation
            # belongs to the owner, including failures before the first chunk.
            http_options = (config.http_options or types.HttpOptions()).model_copy(
                update={"retry_options": types.HttpRetryOptions(attempts=1)},
            )
            config = config.model_copy(update={"http_options": http_options})
            _ABORT_CONTEXT.cancellation = cancellation  # Stop aborts this call's HTTP request
            stream = self._client.models.generate_content_stream(
                model=model_name, contents=contents, config=config,
            )
            progress_seen: tuple[object, ...] | None = None
            for response in stream:
                check_cancelled()
                last_response = response
                # Session 6: the meter under a streaming reply moves with the provider's
                # running counts (display only; the call's final report is what counts).
                progress_seen = self._report_usage_progress(model_name, response, progress_seen)
                candidates = response.candidates or []
                if not candidates:
                    continue
                candidate = candidates[0]
                last_candidate = candidate
                if terminal_reason is not None and candidate.content and candidate.content.parts:
                    raise GeminiClientError("Interrupted stream: content arrived after completion")
                for part in (candidate.content.parts or []) if candidate.content else []:
                    check_cancelled()
                    call = part.function_call
                    if call is not None and (call.partial_args or call.will_continue):
                        raise GeminiClientError("Partial function arguments are not executable")
                    retained_size += len(part.model_dump_json())
                    if retained_size > 8_000_000 or len(parts) >= 65_536:
                        raise GeminiClientError("Interrupted stream: response exceeded memory limit")
                    parts.append(part)
                    if isinstance(part.text, str) and part.text:
                        stream_callback("thought_summary" if part.thought else "answer", part.text)
                        check_cancelled()
                if candidate.finish_reason is not None:
                    terminal_reason = str(getattr(
                        candidate.finish_reason, "value", candidate.finish_reason,
                    ))
            check_cancelled()
            if terminal_reason != "STOP" or last_response is None or last_candidate is None:
                raise GeminiClientError(
                    "Incomplete model stream. Partial text may be available; continue explicitly."
                )
            complete_content = types.Content(role="model", parts=parts)
            complete_candidate = last_candidate.model_copy(update={
                "content": complete_content, "finish_reason": types.FinishReason.STOP,
            })
            complete_response = last_response.model_copy(update={"candidates": [complete_candidate]})
            result = self._parse_response(complete_response)
            if result["text"] is None and result["function_call"] is None:
                raise GeminiClientError("Incomplete model stream: no answer or tool call returned")
            self._report_usage(model_name, complete_response)
            reported = True
            return result
        except GeminiClientError:
            raise
        except genai_errors.APIError as exc:
            code = getattr(exc, "code", None)
            message = "Streaming request failed; retry explicitly."
            if code == 429:
                _raise_if_provider_stop(exc)
                raise GeminiRateLimitError(
                    "Google is rate-limiting this project. Send again in a minute.",
                    status_code=code) from exc
            if code in self.SERVER_ERROR_STATUSES:
                raise GeminiServerError(message, status_code=code) from exc
            raise GeminiAPIError(message, status_code=code) from exc
        except Exception as exc:
            if cancellation is not None and cancellation.is_set():
                raise GeminiClientError("Generation cancelled") from exc  # Stop aborted the read
            raise GeminiClientError(
                "Interrupted model stream; partial text may be available. Continue explicitly."
            ) from exc
        finally:
            _ABORT_CONTEXT.cancellation = None
            if stream is not None and not reported:   # sent, but no usage came back
                self._report_attempt(model_name, sys.exc_info()[1])
            close = getattr(stream, "close", None)
            if callable(close):
                try:
                    close()
                except Exception:
                    logger.warning("Could not close completed model stream iterator")
            hold.__exit__(None, None, None)

    def _execute_with_retry(
        self,
        model_name: str,
        contents: Union[str, List[Any]],
        config: types.GenerateContentConfig,
    ) -> Dict[str, Any]:
        """Execute API call with retry logic.

        Args:
            model_name: The model to use for this request.
            contents: Either a plain prompt string or a list of Content
                objects for multi-turn conversations.
            config: Generation configuration including tools and system instruction.

        Returns:
            Parsed response dictionary.

        Raises:
            GeminiRateLimitError: If rate limited after all retries.
            GeminiServerError: If server error after all retries.
            GeminiAPIError: For other API errors.
        """
        check_model_call()  # the daily spend cap (raises SpendLimitReachedError)
        last_exception: Optional[Exception] = None
        delay = self.retry_delay
        
        for attempt in range(self.max_retries + 1):
            # Session 7 (M9): hold this try's expected cost under the daily limit; entered
            # outside the try, so a refusal stays the cap's own error.
            hold = model_call_hold(model_name, contents, config)
            hold.__enter__()
            try:
                logger.debug(f"API call attempt {attempt + 1}/{self.max_retries + 1}")
                logger.info(f"[MODEL_VERIFICATION] Calling API with model='{model_name}'")
                
                # Use the new client.models.generate_content API
                # Model is specified per-request - no need to recreate client
                response = self._client.models.generate_content(
                    model=model_name,
                    contents=contents,
                    config=config,
                )
                
                self._report_usage(model_name, response)
                return self._parse_response(response)
                
            except genai_errors.APIError as e:
                self._report_attempt(model_name, e)   # Session 7: possibly charged
                # Handle API errors based on error code
                error_code = getattr(e, 'code', None)
                error_message = getattr(e, "message", None)
                if not isinstance(error_message, str) or not error_message.strip():
                    details = getattr(e, "details", None)
                    if details:
                        error_message = str(details)
                    else:
                        error_message = str(e)
                if not isinstance(error_message, str):
                    error_message = str(error_message)
                error_message = error_message.strip() or "Gemini API request failed without details."
                
                if error_code == 429:
                    _raise_if_provider_stop(e)        # spending cap / used-up quota: no retry
                    last_exception = GeminiRateLimitError(
                        f"Google is rate-limiting this project ({attempt + 1} tries). Send "
                        f"again in a minute. ({error_message})",
                        status_code=429,
                    )
                    hint = _retry_delay_hint(e)
                    if hint is not None:
                        delay = min(max(delay, hint), RATE_LIMIT_MAX_WAIT_S)
                    logger.warning("Google is rate-limiting; retrying in %.0fs (attempt %d)",
                                   delay, attempt + 1)
                elif error_code in (500, 502, 503, 504):
                    # Server error
                    last_exception = GeminiServerError(
                        f"Server error ({error_code}): {error_message}",
                        status_code=error_code,
                    )
                    logger.warning(f"Server error, attempt {attempt + 1}: {error_message}")
                else:
                    # Other API errors - don't retry
                    raise GeminiAPIError(
                        f"API error ({error_code}): {error_message}",
                        status_code=error_code,
                    )
            
            except Exception as e:
                # Unexpected errors - don't retry
                detail = str(e).strip()
                if detail:
                    raise GeminiClientError(f"Unexpected error: {detail}")
                raise GeminiClientError(
                    f"Unexpected error with no details ({e.__class__.__name__})"
                )
            finally:
                hold.__exit__(None, None, None)
            
            # Wait before retrying (only if not the last attempt)
            if attempt < self.max_retries:
                logger.info(f"Retrying in {delay:.1f} seconds...")
                self._interruptible_sleep(delay)
                delay = min(delay * self.BACKOFF_MULTIPLIER, self.MAX_BACKOFF_DELAY)
        
        # All retries exhausted
        if last_exception:
            raise last_exception
        
        raise GeminiClientError("All retry attempts failed")
    
    def _parse_response(
        self,
        response: Any,
    ) -> Dict[str, Any]:
        """Parse Gemini response into a structured dictionary.
        
        Args:
            response: Raw response from Gemini API.
        
        Returns:
            Dictionary with 'text', 'function_call', and 'raw_response' keys.
        """
        result: Dict[str, Any] = {
            "text": None,
            "function_call": None,
            "model_content": None,
            "raw_response": response,
        }
        
        # Check for function calls (new API uses response.function_calls)
        if hasattr(response, 'function_calls') and response.function_calls:
            fc = response.function_calls[0]  # Take first function call
            try:
                args = dict(fc.args) if fc.args else {}
            except (TypeError, ValueError):
                args = {}
                logger.warning("Could not convert function call args to dict for %s", fc.name)
            result["function_call"] = {
                "name": fc.name,
                "args": args,
            }
            logger.debug(f"Parsed function call: {fc.name}")
            if len(response.function_calls) > 1:
                # Parallel calls: keep all of them so every call gets a response.
                calls: list[dict[str, Any]] = []
                for extra in response.function_calls:
                    try:
                        extra_args = dict(extra.args) if extra.args else {}
                    except (TypeError, ValueError):
                        extra_args = {}
                    calls.append({"name": extra.name, "args": extra_args})
                result["function_calls"] = calls
        
        # Check for text response.
        # Guard: the Gemini SDK .text property raises ValueError when the
        # response contains non-text parts (e.g. function_call only).
        try:
            response_text = getattr(response, "text", None)
            if response_text:
                result["text"] = response_text
                logger.debug(f"Parsed text response: {len(response_text)} chars")
        except (ValueError, AttributeError):
            pass

        # Continuation requires the complete model turn, including signed tool
        # parts, regardless of whether the same turn also includes visible text.
        try:
            candidates = getattr(response, 'candidates', None) or []
            if candidates:
                content = getattr(candidates[0], 'content', None)
                result["model_content"] = self._coerce_model_content(content)
                if content:
                    preserved_content = result["model_content"] or content
                    parts = getattr(preserved_content, 'parts', None) or []
                    text_parts: list[str] = [
                        text
                        for part in parts
                        if isinstance(text := getattr(part, 'text', None), str) and text
                        and not getattr(part, "thought", False)
                    ]
                    if parts:
                        joined_text = "".join(text_parts)
                        result["text"] = joined_text or None
                        logger.debug(f"Parsed text from candidates: {len(joined_text)} chars")
        except (ValueError, AttributeError, IndexError):
            pass
        
        if result["text"] is None and result["function_call"] is None:
            logger.warning("Empty response from Gemini API")
        
        return result

    @staticmethod
    def _coerce_model_content(candidate_content: Any) -> Optional[types.Content]:
        """Best-effort conversion that preserves SDK-only fields like thought_signature."""
        if candidate_content is None:
            return None
        if isinstance(candidate_content, types.Content):
            return candidate_content

        serialized = GeminiClient._serialize_sdk_value(candidate_content)
        if not isinstance(serialized, dict):
            return None

        try:
            return types.Content.model_validate(serialized)
        except Exception as exc:
            logger.debug("Unable to coerce Gemini candidate content: %s", exc)
            return None

    @staticmethod
    def _serialize_sdk_value(value: Any) -> Any:
        """Convert SDK models and wrappers into plain Python values for re-validation."""
        if value is None or isinstance(value, (str, int, float, bool, bytes)):
            return value
        if isinstance(value, dict):
            return {
                str(key): GeminiClient._serialize_sdk_value(item)
                for key, item in value.items()
            }
        if isinstance(value, (list, tuple)):
            return [GeminiClient._serialize_sdk_value(item) for item in value]

        model_dump = getattr(value, "model_dump", None)
        if callable(model_dump):
            for kwargs in ({"exclude_none": True}, {}):
                try:
                    dumped = model_dump(**kwargs)
                    return GeminiClient._serialize_sdk_value(dumped)
                except TypeError:
                    continue
                except Exception:
                    break

        dict_method = getattr(value, "dict", None)
        if callable(dict_method):
            for kwargs in ({"exclude_none": True}, {}):
                try:
                    dumped = dict_method(**kwargs)
                    return GeminiClient._serialize_sdk_value(dumped)
                except TypeError:
                    continue
                except Exception:
                    break

        to_json_dict = getattr(value, "to_json_dict", None)
        if callable(to_json_dict):
            try:
                dumped = to_json_dict()
                return GeminiClient._serialize_sdk_value(dumped)
            except Exception:
                pass

        if hasattr(value, "__dict__"):
            return GeminiClient._serialize_sdk_value(vars(value))

        return value
