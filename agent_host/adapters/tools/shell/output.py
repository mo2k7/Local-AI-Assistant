"""Output cap for shell results sent to the model."""

from __future__ import annotations

DEFAULT_OUTPUT_LIMIT = 30_000


def _marker(omitted: int) -> str:
    return f"\n…[{omitted} chars omitted]…\n"


def cap_output(text: str, limit: int = DEFAULT_OUTPUT_LIMIT) -> str:
    """Return ``text`` unchanged if it fits in ``limit`` characters.

    Otherwise keep its head and tail around a marker naming the exact number
    of characters dropped. The result is never longer than ``limit``.
    """
    if len(text) <= limit:
        return text
    if limit <= 0:
        return ""
    # Size the marker for the largest possible omitted count; the real count
    # can only have as many digits or fewer, so the result stays in bounds.
    keep = limit - len(_marker(len(text)))
    if keep < 0:
        return text[:limit]
    head_len = (keep + 1) // 2
    tail_len = keep - head_len
    head = text[:head_len]
    tail = text[len(text) - tail_len:] if tail_len else ""
    return head + _marker(len(text) - head_len - tail_len) + tail
