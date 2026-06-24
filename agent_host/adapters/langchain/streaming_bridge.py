"""LangGraph astream_events-to-IPC WebSocket streaming bridge.

Translates the async event stream produced by ``graph.astream_events(version="v2")``
into the existing IPC message protocol consumed by the SwiftUI frontend.  This
allows the frontend to remain completely unchanged while the backend migrates
from manual orchestration to a LangGraph StateGraph.

Event translation mapping
-------------------------
+---------------------------+-----------------------------------------------+
| LangGraph event           | IPC message(s) sent                           |
+===========================+===============================================+
| on_chain_start            | StatusUpdate.thinking / .planning              |
|   (entry_node)            |                                               |
+---------------------------+-----------------------------------------------+
| on_chat_model_start       | StatusUpdate.streaming                         |
+---------------------------+-----------------------------------------------+
| on_chat_model_stream      | StreamChunk.chunk (per text delta)             |
+---------------------------+-----------------------------------------------+
| on_chat_model_end         | StreamChunk.final                              |
+---------------------------+-----------------------------------------------+
| on_tool_start             | ToolCallNotification.executing +               |
|                           | StatusUpdate.calling_tool                      |
+---------------------------+-----------------------------------------------+
| on_tool_end               | ToolCallNotification.success / .failed +       |
|                           | StatusUpdate.thinking (when depth returns to 0)|
+---------------------------+-----------------------------------------------+
| on_chain_end              | StatusUpdate.complete (final_response node)    |
|   (final_response)        |                                               |
+---------------------------+-----------------------------------------------+
"""

from __future__ import annotations

import asyncio
import logging
from typing import Any, AsyncIterator

from agent_host.contracts.types.ipc_messages import (
    ErrorMessage,
    StatusUpdate,
    StreamChunk,
    ToolCallNotification,
)

logger = logging.getLogger(__name__)


