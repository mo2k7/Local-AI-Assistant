"""LangChain BaseTool adapters for synchronous ToolPlugin instances.

Wraps each synchronous ``ToolPlugin`` (search_files, browse_web,
read_document, planner, plan_ops, apply_ops, open_item, create_directory)
as a LangChain ``BaseTool`` so it can be used inside a LangGraph agent
graph without modifying the existing plugin implementations.

The key conversion happens in ``_build_pydantic_model``, which translates
the JSON Schema dicts returned by ``plugin.input_schema`` into Pydantic v2
``BaseModel`` subclasses that LangChain expects as ``args_schema``.
"""

from __future__ import annotations

import asyncio
import json
import logging
from typing import Any, Optional, Type

from langchain_core.tools import BaseTool
from pydantic import BaseModel, ConfigDict, Field

from agent_host.contracts.types.result import Failure, Success

logger = logging.getLogger(__name__)


def _dumps_success_value(value: Any) -> str:
    """JSON-encode a ``Success`` value for the model.

    Native JSON values are encoded as-is.  Containers holding non-native
    leaves (e.g. ``Path``) keep their shape and stringify those leaves.  Any
    other top-level object is wrapped as ``{"result": str(value)}``.
    """
    try:
        return json.dumps(value)
    except (TypeError, ValueError):
        pass
    if isinstance(value, (dict, list, tuple)):
        try:
            return json.dumps(value, default=str)
        except (TypeError, ValueError) as exc:
            logger.warning("Failed to serialise Success value: %s", exc)
    return json.dumps({"result": str(value)}, default=str)


# ---------------------------------------------------------------------------
# JSON Schema -> Pydantic model builder
# ---------------------------------------------------------------------------

_JSON_TYPE_MAP: dict[str, type] = {
    "string": str,
    "integer": int,
    "number": float,
    "boolean": bool,
}


def _resolve_field_type(prop_schema: dict[str, Any]) -> type:
    """Map a single JSON Schema property definition to a Python type.

    Handles primitive types, arrays, nested objects, and enum constraints.
    Falls back to ``Any`` for unrecognised schemas.
    """
    json_type = prop_schema.get("type", "")

    # --- Primitive types ---
    if json_type in _JSON_TYPE_MAP:
        return _JSON_TYPE_MAP[json_type]

    # --- Array type ---
    if json_type == "array":
        items_schema = prop_schema.get("items")
        if isinstance(items_schema, dict):
            inner_type = items_schema.get("type", "")
            if inner_type == "object":
                # Nested object inside array — use generic dict
                return list[dict[str, Any]]  # type: ignore[return-value]
            element_type = _JSON_TYPE_MAP.get(inner_type, Any)
            return list[element_type]  # type: ignore[return-value]
        return list[Any]  # type: ignore[return-value]

    # --- Nested object type ---
    if json_type == "object":
        return dict[str, Any]  # type: ignore[return-value]

    # --- Fallback ---
    return Any  # type: ignore[return-value]


def _build_pydantic_model(name: str, schema: dict[str, Any]) -> Type[BaseModel]:
    """Dynamically build a Pydantic v2 BaseModel from a JSON Schema dict.

    Parameters
    ----------
    name:
        Class name for the generated model (typically the tool name).
    schema:
        A JSON Schema dict as returned by ``ToolPlugin.input_schema``.
        Expected top-level keys: ``properties``, ``required`` (optional).

    Returns
    -------
    Type[BaseModel]
        A Pydantic v2 model class whose fields mirror the schema.

    The builder handles:
    - ``string``, ``integer``, ``number``, ``boolean`` primitives
    - ``array`` with typed items (including nested objects)
    - ``object`` (mapped to ``dict[str, Any]``)
    - ``required`` vs optional fields (optional fields default to ``None``)
    - ``enum`` constraints (encoded in the ``Field`` ``json_schema_extra``)
    - ``description`` on each field
    """
    properties: dict[str, Any] = schema.get("properties", {})
    required_fields: set[str] = set(schema.get("required", []))
    field_definitions: dict[str, Any] = {}

    for field_name, prop_schema in properties.items():
        if not isinstance(prop_schema, dict):
            logger.warning(
                "Skipping non-dict property schema for field %r in model %r",
                field_name,
                name,
            )
            continue

        field_type = _resolve_field_type(prop_schema)
        description = prop_schema.get("description", "")
        enum_values = prop_schema.get("enum")

        # Build Field kwargs
        field_kwargs: dict[str, Any] = {}
        if description:
            field_kwargs["description"] = description
        if enum_values is not None and isinstance(enum_values, list):
            field_kwargs["json_schema_extra"] = {"enum": enum_values}

        if field_name in required_fields:
            # Required field — no default value
            if field_kwargs:
                field_definitions[field_name] = (field_type, Field(**field_kwargs))
            else:
                field_definitions[field_name] = (field_type, Field())
        else:
            # Optional field — defaults to None
            optional_type = Optional[field_type]  # type: ignore[valid-type]
            field_kwargs["default"] = None
            field_definitions[field_name] = (optional_type, Field(**field_kwargs))

    # Dynamically create the model class using create_model-style approach
    # via __init_subclass__-free namespace construction.
    namespace: dict[str, Any] = {
        "__annotations__": {},
        "model_config": ConfigDict(arbitrary_types_allowed=True),
    }
    for field_name, (ftype, finfo) in field_definitions.items():
        namespace["__annotations__"][field_name] = ftype
        namespace[field_name] = finfo

    model_cls = type(name, (BaseModel,), namespace)
    return model_cls  # type: ignore[return-value]


