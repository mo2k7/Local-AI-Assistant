"""Speculative recall (Session 6, time to first token): while the owner types, after a pause,
the draft's query embedding is computed so memory recall is ready the moment they press Send.

- **One slot, keyed by the exact text.** The embedding depends on the text only, so a chat and a
  new run use it alike. At Send, a prompt whose text is the prepared text takes the vector (the
  slot empties); anything else recomputes as before. Nothing is kept beyond that: the slot holds
  the newest draft only and expires after ``TTL_S``; the draft never reaches the store.
- **At most one embedding in flight.** A newer draft while one is computing waits as the single
  pending text (newest wins); a stale result is dropped.
- **Counted.** Every speculative embedding is reported as a model call (``speculative``), so the
  usage ledger and the daily cap see what it costs.
- The app sends drafts only while the owner's "Prepare answers while I type" setting is on.
"""

from __future__ import annotations

import asyncio
import logging
import threading
import time
from collections.abc import Callable
from typing import Any, Final

from agent_host.contracts.types.usage import (
    ModelCallUsage,
    bind_usage_attribution,
    report_model_usage,
    reset_usage_attribution,
)

logger = logging.getLogger(__name__)

TTL_S: Final = 120.0
MIN_CHARS: Final = 8
MAX_CHARS: Final = 8_000
EMBEDDING_MODEL: Final = "gemini-embedding-001"
QUERY_TASK: Final = "RETRIEVAL_QUERY"


def _normalized(text: str) -> str:
    return text.strip()


class SpeculativeRecall:
    def __init__(self, embedding_service: Callable[[], Any], *,
                 clock: Callable[[], float] = time.monotonic) -> None:
        # The memory manager's embedding service (looked up each time: it is set after start).
        self._service = embedding_service
        self._clock = clock
        self._lock = threading.Lock()
        self._ready: tuple[str, tuple[float, ...], float] | None = None   # text, vector, when
        self._in_flight: str | None = None
        self._pending: tuple[str, str] | None = None   # (text, session) waiting its turn
        self._done = threading.Condition(self._lock)
        self.computed = 0      # embeddings made (tests)

    # -- the app's drafts --------------------------------------------------------------

    async def prepare(self, text: str, session_id: str = "") -> bool:
        """A draft after the owner paused typing. True when it will be (or is) prepared."""
        draft = _normalized(text)
        if not MIN_CHARS <= len(draft) <= MAX_CHARS:
            return False
        with self._lock:
            if self._ready is not None and self._ready[0] == draft:
                return True
            if self._in_flight is not None:
                self._pending = (draft, session_id)   # newest wins; one computes at a time
                return True
            self._in_flight = draft
        asyncio.get_running_loop().create_task(self._run(draft, session_id))
        return True

    async def _run(self, draft: str, session_id: str) -> None:
        while True:
            vector = await asyncio.to_thread(self._embed, draft, session_id)
            with self._lock:
                if vector is not None:
                    self._ready = (draft, vector, self._clock())
                self._in_flight = None
                pending, self._pending = self._pending, None
                if pending is not None and pending[0] != draft:
                    draft, session_id = pending
                    self._in_flight = draft
                self._done.notify_all()
                if self._in_flight is None:
                    return

    def _embed(self, draft: str, session_id: str) -> tuple[float, ...] | None:
        service = self._service()
        embed = getattr(service, "embed_uncached", None)
        if not callable(embed):
            return None
        token = bind_usage_attribution(session_id, "")
        try:
            vector = embed(draft, task_type=QUERY_TASK)
            self.computed += 1
            # Embeddings report no counts on this API: about four characters a token.
            report_model_usage(ModelCallUsage.from_counters(
                EMBEDDING_MODEL, max(1, len(draft) // 4), 0, 0, speculative=True))
            return tuple(vector)
        except Exception as exc:  # a failed preparation just means Send computes as before
            logger.info("Speculative recall skipped: %s", type(exc).__name__)
            return None
        finally:
            reset_usage_attribution(token)

    # -- Send --------------------------------------------------------------------------

    def take(self, text: str, *, wait_s: float = 0.0) -> tuple[float, ...] | None:
        """The prepared vector for exactly this prompt, once (the slot empties). If that very
        draft is still computing, waits up to ``wait_s`` for it. Any thread."""
        draft = _normalized(text)
        deadline = self._clock() + wait_s
        with self._lock:
            while self._in_flight == draft and self._clock() < deadline:
                self._done.wait(timeout=max(0.0, deadline - self._clock()))
            ready = self._ready
            if ready is None or ready[0] != draft or self._clock() - ready[2] > TTL_S:
                if ready is not None and self._clock() - ready[2] > TTL_S:
                    self._ready = None
                return None
            self._ready = None
            return ready[1]

    def clear(self) -> None:
        with self._lock:
            self._ready = None
            self._pending = None

    @property
    def holds_draft(self) -> bool:
        with self._lock:
            return self._ready is not None or self._pending is not None
