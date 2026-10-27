"""Provider usage → disjoint billed quantities (Session 7, spec §18).

Gemini's ``usage_metadata``: ``prompt_token_count`` includes ``cached_content_token_count``;
``thoughts_token_count`` is billed at the output rate on top of ``candidates_token_count``;
``tool_use_prompt_token_count`` is input for built-in tools, outside the prompt count;
``total_token_count`` is their sum. The fields are not assumed exclusive: the parts are used and
a total that disagrees is flagged (the entry becomes an estimate), never trusted blindly.
"""

from __future__ import annotations

from collections.abc import Mapping
from typing import Any, Final

from agent_host.contracts.types.accounting import BillingQuantities

GEMINI_FIELDS: Final = ("prompt_token_count", "cached_content_token_count",
                        "candidates_token_count", "thoughts_token_count",
                        "tool_use_prompt_token_count", "total_token_count")


def _count(value: object) -> int | None:
    if isinstance(value, bool) or not isinstance(value, int) or value < 0:
        return None
    return value


def gemini_quantities(envelope: Mapping[str, object]
                      ) -> tuple[BillingQuantities, tuple[str, ...], dict[str, int]]:
    """``(quantities, reasons, raw counts)`` for one Gemini usage envelope."""
    raw = {name: count for name in GEMINI_FIELDS
           if (count := _count(envelope.get(name))) is not None}
    reasons: list[str] = []
    prompt = raw.get("prompt_token_count")
    cached = raw.get("cached_content_token_count")
    if "cached_content_token_count" in envelope and cached is None:
        reasons.append("suspect_cached_count")
    if cached is not None and prompt is not None and cached > prompt:
        reasons.append("suspect_cached_count")
        cached = 0
    candidates = raw.get("candidates_token_count")
    thoughts = raw.get("thoughts_token_count")
    tool_use = raw.get("tool_use_prompt_token_count")
    output = candidates + (thoughts or 0) if candidates is not None else None
    total = raw.get("total_token_count")
    if total is not None and prompt is not None and candidates is not None:
        expected = prompt + candidates + (thoughts or 0) + (tool_use or 0)
        if total != expected:
            reasons.append("total_mismatch")
    quantities = BillingQuantities(
        ordinary_input=prompt - (cached or 0) if prompt is not None else None,
        cache_read=cached if prompt is not None else None,
        output=output, reasoning_subset=thoughts, tool_use_input=tool_use,
        prompt_total=prompt)
    return quantities, tuple(dict.fromkeys(reasons)), raw


def envelope_from_call(call: Any) -> dict[str, object]:
    """The counts a ``ModelCallUsage`` carries, as a Gemini envelope."""
    envelope: dict[str, object] = {
        "prompt_token_count": getattr(call, "prompt_tokens", None),
        "candidates_token_count": getattr(call, "candidates_tokens", None),
        "thoughts_token_count": getattr(call, "thoughts_tokens", None),
    }
    for attr, name in (("cached_tokens", "cached_content_token_count"),
                       ("tool_use_tokens", "tool_use_prompt_token_count"),
                       ("total_tokens", "total_token_count")):
        value = getattr(call, attr, None)
        if value is not None:
            envelope[name] = value
    return {key: value for key, value in envelope.items() if value is not None}


def quantities_from_call(call: Any) -> tuple[BillingQuantities, tuple[str, ...]]:
    quantities, reasons, _ = gemini_quantities(envelope_from_call(call))
    if getattr(call, "cached_suspect", False) and "suspect_cached_count" not in reasons:
        reasons = (*reasons, "suspect_cached_count")
    return quantities, reasons
