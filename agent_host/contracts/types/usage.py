"""Token usage per prompt (D-16). Stdlib only.

The model client reports one ``ModelCallUsage`` per successful generation through
``report_model_usage``. Whoever owns the running prompt (the orchestrator, P1) or task (P2)
binds a ``UsageSink`` in the current context; with no sink bound, reports are dropped.
Counts only: no prompt, response or model text ever enters these types.
"""

from __future__ import annotations

import contextvars
import logging
import threading
from collections.abc import Callable
from dataclasses import dataclass
from contextlib import AbstractContextManager, nullcontext
from typing import Any, Final, Literal, Protocol

from agent_host.contracts.types.errors import SpendLimitReachedError

UsageMode = Literal["direct", "plan", "teacher"]
MAX_MODELS: Final = 8
MAX_MODEL_ID_CHARS: Final = 120
logger = logging.getLogger(__name__)


CALL_OUTCOMES = frozenset({"completed", "failed", "cancelled"})


def _short(value: object) -> str:
    return value[:MAX_MODEL_ID_CHARS] if isinstance(value, str) else ""


def _count(value: object) -> int | None:
    """A token counter as the SDK may report it: a non-negative int, else unknown."""
    if isinstance(value, bool) or not isinstance(value, int) or value < 0:
        return None
    return value


@dataclass(frozen=True)
class ModelCallUsage:
    model: str                        # the model id the host called (never model output)
    prompt_tokens: int | None = None      # usage_metadata.prompt_token_count
    candidates_tokens: int | None = None  # usage_metadata.candidates_token_count
    thoughts_tokens: int | None = None    # usage_metadata.thoughts_token_count
    # usage_metadata.cached_content_token_count: input tokens served from the provider's
    # cache, already included in prompt_tokens (Session 6). ``cached_suspect``: the provider
    # sent an impossible count (negative, not a number, more than the prompt), so it was
    # dropped to 0 and the call's cost is an estimate.
    cached_tokens: int | None = None
    cached_suspect: bool = False
    # Session 6: a speculative call made while the owner typed (speculative recall); its
    # counts are an estimate (the embedding API reports none), so its cost is too.
    speculative: bool = False
    # Session 7 (M1, spec §18.5): the per-call journal's identity and envelope. ``call_id`` is
    # one per HTTP attempt (the journal's idempotency key); ``outcome`` is "completed" for a
    # report with usage, else "failed" / "cancelled" (an attempt the provider may have billed).
    call_id: str = ""
    tool_use_tokens: int | None = None   # usage_metadata.tool_use_prompt_token_count
    total_tokens: int | None = None      # usage_metadata.total_token_count
    response_id: str = ""
    model_version: str = ""
    outcome: str = "completed"

    def __post_init__(self) -> None:
        if not isinstance(self.model, str) or not self.model.strip():
            raise ValueError("model id required")
        if len(self.model) > MAX_MODEL_ID_CHARS:
            raise ValueError("model id too long")
        if not isinstance(self.cached_suspect, bool) or not isinstance(self.speculative, bool):
            raise ValueError("cached_suspect and speculative must be bools")
        for name in ("prompt_tokens", "candidates_tokens", "thoughts_tokens", "cached_tokens",
                     "tool_use_tokens", "total_tokens"):
            value = getattr(self, name)
            if value is not None and _count(value) is None:
                raise ValueError(f"{name} must be an int >= 0 or None")
        for name in ("call_id", "response_id", "model_version"):
            value = getattr(self, name)
            if not isinstance(value, str) or len(value) > MAX_MODEL_ID_CHARS:
                raise ValueError(f"{name} must be a string of at most {MAX_MODEL_ID_CHARS}")
        if self.outcome not in CALL_OUTCOMES:
            raise ValueError(f"outcome must be one of {sorted(CALL_OUTCOMES)}")

    @classmethod
    def from_counters(cls, model: str, prompt: object, candidates: object,
                      thoughts: object, *, cached: object = None,
                      speculative: bool = False, call_id: str = "", tool_use: object = None,
                      total: object = None, response_id: object = None,
                      model_version: object = None) -> "ModelCallUsage":
        """Coerces whatever the SDK returned: anything not a non-negative int is unknown. A
        cached count that is present but impossible is 0 and marks the call suspect."""
        prompt_tokens = _count(prompt)
        cached_tokens = _count(cached)
        suspect = cached is not None and (
            cached_tokens is None or (prompt_tokens is not None and cached_tokens > prompt_tokens))
        return cls(model=model.strip()[:MAX_MODEL_ID_CHARS], prompt_tokens=prompt_tokens,
                   candidates_tokens=_count(candidates), thoughts_tokens=_count(thoughts),
                   cached_tokens=0 if suspect else cached_tokens, cached_suspect=suspect,
                   speculative=speculative, call_id=call_id[:MAX_MODEL_ID_CHARS],
                   tool_use_tokens=_count(tool_use), total_tokens=_count(total),
                   response_id=_short(response_id), model_version=_short(model_version))

    @property
    def reported(self) -> bool:
        return any(v is not None for v in
                   (self.prompt_tokens, self.candidates_tokens, self.thoughts_tokens))


