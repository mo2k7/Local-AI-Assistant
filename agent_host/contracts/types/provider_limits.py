"""A process-wide pause after Google refuses for a spending cap or an exhausted quota (Session 7,
2026-10-27). Background embedding and recall calls check it and skip quietly for a few minutes,
so one refusal doesn't become a storm of 429s. The owner's own prompts are never held back:
he may raise the cap and send again at once."""

from __future__ import annotations

import threading
import time
from typing import Final

PAUSE_S: Final = 300.0
_lock = threading.Lock()
_paused_until = 0.0


def note_provider_stop(*, now: float | None = None) -> None:
    """Google refused for the spending cap or an exhausted quota."""
    global _paused_until
    with _lock:
        _paused_until = (time.monotonic() if now is None else now) + PAUSE_S


def provider_paused(*, now: float | None = None) -> bool:
    with _lock:
        return (time.monotonic() if now is None else now) < _paused_until


def clear_provider_pause() -> None:
    global _paused_until
    with _lock:
        _paused_until = 0.0


_SPEND_CAP_MARKERS = ("spending cap", "spend cap", "ai.studio/spend")
_DAILY_QUOTA_MARKERS = ("perday", "per day", "per-day", "daily")
_BILLING_MARKERS = ("billing", "your plan", "plan and billing")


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