# ---------------------------------------------------------------------------
# Sync tool adapter
# ---------------------------------------------------------------------------


class LangChainToolAdapter(BaseTool):
    """LangChain ``BaseTool`` wrapper around a synchronous ``ToolPlugin``.

    Delegates ``_run`` to the plugin's ``execute`` method and serialises
    the ``Success``/``Failure`` result as JSON so that LangChain (and the
    LLM) always receives a plain string output.

    Use the ``from_plugin`` classmethod to construct an adapter with the
    correct ``name``, ``description``, and ``args_schema`` derived from
    the plugin's ``input_schema``.
    """

    model_config = ConfigDict(arbitrary_types_allowed=True)

    name: str = ""
    description: str = ""
    plugin: Any = None

    @classmethod
    def from_plugin(cls, plugin: Any) -> LangChainToolAdapter:
        """Create a LangChainToolAdapter from a ``ToolPlugin`` instance.

        Reads the plugin's ``name``, ``description``, and ``input_schema``
        to populate the LangChain tool metadata and dynamically build the
        Pydantic ``args_schema``.

        Parameters
        ----------
        plugin:
            An object implementing the ``ToolPlugin`` protocol.

        Returns
        -------
        LangChainToolAdapter
            A fully configured LangChain tool.
        """
        plugin_name = getattr(plugin, "name", "") or "unknown_tool"
        plugin_description = getattr(plugin, "description", "") or "No description"
        input_schema = getattr(plugin, "input_schema", None) or {}

        # Sanitise the name for use as a Pydantic model class name
        model_name = plugin_name.replace("-", "_").replace(" ", "_") + "_Schema"

        try:
            args_model = _build_pydantic_model(model_name, input_schema)
        except Exception:
            logger.exception(
                "Failed to build args_schema for plugin %r; falling back to empty model",
                plugin_name,
            )
            args_model = _build_pydantic_model(model_name, {})

        instance = cls(
            name=plugin_name,
            description=plugin_description,
            plugin=plugin,
        )
        # Set args_schema after construction since BaseTool expects it
        # as a class-level attribute.  This is safe for per-instance overrides.
        instance.args_schema = args_model  # type: ignore[assignment]
        return instance

    def _run(self, **kwargs: Any) -> str:
        """Execute the wrapped plugin synchronously.

        Calls ``plugin.execute(kwargs)`` and converts the result:
        - ``Success`` -> JSON string of the success value
        - ``Failure`` -> JSON string with error details

        Returns
        -------
        str
            JSON-serialised result.
        """
        if self.plugin is None:
            return json.dumps(
                {"error": True, "code": "internal", "message": "Plugin not configured", "retryable": False},
                default=str,
            )

        try:
            result = self.plugin.execute(kwargs)
        except Exception as exc:
            logger.exception("Plugin %r raised an unexpected exception", self.name)
            return json.dumps(
                {"error": True, "code": "internal", "message": str(exc), "retryable": False},
                default=str,
            )

        return self._serialise_result(result)

    async def _arun(self, **kwargs: Any) -> str:
        """Execute the wrapped plugin asynchronously by deferring to a thread.

        Runs the synchronous ``_run`` method via ``asyncio.to_thread`` so
        that the event loop is not blocked by potentially long-running
        plugin operations (file I/O, network calls, subprocess execution).

        Returns
        -------
        str
            JSON-serialised result.
        """
        return await asyncio.to_thread(self._run, **kwargs)

    # ------------------------------------------------------------------
    # Internal helpers
    # ------------------------------------------------------------------

    @staticmethod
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
            return _dumps_success_value(value)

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

        # Unexpected result type — treat as an internal error
        logger.warning("Unexpected result type from plugin: %s", type(result).__name__)
        return json.dumps(
            {"error": True, "code": "internal", "message": f"Unexpected result type: {type(result).__name__}", "retryable": False},
            default=str,
        )
