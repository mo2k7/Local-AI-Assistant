"""Thread-safe counts for one prompt; late provider completions cannot alter frozen usage."""
from __future__ import annotations

import threading
import time
from collections.abc import Callable

from agent_host.contracts.types.usage import MAX_MODELS, ModelCallUsage, Usage, UsageMode


class UsageMeter:
    def __init__(self, *, key: str, mode: UsageMode, deep_think: bool,
                 monotonic_ms: Callable[[], int] = lambda: time.monotonic_ns() // 1_000_000):
        self.key = key
        self._mode, self._deep_think = mode, deep_think
        self._clock = monotonic_ms
        self._started = self._clock()
        self._lock = threading.Lock()
        self._models: list[str] = []
        self._calls = self._reported = 0
        self._counts: list[int | None] = [None, None, None, None]  # in, out, thinking, cached
        self._frozen: Usage | None = None

    def record(self, call: ModelCallUsage) -> None:
        with self._lock:
            if self._frozen is not None:
                return
            self._calls += 1
            if call.model not in self._models and len(self._models) < MAX_MODELS:
                self._models.append(call.model)
            self._reported += int(call.reported)
            for i, count in enumerate((call.prompt_tokens, call.candidates_tokens,
                                       call.thoughts_tokens, call.cached_tokens)):
                if count is not None:
                    self._counts[i] = (self._counts[i] or 0) + count

    def _snapshot(self) -> Usage:
        return Usage(self._calls, self._reported, tuple(self._models),
                     self._counts[0], self._counts[1], self._counts[2],
                     max(0, self._clock() - self._started), self._mode, self._deep_think,
                     tokens_cached=self._counts[3])

    def snapshot(self) -> Usage:
        with self._lock:
            return self._frozen if self._frozen is not None else self._snapshot()

    def freeze(self) -> Usage:
        with self._lock:
            if self._frozen is None:
                self._frozen = self._snapshot()
            return self._frozen