class IPCStreamingBridge:
    """Consumes LangGraph ``astream_events`` and forwards IPC messages to the frontend.

    This bridge sits between the LangGraph execution engine and the IPC
    transport layer.  It processes every event yielded by
    ``graph.astream_events(version="v2")``, maps each event to the
    appropriate IPC message type, and dispatches it through the
    ``IPCBridge`` so the SwiftUI client receives a stream of status
    updates, text chunks, and tool call notifications that are
    indistinguishable from those sent by the legacy orchestrator.
    """

    def __init__(
        self,
        ipc_bridge: Any,
        client: Any,
        request_id: str,
        stream_animation_style: str = "wave_reveal",
    ) -> None:
        """Initialise the streaming bridge.

        Args:
            ipc_bridge: The ``IPCBridge`` instance used to deliver messages
                to the connected client.
            client: The ``ClientConnection`` handle identifying the target
                WebSocket connection.
            request_id: Unique identifier for the current request.  Every
                outgoing IPC message will carry this ID so the frontend can
                correlate responses to the originating request.
            stream_animation_style: Hint for frontend animation behaviour.
                Currently unused by the bridge itself but stored for
                potential future use by downstream consumers.
        """
        self._ipc_bridge = ipc_bridge
        self._client = client
        self._request_id = request_id
        self._stream_animation_style = stream_animation_style

        # Internal mutable state
        self._streaming_started: bool = False
        self._accumulated_text: str = ""
        self._tool_call_depth: int = 0
        self._events_processed: int = 0
        self._last_status: str = ""

        # Track the most recent tool info for use by on_tool_end, because
        # on_tool_end events do not always carry the full tool name/args.
        self._current_tool_name: str = ""
        self._current_tool_args: dict[str, Any] = {}

    # ------------------------------------------------------------------
    # Public properties
    # ------------------------------------------------------------------

    @property
    def accumulated_text(self) -> str:
        """Return the full response text accumulated from all stream chunks.

        After ``consume_events`` completes, callers can use this to persist
        the assistant reply in the interaction history without having to
        reconstruct it from individual chunks.
        """
        return self._accumulated_text

    # ------------------------------------------------------------------
    # Primary entry point
    # ------------------------------------------------------------------

    async def consume_events(
        self, event_stream: AsyncIterator[dict[str, Any]]
    ) -> str:
        """Process every event from the LangGraph stream and forward IPC messages.

        Iterates over the async event stream, dispatching each recognised
        event type to its dedicated handler.  Unrecognised events are logged
        at DEBUG level and silently skipped.

        Args:
            event_stream: The async iterator produced by
                ``graph.astream_events(input, config, version="v2")``.

        Returns:
            The accumulated response text gathered from all
            ``on_chat_model_stream`` events.

        Raises:
            asyncio.CancelledError: Re-raised after logging if the stream
                is cancelled externally (no error message is sent to the
                frontend in this case).
            Exception: Any other exception is logged, an
                ``ErrorMessage.internal_error`` is sent to the frontend,
                and the exception is re-raised.
        """
        try:
            async for event in event_stream:
                self._events_processed += 1
                event_type: str = event.get("event", "")
                event_name: str = event.get("name", "")
                event_data: dict[str, Any] = event.get("data", {})

                logger.debug(
                    "LangGraph event #%d: type=%s name=%s",
                    self._events_processed,
                    event_type,
                    event_name,
                )

                if event_type == "on_chain_start":
                    await self._handle_chain_start(event_name, event_data)
                elif event_type == "on_chat_model_start":
                    await self._handle_chat_model_start(event_name, event_data)
                elif event_type == "on_chat_model_stream":
                    await self._handle_chat_model_stream(event_name, event_data)
                elif event_type == "on_chat_model_end":
                    await self._handle_chat_model_end(event_name, event_data)
                elif event_type == "on_tool_start":
                    await self._handle_tool_start(event_name, event_data, event)
                elif event_type == "on_tool_end":
                    await self._handle_tool_end(event_name, event_data, event)
                elif event_type == "on_chain_end":
                    await self._handle_chain_end(event_name, event_data)
                else:
                    logger.debug(
                        "Skipping unhandled LangGraph event type: %s (name=%s)",
                        event_type,
                        event_name,
                    )

        except asyncio.CancelledError:
            logger.info(
                "Stream cancelled for request %s after %d events",
                self._request_id,
                self._events_processed,
            )
            raise

        except Exception:
            logger.error(
                "Error processing LangGraph event stream for request %s "
                "after %d events",
                self._request_id,
                self._events_processed,
                exc_info=True,
            )
            error_msg = ErrorMessage.internal_error(
                self._request_id,
                detail="Stream processing failed unexpectedly",
            )
            await self._send(error_msg.to_bytes())
            raise

        return self._accumulated_text

    # ------------------------------------------------------------------
    # Event handlers
    # ------------------------------------------------------------------

    async def _handle_chain_start(
        self, name: str, data: dict[str, Any]
    ) -> None:
        """Handle ``on_chain_start`` events.

        Sends a thinking or planning status depending on the node name.
        """
        if name == "entry_node":
            if self._last_status != "thinking":
                await self._send_status(StatusUpdate.thinking(self._request_id))
        elif name in ("plan_setup", "plan_generation", "plan_refinement"):
            await self._send_status(StatusUpdate.planning(self._request_id))
        else:
            # For any other chain start, send thinking if we haven't already
            if self._last_status == "":
                await self._send_status(StatusUpdate.thinking(self._request_id))

    async def _handle_chat_model_start(
        self, name: str, data: dict[str, Any]
    ) -> None:
        """Handle ``on_chat_model_start`` events.

        Transitions the frontend to streaming mode.
        """
        await self._send_status(StatusUpdate.streaming(self._request_id))
        self._streaming_started = True

    async def _handle_chat_model_stream(
        self, name: str, data: dict[str, Any]
    ) -> None:
        """Handle ``on_chat_model_stream`` events.

        Extracts text deltas from the ``AIMessageChunk`` and forwards
        each non-empty fragment as a ``StreamChunk``.
        """
        text = self._extract_chunk_text(data)
        if not text:
            return

        self._accumulated_text += text
        chunk = StreamChunk.chunk(self._request_id, text)
        await self._send(chunk.to_bytes())

    async def _handle_chat_model_end(
        self, name: str, data: dict[str, Any]
    ) -> None:
        """Handle ``on_chat_model_end`` events.

        Sends the terminal stream chunk when the model finishes generating.
        """
        if self._streaming_started:
            final = StreamChunk.final(self._request_id)
            await self._send(final.to_bytes())
            self._streaming_started = False

    async def _handle_tool_start(
        self, name: str, data: dict[str, Any], event: dict[str, Any]
    ) -> None:
        """Handle ``on_tool_start`` events.

        Sends an executing tool-call notification and a calling_tool status.
        """
        tool_name, tool_args = self._extract_tool_info(event)

        # Stash for use by the corresponding on_tool_end
        self._current_tool_name = tool_name
        self._current_tool_args = tool_args

        notification = ToolCallNotification.executing(
            self._request_id,
            name=tool_name,
            arguments=tool_args,
        )
        await self._send(notification.to_bytes())

        self._tool_call_depth += 1

        await self._send_status(
            StatusUpdate.calling_tool(self._request_id, tool_name)
        )

    async def _handle_tool_end(
        self, name: str, data: dict[str, Any], event: dict[str, Any]
    ) -> None:
        """Handle ``on_tool_end`` events.

        Sends a success or failure tool-call notification and, when all
        outstanding tool calls have completed, transitions back to thinking.
        """
        raw_output = data.get("output", "")

        # Normalise the output to a string for the notification payload
        if hasattr(raw_output, "content"):
            # ToolMessage object
            result_str = str(raw_output.content)
        elif isinstance(raw_output, str):
            result_str = raw_output
        else:
            result_str = str(raw_output)

        # Recover tool name/args -- prefer the stashed values since on_tool_end
        # events can be sparse.  Fall back to the event ``name`` field.
        tool_name = self._current_tool_name or event.get("name", "unknown_tool")
        tool_args = self._current_tool_args or {}

        if self._is_error_result(raw_output):
            notification = ToolCallNotification.failed(
                self._request_id,
                name=tool_name,
                arguments=tool_args,
                error=result_str,
            )
        else:
            notification = ToolCallNotification.success(
                self._request_id,
                name=tool_name,
                arguments=tool_args,
                result=result_str,
            )
        await self._send(notification.to_bytes())

        self._tool_call_depth = max(0, self._tool_call_depth - 1)

        if self._tool_call_depth == 0:
            await self._send_status(StatusUpdate.thinking(self._request_id))

    async def _handle_chain_end(
        self, name: str, data: dict[str, Any]
    ) -> None:
        """Handle ``on_chain_end`` events.

        Sends a complete status when the terminal graph node finishes.
        """
        if name == "final_response":
            await self._send_status(StatusUpdate.complete(self._request_id))

    # ------------------------------------------------------------------
    # Helper methods
    # ------------------------------------------------------------------

    async def _send(self, payload: bytes) -> None:
        """Deliver a serialised IPC message to the connected client.

        Delegates to ``IPCBridge.send_request_message`` with
        ``require_in_flight=False`` so that messages are delivered even when
        the bridge is used outside the normal task-tracking lifecycle (e.g.
        during graph development or testing).

        Args:
            payload: The wire-format bytes of the IPC message (produced by
                ``IPCMessage.to_bytes()``).
        """
        await self._ipc_bridge.send_request_message(
            client=self._client,
            request_id=self._request_id,
            payload=payload,
            require_in_flight=False,
        )

    async def _send_status(self, status: StatusUpdate) -> None:
        """Send a ``StatusUpdate`` and record its status value.

        Args:
            status: The status update message to send.  Its ``.id`` is
                already set to ``self._request_id`` by the factory method.
        """
        self._last_status = status.status
        await self._send(status.to_bytes())

    def _extract_chunk_text(self, data: dict[str, Any]) -> str:
        """Extract displayable text from an ``on_chat_model_stream`` event's data.

        The ``data["chunk"]`` value is an ``AIMessageChunk`` whose
        ``.content`` field may be:
        - A plain ``str`` containing the text delta.
        - A ``list`` of content-block dicts, e.g.
          ``[{"type": "text", "text": "hello"}, {"type": "tool_use", ...}]``.
        - ``None`` or an empty string for heartbeat/metadata-only chunks.

        Only text content is returned; tool-call fragments are silently
        skipped.

        Args:
            data: The ``data`` dict from the LangGraph event.

        Returns:
            The extracted text, or an empty string if no displayable text
            is present.
        """
        chunk = data.get("chunk")
        if chunk is None:
            return ""

        content = getattr(chunk, "content", None)
        if content is None:
            return ""

        if isinstance(content, str):
            return content

        if isinstance(content, list):
            parts: list[str] = []
            for block in content:
                if isinstance(block, dict) and block.get("type") == "text":
                    text_value = block.get("text", "")
                    if isinstance(text_value, str) and text_value:
                        parts.append(text_value)
                elif isinstance(block, str) and block:
                    parts.append(block)
            return "".join(parts)

        return ""

    def _extract_tool_info(self, event: dict[str, Any]) -> tuple[str, dict[str, Any]]:
        """Extract the tool name and arguments from a ``on_tool_start`` event.

        LangGraph's event format can vary depending on the tool invocation
        path.  This method checks several locations in decreasing order of
        specificity:

        1. ``event["data"]["input"]`` as a dict containing ``"name"`` and
           ``"args"``/``"arguments"`` keys.
        2. ``event["data"]["input"]`` as the raw arguments dict (with the
           tool name taken from ``event["name"]``).
        3. ``event["name"]`` alone as a fallback for the tool name.

        Args:
            event: The full LangGraph event dict.

        Returns:
            A ``(tool_name, tool_args)`` tuple.  ``tool_name`` defaults to
            ``"unknown_tool"`` and ``tool_args`` defaults to ``{}`` when
            extraction fails.
        """
        data = event.get("data", {})
        event_name = event.get("name", "unknown_tool")
        input_data = data.get("input", {})

        if isinstance(input_data, dict):
            # Case 1: input carries explicit name + args
            name = input_data.get("name", "")
            if name and isinstance(name, str):
                args = input_data.get("args", input_data.get("arguments", {}))
                if not isinstance(args, dict):
                    args = {}
                return name, args

            # Case 2: input IS the arguments dict; name comes from event
            # Exclude 'input' key itself to avoid misinterpreting the structure
            return event_name, input_data

        # Case 3: No structured input at all
        return event_name, {}

    def _is_error_result(self, result: Any) -> bool:
        """Determine whether a tool execution result represents a failure.

        Checks multiple indicators:
        - A dict with an ``"error"`` key that is truthy.
        - A ``ToolMessage`` whose ``status`` attribute equals ``"error"``.
        - A string containing a well-known error sentinel (defensive
          fallback for tools that return error descriptions as strings).

        Args:
            result: The raw tool output from ``event["data"]["output"]``.

        Returns:
            ``True`` if the result indicates failure, ``False`` otherwise.
        """
        if isinstance(result, dict):
            return bool(result.get("error"))

        if hasattr(result, "status"):
            return getattr(result, "status", None) == "error"

        if isinstance(result, str):
            # Some tools encode errors as a JSON-like string or prefixed text
            lower = result.lower()
            if lower.startswith("error:") or lower.startswith('{"error"'):
                return True

        return False