@dataclass(frozen=True)
class Usage:
    """Summed usage for one prompt (P1) or task (P2). Wire: ``to_wire``."""

    model_calls: int
    calls_reported: int
    models: tuple[str, ...]           # distinct, first-use order, at most MAX_MODELS
    tokens_in: int | None             # Σ prompt_tokens over calls that reported it
    tokens_out: int | None            # Σ candidates_tokens
    tokens_thinking: int | None       # Σ thoughts_tokens
    duration_ms: int
    mode: UsageMode
    deep_think: bool
    steps_run: int | None = None      # P5 (D-13); absent until then
    steps_total: int | None = None    # P5, Plan Mode only
    tokens_cached: int | None = None  # Σ cached_tokens (Session 6), part of tokens_in

    def __post_init__(self) -> None:
        if self.calls_reported > self.model_calls or self.model_calls < 0:
            raise ValueError("calls_reported must be <= model_calls")
        if (self.model_calls == 0) != (len(self.models) == 0):
            raise ValueError("models is empty iff no model call was made")
        if len(self.models) > MAX_MODELS:
            raise ValueError("too many models")
        if self.mode not in ("direct", "plan", "teacher"):
            raise ValueError("unknown mode")

    def to_wire(self) -> dict[str, object]:
        wire: dict[str, object] = {
            "model_calls": self.model_calls,
            "calls_reported": self.calls_reported,
            "duration_ms": self.duration_ms,
            "mode": self.mode,
            "deep_think": self.deep_think,
        }
        if self.models:
            wire["model"] = self.models[0]
            wire["models"] = list(self.models)
        for key, value in (("tokens_in", self.tokens_in), ("tokens_out", self.tokens_out),
                           ("tokens_thinking", self.tokens_thinking),
                           ("tokens_cached", self.tokens_cached),
                           ("steps_run", self.steps_run), ("steps_total", self.steps_total)):
            if value is not None:
                wire[key] = value
        return wire


class UsageSink(Protocol):
    def record(self, call: ModelCallUsage) -> None:
        """Called from any thread. Must not block or raise."""
        ...


_USAGE_SINK: contextvars.ContextVar[UsageSink | None] = contextvars.ContextVar(
    "usage_sink", default=None
)


def bind_usage_sink(sink: UsageSink) -> contextvars.Token[UsageSink | None]:
    return _USAGE_SINK.set(sink)


def reset_usage_sink(token: contextvars.Token[UsageSink | None]) -> None:
    _USAGE_SINK.reset(token)


def current_usage_snapshot() -> Usage | None:
    """The usage so far of the prompt running in this context, if its sink can tell.

    Agent runs read it before each model call to enforce their budgets.
    """
    snapshot = getattr(_USAGE_SINK.get(), "snapshot", None)
    if not callable(snapshot):
        return None
    usage = snapshot()
    return usage if isinstance(usage, Usage) else None


def report_model_usage(call: ModelCallUsage) -> None:
    """Never raises: usage accounting must not break a model call."""
    sink = _USAGE_SINK.get()
    if sink is not None:
        try:
            sink.record(call)
        except Exception as exc:  # a broken sink loses usage, never an answer
            logger.warning("usage sink failed: %s", type(exc).__name__)
    for observer in _OBSERVERS:
        try:
            observer(call)
        except Exception as exc:
            logger.warning("usage observer failed: %s", type(exc).__name__)


# Process-wide observers (Session 3's daily spend ledger) see every model call, whether or
# not a prompt bound a sink. Copy-on-write tuple: reads are lock-free from any thread.
UsageObserver = Callable[[ModelCallUsage], None]
_OBSERVERS: tuple[UsageObserver, ...] = ()
_OBSERVERS_LOCK = threading.Lock()


def add_usage_observer(observer: UsageObserver) -> None:
    global _OBSERVERS
    with _OBSERVERS_LOCK:
        if observer not in _OBSERVERS:
            _OBSERVERS = (*_OBSERVERS, observer)


def remove_usage_observer(observer: UsageObserver) -> None:
    global _OBSERVERS
    with _OBSERVERS_LOCK:
        _OBSERVERS = tuple(item for item in _OBSERVERS if item != observer)


# Session 7 (M1): calls that ended without a usage report (a failed or cancelled HTTP attempt
# the provider may still have billed) have their own channel, so the existing observers (the
# daily cap, the run board, the meter's totals) keep their meaning; the usage ledger's journal
# view records them as possibly charged, never free.
_ATTEMPT_OBSERVERS: tuple[UsageObserver, ...] = ()


