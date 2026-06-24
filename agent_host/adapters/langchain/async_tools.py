"""LangChain BaseTool adapters for async tool plugins (notes, images, screen).

Async tool plugins in this project require per-request context objects
(``NoteToolContext``, ``ImageToolContext``, ``ScreenToolContext``) that
are not available at construction time.  In a LangGraph agent, these
contexts are threaded through via the ``config["configurable"]`` dict
that LangGraph passes to every tool invocation.

Each adapter extracts the appropriate context from the LangGraph config,
delegates to the underlying async plugin, and serialises the result as
a JSON string for the LLM.

Context keys used in ``config["configurable"]``:
- ``note_tool_ctx``   -> ``NoteToolContext`` (for manage_notes)
- ``image_tool_ctx``  -> ``ImageToolContext`` (for generate_image)
- ``screen_tool_ctx`` -> ``ScreenToolContext`` (for read_screen)
"""

from __future__ import annotations

import json
import logging
from typing import Any, Type

from langchain_core.tools import BaseTool
from pydantic import BaseModel, ConfigDict

from agent_host.contracts.types.result import Failure, Success

logger = logging.getLogger(__name__)


# ---------------------------------------------------------------------------
# Shared helpers
# ---------------------------------------------------------------------------

def _serialise_result(result: Any) -> str:
    """Convert a ``Success``/``Failure`` result to a JSON string.

    Parameters
    ----------
    result:
        A ``Success`` or ``Failure`` from the contracts result type.

    Returns
    -------
    str
        JSON-encoded string suitable for LangChain tool output.
    """
    if isinstance(result, Success):
        value = result.value
        if isinstance(value, str):
            return value
        try:
            return json.dumps(value, default=str)
        except (TypeError, ValueError) as exc:
            logger.warning("Failed to serialise Success value: %s", exc)
            return json.dumps({"result": str(value)}, default=str)

    if isinstance(result, Failure):
        error_obj = getattr(result, "error", None)
        error_code = getattr(error_obj, "code", "internal")
        error_message = getattr(error_obj, "message", str(error_obj))
        error_retryable = getattr(error_obj, "retryable", False)

        # ErrorCode is an enum; extract its value for JSON serialisation
        if hasattr(error_code, "value"):
            error_code = error_code.value

        return json.dumps(
            {
                "error": True,
                "code": str(error_code),
                "message": str(error_message),
                "retryable": bool(error_retryable),
            },
            default=str,
        )

    # Unexpected result type
    logger.warning("Unexpected result type from plugin: %s", type(result).__name__)
    return json.dumps(
        {
            "error": True,
            "code": "internal",
            "message": f"Unexpected result type: {type(result).__name__}",
            "retryable": False,
        },
        default=str,
    )


def _make_error_json(code: str, message: str, *, retryable: bool = False) -> str:
    """Build a JSON error string with consistent structure.

    Parameters
    ----------
    code:
        Machine-readable error code.
    message:
        Human-readable error description.
    retryable:
        Whether the caller should retry.

    Returns
    -------
    str
        JSON-encoded error payload.
    """
    return json.dumps(
        {
            "error": True,
            "code": code,
            "message": message,
            "retryable": retryable,
        },
        default=str,
    )


def _build_args_schema(plugin: Any) -> Type[BaseModel]:
    """Build a Pydantic args_schema from a plugin's ``input_schema``.

    Imports the model builder from the sync adapter module to avoid
    code duplication.

    Parameters
    ----------
    plugin:
        A plugin object with an ``input_schema`` property.

    Returns
    -------
    Type[BaseModel]
        A Pydantic v2 model for LangChain's ``args_schema``.
    """
    from agent_host.adapters.langchain.tools import _build_pydantic_model

    plugin_name = getattr(plugin, "name", "unknown") or "unknown"
    input_schema = getattr(plugin, "input_schema", None) or {}
    model_name = plugin_name.replace("-", "_").replace(" ", "_") + "_Schema"

    try:
        return _build_pydantic_model(model_name, input_schema)
    except Exception:
        logger.exception(
            "Failed to build args_schema for async plugin %r; falling back to empty model",
            plugin_name,
        )
        return _build_pydantic_model(model_name, {})


