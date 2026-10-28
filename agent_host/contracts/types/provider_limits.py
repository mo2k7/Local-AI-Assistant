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
