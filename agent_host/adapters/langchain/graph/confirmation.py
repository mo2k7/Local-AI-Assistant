"""Destructive tool confirmation logic for the LangGraph agent graph.

Provides helpers that inspect pending tool calls in the agent state to
determine whether user confirmation is required before execution.
Destructive operations (file deletions, moves, renames, bulk apply_ops)
must be gated through an explicit user approval step to prevent
accidental data loss.
"""

from __future__ import annotations

import logging
from typing import Any

from langchain_core.messages import AIMessage

logger = logging.getLogger(__name__)

# -----------------------------------------------------------------------
# Destructive tool and operation definitions
# -----------------------------------------------------------------------

DESTRUCTIVE_TOOLS: frozenset[str] = frozenset({"apply_ops", "computer_use"})
"""Tool names that always require user confirmation before execution.

``computer_use`` is listed unconditionally: on the LangGraph path an
autonomous computer-use session must never start without explicit user
approval, independent of the composition root's configured
``destructive_tool_names``."""

DESTRUCTIVE_OPS: frozenset[str] = frozenset({
    "delete",
    "trash",
    "move",
    "rename",
})
"""Operation ``action`` values that trigger confirmation even for
tools not in ``DESTRUCTIVE_TOOLS``."""


# -----------------------------------------------------------------------
# Inspection helpers
# -----------------------------------------------------------------------


def confirmation_reasons(
    name: str,
    args: Any,
    *,
    extra_destructive_tools: frozenset[str] | set[str] = frozenset(),
) -> list[str]:
    """Return the reasons a single tool call needs user approval.

    An empty list means the call may run without confirmation.  A call is
    destructive when its name is in :data:`DESTRUCTIVE_TOOLS` (or the
    caller-supplied ``extra_destructive_tools``), or when its ``action``
    argument names an operation in :data:`DESTRUCTIVE_OPS`.  Non-dict
    ``args`` are treated as empty.
    """
    if not isinstance(args, dict):
        args = {}
    reasons: list[str] = []
    if name in DESTRUCTIVE_TOOLS or name in extra_destructive_tools:
        reasons.append(f"Tool '{name}' is classified as destructive")
    action_value = args.get("action", "")
    if isinstance(action_value, str) and action_value.lower() in DESTRUCTIVE_OPS:
        reasons.append(f"Action '{action_value}' is a destructive operation")
    return reasons


def tool_call_requires_confirmation(
    name: str,
    args: Any,
    *,
    extra_destructive_tools: frozenset[str] | set[str] = frozenset(),
) -> bool:
    """Per-call variant of :func:`requires_confirmation`."""
    return bool(
        confirmation_reasons(name, args, extra_destructive_tools=extra_destructive_tools)
    )


def _call_name_and_args(call: Any) -> tuple[str, Any]:
    if isinstance(call, dict):
        return call.get("name", "") or "", call.get("args", {})
    return getattr(call, "name", "") or "", getattr(call, "args", {})


def requires_confirmation(state: dict[str, Any]) -> bool:
    """Check whether the pending tool call(s) in state need user approval.

    Inspects the last ``AIMessage`` in ``state["messages"]`` and returns
    ``True`` if any of its tool calls satisfies
    :func:`tool_call_requires_confirmation`.
    """
    messages = state.get("messages")
    if not messages:
        logger.debug("requires_confirmation: no messages in state")
        return False

    last_message = messages[-1]
    if not isinstance(last_message, AIMessage):
        logger.debug(
            "requires_confirmation: last message is %s, not AIMessage",
            type(last_message).__name__,
        )
        return False

    tool_calls = getattr(last_message, "tool_calls", None)
    if not tool_calls:
        logger.debug("requires_confirmation: no tool_calls on AIMessage")
        return False

    for call in tool_calls:
        name, args = _call_name_and_args(call)
        if tool_call_requires_confirmation(name, args):
            logger.debug("requires_confirmation: tool %r requires confirmation", name)
            return True

    logger.debug("requires_confirmation: no destructive tool calls found")
    return False


def format_confirmation_request(state: dict[str, Any]) -> dict[str, Any]:
    """Build a JSON payload describing which tool calls need user approval.

    The returned dictionary is suitable for embedding in an IPC
    :class:`~agent_host.contracts.types.ipc_messages.SystemMessage` to
    present a confirmation dialog to the frontend.

    Parameters
    ----------
    state:
        The current ``AgentState`` dictionary.

    Returns
    -------
    dict[str, Any]
        A dictionary with the following structure::

            {
                "event": "confirmation_required",
                "request_id": "<request_id>",
                "pending_tools": [
                    {
                        "name": "<tool_name>",
                        "arguments": { ... },
                        "reason": "Destructive operation: <detail>"
                    },
                    ...
                ]
            }

        If no destructive tool calls are found the ``"pending_tools"``
        list will be empty.
    """
    request_id = state.get("request_id", "")
    pending_tools: list[dict[str, Any]] = []

    messages = state.get("messages")
    if not messages:
        return {
            "event": "confirmation_required",
            "request_id": request_id,
            "pending_tools": pending_tools,
        }

    last_message = messages[-1]
    if not isinstance(last_message, AIMessage):
        return {
            "event": "confirmation_required",
            "request_id": request_id,
            "pending_tools": pending_tools,
        }

    tool_calls = getattr(last_message, "tool_calls", None) or []
    for call in tool_calls:
        name, args = _call_name_and_args(call)
        reason_parts = confirmation_reasons(name, args)
        if reason_parts:
            pending_tools.append({
                "name": name,
                "arguments": args if isinstance(args, dict) else {},
                "reason": "; ".join(reason_parts),
            })

    logger.debug(
        "format_confirmation_request: %d pending destructive tool(s) for request %s",
        len(pending_tools),
        request_id,
    )

    return {
        "event": "confirmation_required",
        "request_id": request_id,
        "pending_tools": pending_tools,
    }