def _extract_context(kwargs: dict[str, Any], context_key: str) -> Any | None:
    """Extract a context object from the LangGraph config dict.

    LangGraph passes ``config={"configurable": {...}}`` through the
    tool invocation chain.  This helper safely navigates that structure
    to retrieve the context keyed by ``context_key``.

    Parameters
    ----------
    kwargs:
        The keyword arguments passed to the tool's ``_arun``.
    context_key:
        The key inside ``configurable`` that holds the context.

    Returns
    -------
    Any | None
        The context object, or ``None`` if not found.
    """
    config = kwargs.pop("config", None)
    if not isinstance(config, dict):
        return None
    configurable = config.get("configurable")
    if not isinstance(configurable, dict):
        return None
    return configurable.get(context_key)


# ---------------------------------------------------------------------------
# Note / Image tool adapter
# ---------------------------------------------------------------------------


class AsyncNoteToolAdapter(BaseTool):
    """LangChain ``BaseTool`` wrapper around an ``AsyncNoteToolPlugin``.

    Used for both ``manage_notes`` (which receives ``NoteToolContext``)
    and ``generate_image`` (which receives ``ImageToolContext``).  The
    adapter determines the correct context key based on the plugin name:

    - ``generate_image``  -> ``image_tool_ctx``
    - all other note tools -> ``note_tool_ctx``

    The context is extracted from ``config["configurable"]`` which
    LangGraph threads through every tool invocation.
    """

    model_config = ConfigDict(arbitrary_types_allowed=True)

    name: str = ""
    description: str = ""
    plugin: Any = None

    @classmethod
    def from_plugin(cls, plugin: Any) -> AsyncNoteToolAdapter:
        """Create an AsyncNoteToolAdapter from an async note/image plugin.

        Parameters
        ----------
        plugin:
            An object implementing the ``AsyncNoteToolPlugin`` protocol.

        Returns
        -------
        AsyncNoteToolAdapter
            A fully configured LangChain tool.
        """
        plugin_name = getattr(plugin, "name", "") or "unknown_async_tool"
        plugin_description = getattr(plugin, "description", "") or "No description"

        instance = cls(
            name=plugin_name,
            description=plugin_description,
            plugin=plugin,
        )
        instance.args_schema = _build_args_schema(plugin)  # type: ignore[assignment]
        return instance

    def _run(self, **kwargs: Any) -> str:
        """Synchronous execution is not supported for async tools.

        Raises
        ------
        NotImplementedError
            Always. Async note/image tools must be invoked via ``_arun``.
        """
        raise NotImplementedError(
            f"Tool {self.name!r} is async-only. Use _arun() or invoke in an async context."
        )

    async def _arun(self, **kwargs: Any) -> str:
        """Execute the wrapped async plugin with context from LangGraph config.

        Extracts the appropriate context (``NoteToolContext`` or
        ``ImageToolContext``) from the LangGraph ``config["configurable"]``
        dict, then delegates to ``plugin.execute(arguments, ctx=ctx)``.

        Returns
        -------
        str
            JSON-serialised result.
        """
        if self.plugin is None:
            return _make_error_json("internal", "Plugin not configured")

        # Determine context key based on plugin name
        plugin_name = getattr(self.plugin, "name", "") or self.name
        if plugin_name == "generate_image":
            context_key = "image_tool_ctx"
        else:
            context_key = "note_tool_ctx"

        ctx = _extract_context(kwargs, context_key)
        if ctx is None:
            return _make_error_json(
                "configuration",
                f"Missing required context '{context_key}' in config.configurable. "
                f"Ensure the LangGraph graph passes the context for tool {self.name!r}.",
            )

        try:
            result = await self.plugin.execute(kwargs, ctx=ctx)
        except Exception as exc:
            logger.exception("Async plugin %r raised an unexpected exception", self.name)
            return _make_error_json("internal", str(exc))

        return _serialise_result(result)


