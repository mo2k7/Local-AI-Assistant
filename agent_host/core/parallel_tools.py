"""Which tool calls from one model turn may run together, and what each one claims.

Only tools with no approval card and no shared state on the Mac are parallel-safe:
today that is ``browse_web`` (SSRF checks, cache, DNS and rate limits are per call and
thread-safe). ``files`` stays serial because sensitive reads ask on a card first.
"""

from __future__ import annotations

import json
from collections.abc import Sequence
from typing import Any
from urllib.parse import urlparse

from agent_host.contracts.types.agent_environment import (
    ClaimKind,
    ResourceClaim,
    ToolInvocation,
    ToolKind,
)

PARALLEL_SAFE_TOOLS = frozenset({"browse_web"})
UNANSWERED_ERROR = (
    "Not run: tools run one per turn unless every call is browse_web. "
    "Call this tool again on its own."
)


def all_tool_calls(parser: Any, response: Any, first: Any) -> list[Any]:
    """Every function call in ``response`` (``[first]`` when the parser can't list them)."""
    parse_all = getattr(parser, "parse_all", None)
    calls = list(parse_all(response)) if callable(parse_all) else []
    if not calls or getattr(calls[0], "name", None) != getattr(first, "name", None):
        return [first]
    return calls


def is_parallel_batch(calls: Sequence[Any]) -> bool:
    return len(calls) > 1 and all(getattr(c, "name", None) in PARALLEL_SAFE_TOOLS for c in calls)


def parallel_invocation(call: Any, index: int) -> ToolInvocation:
    args = dict(getattr(call, "arguments", None) or {})
    claims: list[ResourceClaim] = []
    url = args.get("url")
    if isinstance(url, str):
        host = (urlparse(url).hostname or "").lower()
        if host:
            claims.append(ResourceClaim(ClaimKind.HOST, host))
    try:
        key = json.dumps(args, sort_keys=True, default=str)
    except (TypeError, ValueError):
        key = ""
    return ToolInvocation(
        call_id=f"{call.name}#{index}",
        kind=ToolKind.WEB,
        claims=tuple(claims),
        cost_key=f"{call.name}:{args.get('action', '')}",
        dedupe_key=f"{call.name}:{key}" if key else "",
    )


def json_safe(output: Any) -> Any:
    """Deep-convert a tool output to JSON primitives for a Gemini function response."""
    try:
        return json.loads(json.dumps(output, default=str))
    except (TypeError, ValueError):
        return {"status": "success", "note": "Results available but could not be serialized"}


def unanswered_payloads(calls: Sequence[Any]) -> list[tuple[str, dict[str, Any]]]:
    """Function responses for calls that weren't run, so every call in the turn is answered."""
    return [(str(call.name), {"ok": False, "output": {"error": UNANSWERED_ERROR}})
            for call in calls]
