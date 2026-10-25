"""Bounded in-memory, per-chat output. Callers must filter/redact before ``put``.

Offsets are zero-based; with a literal grep they index matching lines. Counts refer
to retained LF-delimited lines, not to raw bytes already omitted by the engine.
No files, subprocesses, regex supplied by the model, or persistent storage.
"""

from __future__ import annotations

import re
import threading
from collections import OrderedDict
from itertools import islice

_NEWLINE = re.compile(b"\n")


def _integer(value: object, low: int, high: int | None = None) -> bool:
    return (
        isinstance(value, int)
        and not isinstance(value, bool)
        and value >= low
        and (high is None or value <= high)
    )


class OutputStore:
    def __init__(self, max_runs: int = 20, max_bytes_per_run: int = 4_000_000) -> None:
        if not _integer(max_runs, 1) or not _integer(max_bytes_per_run, 1):
            raise ValueError("Output store limits must be positive integers.")
        self._max_runs = max_runs
        self._max_bytes = max_bytes_per_run
        self._runs: OrderedDict[str, bytes] = OrderedDict()
        self._lock = threading.Lock()

    def put(self, run_id: str, text: str) -> None:
        data = text.encode("utf-8", errors="replace")
        if len(data) > self._max_bytes:
            data = data[: self._max_bytes].decode("utf-8", errors="ignore").encode("utf-8")
        with self._lock:
            self._runs[run_id] = data
            self._runs.move_to_end(run_id)
            while len(self._runs) > self._max_runs:
                self._runs.popitem(last=False)

    def get(
        self, run_id: str, *, offset_line: int, max_lines: int, grep: str | None
    ) -> tuple[str, int]:
        if not _integer(offset_line, 0):
            raise ValueError("offset_line must be a non-negative integer.")
        if not _integer(max_lines, 1, 2000):
            raise ValueError("max_lines must be an integer from 1 to 2000.")
        if grep is not None and (not isinstance(grep, str) or len(grep) > 2000):
            raise ValueError("grep must be a literal string of at most 2000 characters.")
        with self._lock:
            data = self._runs[run_id]  # KeyError is the explicit unknown/evicted outcome.
        # Snapshot is immutable. Expensive paging runs off the event loop; put/eviction
        # need not wait for a reader or keep line-index arrays alongside every result.
        if not grep:
            total = data.count(b"\n") + int(bool(data) and not data.endswith(b"\n"))
            if offset_line >= total:
                return "", total
            start = 0
            if offset_line:
                start = next(islice(_NEWLINE.finditer(data), offset_line - 1, None)).end()
            boundary = next(islice(_NEWLINE.finditer(data, start), max_lines - 1, None), None)
            end = boundary.end() if boundary is not None else len(data)
            return data[start:end].decode("utf-8"), total
        if "\n" in grep:
            return "", 0  # A single LF-delimited line cannot contain this literal.
        needle = grep.encode("utf-8", errors="replace")
        position, total = 0, 0
        selected: list[bytes] = []
        while (match := data.find(needle, position)) != -1:
            start = data.rfind(b"\n", 0, match) + 1
            newline_at = data.find(b"\n", match)
            end = newline_at + 1 if newline_at >= 0 else len(data)
            if offset_line <= total < offset_line + max_lines:
                selected.append(data[start:end])
            total += 1
            position = end
        return b"".join(selected).decode("utf-8"), total