# ---------------------------------------------------------------------------
# Screen tool adapter
# ---------------------------------------------------------------------------


class AsyncScreenToolAdapter(BaseTool):
    """LangChain ``BaseTool`` wrapper around an ``AsyncScreenToolPlugin``.

    The ``read_screen`` plugin returns ``(Result, bytes | None)`` where
    the bytes are the raw screenshot image.  This adapter unwraps only
    the ``Result`` portion and serialises it as JSON.  The raw bytes are
    intentionally discarded here because they are handled by the graph
    state (e.g. attached as image content blocks in a separate channel).

    Context is extracted from ``config["configurable"]["screen_tool_ctx"]``.
    """

    model_config = ConfigDict(arbitrary_types_allowed=True)

    name: str = ""
    description: str = ""
    plugin: Any = None

    @classmethod
    def from_plugin(cls, plugin: Any) -> AsyncScreenToolAdapter:
        """Create an AsyncScreenToolAdapter from a screen capture plugin.

        Parameters
        ----------
        plugin:
            An object implementing the ``AsyncScreenToolPlugin`` protocol.

        Returns
        -------
        AsyncScreenToolAdapter
            A fully configured LangChain tool.
        """
        plugin_name = getattr(plugin, "name", "") or "read_screen"
        plugin_description = getattr(plugin, "description", "") or "Capture the screen"

        instance = cls(
            name=plugin_name,
            description=plugin_description,
            plugin=plugin,
        )
        instance.args_schema = _build_args_schema(plugin)  # type: ignore[assignment]
        return instance

    def _run(self, **kwargs: Any) -> str:
        """Synchronous execution is not supported for the screen tool.

        Raises
        ------
        NotImplementedError
            Always. The screen tool must be invoked via ``_arun``.
        """
        raise NotImplementedError(
            f"Tool {self.name!r} is async-only. Use _arun() or invoke in an async context."
        )

    async def _arun(self, **kwargs: Any) -> str:
        """Execute the screen capture plugin with context from LangGraph config.

        Extracts ``ScreenToolContext`` from
        ``config["configurable"]["screen_tool_ctx"]``, calls the plugin,
        and serialises only the ``Result`` part of the ``(Result, bytes)``
        tuple.  The image bytes are intentionally ignored here.

        Returns
        -------
        str
            JSON-serialised result (without binary image data).
        """
        if self.plugin is None:
            return _make_error_json("internal", "Plugin not configured")

        ctx = _extract_context(kwargs, "screen_tool_ctx")
        if ctx is None:
            return _make_error_json(
                "configuration",
                "Missing required context 'screen_tool_ctx' in config.configurable. "
                f"Ensure the LangGraph graph passes the context for tool {self.name!r}.",
            )

        try:
            execute_return = await self.plugin.execute(kwargs, ctx=ctx)
        except Exception as exc:
            logger.exception("Screen plugin %r raised an unexpected exception", self.name)
            return _make_error_json("internal", str(exc))

        # The screen plugin returns (Result, bytes | None).
        # Safely unpack, handling unexpected return shapes.
        if isinstance(execute_return, tuple) and len(execute_return) >= 2:
            result = execute_return[0]
            # execute_return[1] is the image bytes — intentionally discarded
        elif isinstance(execute_return, tuple) and len(execute_return) == 1:
            result = execute_return[0]
        else:
            # Unexpected shape — treat the whole thing as the result
            logger.warning(
                "Screen plugin %r returned unexpected type %s; attempting direct serialisation",
                self.name,
                type(execute_return).__name__,
            )
            result = execute_return

        return _serialise_result(result)