def add_attempt_observer(observer: UsageObserver) -> None:
    global _ATTEMPT_OBSERVERS
    with _OBSERVERS_LOCK:
        if observer not in _ATTEMPT_OBSERVERS:
            _ATTEMPT_OBSERVERS = (*_ATTEMPT_OBSERVERS, observer)


def remove_attempt_observer(observer: UsageObserver) -> None:
    global _ATTEMPT_OBSERVERS
    with _OBSERVERS_LOCK:
        _ATTEMPT_OBSERVERS = tuple(item for item in _ATTEMPT_OBSERVERS if item != observer)


def report_model_attempt(call: ModelCallUsage) -> None:
    """Never raises."""
    for observer in _ATTEMPT_OBSERVERS:
        try:
            observer(call)
        except Exception as exc:
            logger.warning("attempt observer failed: %s", type(exc).__name__)


# Session 6 (the usage meter): which chat and prompt a model call belongs to. The prompt that
# owns the call binds it beside its usage sink; observers read it on the calling thread.
@dataclass(frozen=True)
class UsageAttribution:
    session_id: str
    request_id: str


_USAGE_ATTRIBUTION: contextvars.ContextVar[UsageAttribution | None] = contextvars.ContextVar(
    "usage_attribution", default=None
)


def bind_usage_attribution(session_id: str, request_id: str
                           ) -> contextvars.Token[UsageAttribution | None]:
    return _USAGE_ATTRIBUTION.set(UsageAttribution(session_id, request_id))


def reset_usage_attribution(token: contextvars.Token[UsageAttribution | None]) -> None:
    _USAGE_ATTRIBUTION.reset(token)


def current_usage_attribution() -> UsageAttribution | None:
    return _USAGE_ATTRIBUTION.get()


# Session 6: the counts so far of a model call still streaming (cumulative, from the
# provider's per-chunk metadata). Display only: progress never reaches a sink, the spend
# cap or a ledger total; the call's final ``report_model_usage`` does.
_PROGRESS_OBSERVERS: tuple[UsageObserver, ...] = ()


def add_usage_progress_observer(observer: UsageObserver) -> None:
    global _PROGRESS_OBSERVERS
    with _OBSERVERS_LOCK:
        if observer not in _PROGRESS_OBSERVERS:
            _PROGRESS_OBSERVERS = (*_PROGRESS_OBSERVERS, observer)


def remove_usage_progress_observer(observer: UsageObserver) -> None:
    global _PROGRESS_OBSERVERS
    with _OBSERVERS_LOCK:
        _PROGRESS_OBSERVERS = tuple(item for item in _PROGRESS_OBSERVERS if item != observer)


def report_model_usage_progress(call: ModelCallUsage) -> None:
    """Never raises."""
    for observer in _PROGRESS_OBSERVERS:
        try:
            observer(call)
        except Exception as exc:
            logger.warning("usage progress observer failed: %s", type(exc).__name__)


# The model-call guard (Session 3's daily spend cap): the model client calls
# ``check_model_call`` before every generation. Only the guard's own refusal
# (``SpendLimitReachedError``) stops a call; a broken guard is logged and the call goes on.
_MODEL_CALL_GUARD: Callable[[], None] | None = None


def install_model_call_guard(guard: Callable[[], None] | None) -> None:
    global _MODEL_CALL_GUARD
    _MODEL_CALL_GUARD = guard


# Session 7 (M9, spec §18.10): with a daily limit set, each model call holds its expected cost
# for as long as it runs, so calls running at once can't jointly pass the limit. The reserver is
# installed with Session 3's guard; the hold raises SpendLimitReachedError before any request.
ModelCallReserver = Callable[[str, Any, Any], AbstractContextManager[object]]
_MODEL_CALL_RESERVER: ModelCallReserver | None = None


def install_model_call_reserver(reserver: ModelCallReserver | None) -> None:
    global _MODEL_CALL_RESERVER
    _MODEL_CALL_RESERVER = reserver


def model_call_hold(model: str, contents: Any, config: Any) -> AbstractContextManager[object]:
    """Enter before the request, exit when the call ends (every path)."""
    reserver = _MODEL_CALL_RESERVER
    if reserver is None:
        return nullcontext()
    try:
        return reserver(model, contents, config)
    except Exception as exc:  # building the hold never blocks a call (only its refusal does)
        logger.warning("spend reservation skipped: %s", type(exc).__name__)
        return nullcontext()


def check_model_call() -> None:
    """Raises ``SpendLimitReachedError`` when the daily cap is reached."""
    guard = _MODEL_CALL_GUARD
    if guard is None:
        return
    try:
        guard()
    except SpendLimitReachedError:
        raise
    except Exception as exc:
        logger.warning("model call guard failed: %s", type(exc).__name__)
