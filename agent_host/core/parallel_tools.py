"""Which tool calls from one model turn may run together, and what each one claims.

Parallel-safe calls: ``browse_web`` (SSRF checks, cache, DNS and rate limits are per call
and thread-safe), the ``files`` looks (``read``, ``find``, ``info``) and foreground ``shell``
runs. Each goes through the same path as a serial call, so a sensitive read or a command
that needs approval still asks on its own card first; cards in one batch may be up
together, each with its own ``approval_id``. The shell keeps its own order: commands that
use the chat's shell run one at a time, VM edits of one workspace one at a time, and only
VM runs (each on its own lane) overlap.
"""

from __future__ import annotations

import json
from collections.abc import Mapping, Sequence
from typing import Any
from urllib.parse import urlparse

from agent_host.contracts.types.agent_environment import (
    ClaimKind,
    ClaimMode,
    ResourceClaim,
    ToolInvocation,
    ToolKind,
)

PARALLEL_SAFE_TOOLS = frozenset({"browse_web", "files"})
#: The ``files`` actions that only look (anything else runs one per turn).
PARALLEL_FILES_ACTIONS = frozenset({"read", "find", "info"})
UNANSWERED_ERROR = (
    "Not run: tools run one per turn unless every call is browse_web, a files read, find "
    "or info, or a foreground shell run. Call this tool again on its own."
)


def all_tool_calls(parser: Any, response: Any, first: Any) -> list[Any]:
    """Every function call in ``response`` (``[first]`` when the parser can't list them)."""
    parse_all = getattr(parser, "parse_all", None)
    calls = list(parse_all(response)) if callable(parse_all) else []
    if not calls or getattr(calls[0], "name", None) != getattr(first, "name", None):
        return [first]
    return calls


def is_parallel_safe(call: Any) -> bool:
    name = getattr(call, "name", None)
    if name == "browse_web":
        return True
    args = getattr(call, "arguments", None)
    if not isinstance(args, Mapping):
        return False
    if name == "files":
        return args.get("action") in PARALLEL_FILES_ACTIONS
    if name == "shell":
        return args.get("action") == "run" and args.get("background") is not True
    return False


def is_parallel_batch(calls: Sequence[Any]) -> bool:
    return len(calls) > 1 and all(is_parallel_safe(c) for c in calls)


def parallel_invocation(call: Any, index: int) -> ToolInvocation:
    args = dict(getattr(call, "arguments", None) or {})
    claims: list[ResourceClaim] = []
    kind = ToolKind.WEB
    if call.name == "shell":
        kind = ToolKind.SHELL  # the plugin orders its own runs (chat shell, workspace edits)
    elif call.name == "files":
        kind = ToolKind.FILES
        # Reads share every path; they only wait for a write the scheduler is running.
        target = args.get("path") if args.get("action") != "find" else args.get("folder_hint")
        claims.append(ResourceClaim(ClaimKind.PATH, target if isinstance(target, str) and target
                                    else "/", ClaimMode.READ))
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
        kind=kind,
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
