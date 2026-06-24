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

DESTRUCTIVE_TOOLS: frozenset[str] = frozenset({"apply_ops"})
"""Tool names that always require user confirmation before execution."""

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


def requires_confirmation(state: dict[str, Any]) -> bool:
    """Check whether the pending tool call(s) in state need user approval.

    Inspects the last ``AIMessage`` in ``state["messages"]`` for tool
    calls.  Returns ``True`` if any of the following conditions hold:

    1. The tool name is a member of :data:`DESTRUCTIVE_TOOLS`.
    2. The tool call arguments contain an ``"action"`` whose value is a
       member of :data:`DESTRUCTIVE_OPS`.

    Parameters
    ----------
    state:
        The current ``AgentState`` dictionary.  Must contain a
        ``"messages"`` key with at least one :class:`AIMessage`.

    Returns
    -------
    bool
        ``True`` when user confirmation should be requested before the
        tool is executed.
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
        name: str = ""
        args: dict[str, Any] = {}

        if isinstance(call, dict):
            name = call.get("name", "")
            args = call.get("args", {})
        else:
            name = getattr(call, "name", "")
            args = getattr(call, "args", {})

        if not isinstance(args, dict):
            args = {}

        # Check 1: tool name is inherently destructive
        if name in DESTRUCTIVE_TOOLS:
            logger.debug(
                "requires_confirmation: tool %r is in DESTRUCTIVE_TOOLS",
                name,
            )
            return True

        # Check 2: the 'action' argument names a destructive operation
        action_value = args.get("action", "")
        if isinstance(action_value, str) and action_value.lower() in DESTRUCTIVE_OPS:
            logger.debug(
                "requires_confirmation: tool %r has destructive action %r",
                name,
                action_value,
            )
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
        name: str = ""
        args: dict[str, Any] = {}

        if isinstance(call, dict):
            name = call.get("name", "")
            args = call.get("args", {})
        else:
            name = getattr(call, "name", "")
            args = getattr(call, "args", {})

        if not isinstance(args, dict):
            args = {}

        reason_parts: list[str] = []

        if name in DESTRUCTIVE_TOOLS:
            reason_parts.append(f"Tool '{name}' is classified as destructive")

        action_value = args.get("action", "")
        if isinstance(action_value, str) and action_value.lower() in DESTRUCTIVE_OPS:
            reason_parts.append(
                f"Action '{action_value}' is a destructive operation"
            )

        if reason_parts:
            pending_tools.append({
                "name": name,
                "arguments": args,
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
