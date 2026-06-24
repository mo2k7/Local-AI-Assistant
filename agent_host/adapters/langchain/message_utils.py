"""Message conversion utilities between LangChain and project IPC formats.

Provides bidirectional mapping between the project's role-based message
representation (used in IPC and session history) and LangChain's typed
message classes (``HumanMessage``, ``AIMessage``, etc.).  Also includes
helpers for extracting tool calls from AI responses and constructing
tool result messages.
"""

from __future__ import annotations

import logging
from collections.abc import Sequence
from typing import Any

from langchain_core.messages import (
    AIMessage,
    BaseMessage,
    HumanMessage,
    SystemMessage,
    ToolMessage,
)

logger = logging.getLogger(__name__)


# -------------------------------------------------------------------------
# Role string -> LangChain message
# -------------------------------------------------------------------------


def ipc_role_to_langchain(role: str, content: str) -> BaseMessage:
    """Convert an IPC role string and content body to a LangChain message.

    Parameters
    ----------
    role:
        One of ``"user"``, ``"model"``, ``"assistant"``, ``"system"``,
        or ``"tool"``.  Unknown roles fall back to ``HumanMessage``.
    content:
        The textual content of the message.  ``None`` is normalised to
        an empty string.

    Returns
    -------
    BaseMessage
        The corresponding LangChain message instance.
    """
    safe_content = content if content is not None else ""
    normalised_role = (role or "").strip().lower()

    if normalised_role == "user":
        return HumanMessage(content=safe_content)

    if normalised_role in ("model", "assistant"):
        return AIMessage(content=safe_content)

    if normalised_role == "system":
        return SystemMessage(content=safe_content)

    if normalised_role == "tool":
        # ToolMessage requires a tool_call_id.  When converting from IPC
        # history where no id is available we supply an empty string so
        # the object remains valid.
        return ToolMessage(content=safe_content, tool_call_id="")

    logger.warning(
        "Unknown IPC role %r — falling back to HumanMessage",
        role,
    )
    return HumanMessage(content=safe_content)


# -------------------------------------------------------------------------
# Session history tuples -> LangChain messages
# -------------------------------------------------------------------------


def session_history_to_langchain(
    turns: Sequence[tuple[str, str]],
) -> list[BaseMessage]:
    """Convert a sequence of ``(role, content)`` tuples to LangChain messages.

    Empty-content turns are silently dropped since they carry no
    semantic information and some LLM backends reject zero-length
    content.

    Parameters
    ----------
    turns:
        Ordered conversation turns as ``(role, content)`` pairs — the
        format used by ``MemoryContextBundle.recent_turns`` and
        ``MemoryContextBundle.historical_turns``.

    Returns
    -------
    list[BaseMessage]
        LangChain message objects preserving the original turn order.
    """
    messages: list[BaseMessage] = []
    for role, content in turns:
        if not content:
            continue
        messages.append(ipc_role_to_langchain(role, content))
    return messages


# -------------------------------------------------------------------------
# LangChain AI response -> plain text
# -------------------------------------------------------------------------


def langchain_to_ipc_content(message: AIMessage) -> str:
    """Extract plain-text content from an ``AIMessage``.

    The ``content`` attribute of an ``AIMessage`` can be:

    * A plain ``str`` — returned directly.
    * A ``list`` of content parts (multi-modal / multi-part responses)
      — text parts are extracted and joined with newlines.
    * Something else entirely — converted with ``str()`` as a last
      resort.

    Parameters
    ----------
    message:
        The AI response message to extract text from.

    Returns
    -------
    str
        The extracted textual content, possibly empty.
    """
    raw = message.content

    # Fast path: simple string content
    if isinstance(raw, str):
        return raw

    # Multi-part content list (common with Gemini responses)
    if isinstance(raw, list):
        text_parts: list[str] = []
        for part in raw:
            if isinstance(part, str):
                text_parts.append(part)
            elif isinstance(part, dict):
                # Standard multi-modal dict format: {"type": "text", "text": "..."}
                part_type = part.get("type")
                if part_type == "text":
                    text_value = part.get("text", "")
                    if text_value:
                        text_parts.append(str(text_value))
            # Skip non-text parts (images, etc.) silently
        return "\n".join(text_parts)

    # Fallback: stringify whatever we got
    logger.warning(
        "Unexpected AIMessage.content type %s — stringifying",
        type(raw).__name__,
    )
    return str(raw) if raw is not None else ""


# -------------------------------------------------------------------------
# Tool call extraction
# -------------------------------------------------------------------------


def extract_tool_calls_from_ai_message(
    message: AIMessage,
) -> list[dict[str, Any]]:
    """Extract normalised tool call descriptors from an ``AIMessage``.

    Parameters
    ----------
    message:
        The AI response that may contain tool/function calls.

    Returns
    -------
    list[dict[str, Any]]
        A list of dicts with keys ``"name"``, ``"arguments"``, and
        ``"id"``.  Returns an empty list when no tool calls are present.
    """
    tool_calls = getattr(message, "tool_calls", None)
    if not tool_calls:
        return []

    results: list[dict[str, Any]] = []
    for call in tool_calls:
        name = call.get("name", "") if isinstance(call, dict) else getattr(call, "name", "")
        args = call.get("args", {}) if isinstance(call, dict) else getattr(call, "args", {})
        call_id = call.get("id", "") if isinstance(call, dict) else getattr(call, "id", "")

        results.append(
            {
                "name": name or "",
                "arguments": args if isinstance(args, dict) else {},
                "id": call_id or "",
            }
        )

    return results


# -------------------------------------------------------------------------
# Tool result message construction
# -------------------------------------------------------------------------


def build_tool_message(tool_call_id: str, content: str) -> ToolMessage:
    """Construct a ``ToolMessage`` carrying a tool execution result.

    Parameters
    ----------
    tool_call_id:
        The identifier of the tool call this result corresponds to.
        Must match the ``id`` from the originating AI tool call.
    content:
        The string result returned by the tool execution.  ``None`` is
        normalised to an empty string.

    Returns
    -------
    ToolMessage
        A LangChain ``ToolMessage`` ready for inclusion in the
        conversation history.
    """
    safe_content = content if content is not None else ""
    safe_id = tool_call_id if tool_call_id is not None else ""
    return ToolMessage(content=safe_content, tool_call_id=safe_id)
