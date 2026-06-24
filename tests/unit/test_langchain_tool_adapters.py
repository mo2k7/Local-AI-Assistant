"""Tests for LangChain synchronous tool adapters.

Covers ``_build_pydantic_model`` (JSON Schema -> Pydantic v2 model) and
``LangChainToolAdapter`` (sync ToolPlugin -> LangChain BaseTool wrapper).
"""

from __future__ import annotations

import json
from typing import Any, Mapping, Optional
from unittest.mock import MagicMock, patch

import pytest
from pydantic import BaseModel

from agent_host.adapters.langchain.tools import (
    LangChainToolAdapter,
    _build_pydantic_model,
    _resolve_field_type,
)
from agent_host.contracts.types.errors import AgentError, ErrorCode
from agent_host.contracts.types.result import Failure, Success


# ---------------------------------------------------------------------------
# Fake plugin for testing
# ---------------------------------------------------------------------------


class FakePlugin:
    """Minimal ToolPlugin-compatible object for unit tests."""

    def __init__(
        self,
        name: str = "fake_tool",
        description: str = "A fake tool for testing",
        input_schema: dict[str, Any] | None = None,
        execute_result: Any = None,
    ):
        self._name = name
        self._description = description
        self._input_schema = input_schema or {"properties": {}, "required": []}
        self._execute_result = execute_result or Success({"ok": True})

    @property
    def name(self) -> str:
        return self._name

    @property
    def description(self) -> str:
        return self._description

    @property
    def input_schema(self) -> dict[str, Any]:
        return self._input_schema

    def execute(self, arguments: Mapping[str, Any]) -> Any:
        if callable(self._execute_result):
            return self._execute_result(arguments)
        return self._execute_result

    def health_check(self) -> Any:
        return Success(True)


# =========================================================================
# _build_pydantic_model tests
# =========================================================================


class TestBuildPydanticModel:
    """Tests for the JSON Schema -> Pydantic v2 model builder."""

    def test_simple_string_fields(self):
        schema = {
            "properties": {
                "query": {"type": "string", "description": "Search query"},
            },
            "required": ["query"],
        }
        model = _build_pydantic_model("TestModel", schema)
        instance = model(query="hello")
        assert instance.query == "hello"

    def test_optional_fields(self):
        schema = {
            "properties": {
                "query": {"type": "string"},
                "limit": {"type": "integer"},
            },
            "required": ["query"],
        }
        model = _build_pydantic_model("TestModel", schema)
        instance = model(query="hello")
        assert instance.query == "hello"
        assert instance.limit is None

    def test_integer_and_number_types(self):
        schema = {
            "properties": {
                "count": {"type": "integer"},
                "score": {"type": "number"},
            },
            "required": ["count", "score"],
        }
        model = _build_pydantic_model("TestModel", schema)
        instance = model(count=5, score=3.14)
        assert instance.count == 5
        assert instance.score == 3.14

    def test_boolean_type(self):
        schema = {
            "properties": {
                "verbose": {"type": "boolean"},
            },
            "required": ["verbose"],
        }
        model = _build_pydantic_model("TestModel", schema)
        instance = model(verbose=True)
        assert instance.verbose is True

    def test_array_type(self):
        schema = {
            "properties": {
                "tags": {"type": "array", "items": {"type": "string"}},
            },
            "required": ["tags"],
        }
        model = _build_pydantic_model("TestModel", schema)
        instance = model(tags=["a", "b", "c"])
        assert instance.tags == ["a", "b", "c"]

    def test_array_with_object_items(self):
        schema = {
            "properties": {
                "ops": {"type": "array", "items": {"type": "object"}},
            },
            "required": ["ops"],
        }
        model = _build_pydantic_model("TestModel", schema)
        instance = model(ops=[{"op": "move", "src": "/a"}])
        assert instance.ops == [{"op": "move", "src": "/a"}]

    def test_array_without_items(self):
        schema = {
            "properties": {
                "data": {"type": "array"},
            },
            "required": ["data"],
        }
        model = _build_pydantic_model("TestModel", schema)
        instance = model(data=[1, "two", 3.0])
        assert len(instance.data) == 3

    def test_object_type(self):
        schema = {
            "properties": {
                "metadata": {"type": "object"},
            },
            "required": ["metadata"],
        }
        model = _build_pydantic_model("TestModel", schema)
        instance = model(metadata={"key": "value"})
        assert instance.metadata == {"key": "value"}

    def test_enum_constraint(self):
        schema = {
            "properties": {
                "mode": {
                    "type": "string",
                    "enum": ["create", "update", "delete"],
                },
            },
            "required": ["mode"],
        }
        model = _build_pydantic_model("TestModel", schema)
        instance = model(mode="create")
        assert instance.mode == "create"
        # Verify enum is preserved in json_schema_extra
        field_info = model.model_fields["mode"]
        assert field_info.json_schema_extra == {"enum": ["create", "update", "delete"]}

    def test_nested_object_type(self):
        """Object fields should map to dict[str, Any]."""
        schema = {
            "properties": {
                "config": {"type": "object"},
            },
            "required": ["config"],
        }
        model = _build_pydantic_model("TestModel", schema)
        instance = model(config={"nested": {"deep": True}})
        assert instance.config["nested"]["deep"] is True

    def test_empty_schema(self):
        model = _build_pydantic_model("EmptyModel", {})
        instance = model()
        assert isinstance(instance, BaseModel)

    def test_empty_properties(self):
        model = _build_pydantic_model("EmptyModel", {"properties": {}})
        instance = model()
        assert isinstance(instance, BaseModel)

    def test_description_preserved(self):
        schema = {
            "properties": {
                "query": {"type": "string", "description": "The search query"},
            },
            "required": ["query"],
        }
        model = _build_pydantic_model("TestModel", schema)
        field_info = model.model_fields["query"]
        assert field_info.description == "The search query"

    def test_non_dict_property_skipped(self):
        """Non-dict property schemas should be skipped with a warning."""
        schema = {
            "properties": {
                "good": {"type": "string"},
                "bad": "not a dict",
            },
            "required": ["good"],
        }
        model = _build_pydantic_model("TestModel", schema)
        assert "good" in model.model_fields
        assert "bad" not in model.model_fields

    def test_unknown_type_falls_back_to_any(self):
        schema = {
            "properties": {
                "weird": {"type": "unknown_type"},
            },
            "required": ["weird"],
        }
        model = _build_pydantic_model("TestModel", schema)
        # Should still create a valid model (field type is Any)
        instance = model(weird="anything")
        assert instance.weird == "anything"

    def test_model_class_name(self):
        model = _build_pydantic_model("MyCustomSchema", {"properties": {}})
        assert model.__name__ == "MyCustomSchema"


# =========================================================================
# _resolve_field_type tests
# =========================================================================


class TestResolveFieldType:
    def test_string_type(self):
        assert _resolve_field_type({"type": "string"}) is str

    def test_integer_type(self):
        assert _resolve_field_type({"type": "integer"}) is int

    def test_number_type(self):
        assert _resolve_field_type({"type": "number"}) is float

    def test_boolean_type(self):
        assert _resolve_field_type({"type": "boolean"}) is bool

    def test_array_with_string_items(self):
        result = _resolve_field_type({"type": "array", "items": {"type": "string"}})
        assert result == list[str]

    def test_array_with_object_items(self):
        result = _resolve_field_type({"type": "array", "items": {"type": "object"}})
        assert result == list[dict[str, Any]]

    def test_object_type(self):
        result = _resolve_field_type({"type": "object"})
        assert result == dict[str, Any]

    def test_empty_type_falls_back_to_any(self):
        result = _resolve_field_type({})
        assert result is Any


# =========================================================================
# LangChainToolAdapter tests
# =========================================================================


class TestLangChainToolAdapter:
    """Tests for the synchronous tool adapter."""

    def test_from_plugin_sets_name_and_description(self):
        plugin = FakePlugin(name="search_files", description="Search for files")
        adapter = LangChainToolAdapter.from_plugin(plugin)
        assert adapter.name == "search_files"
        assert adapter.description == "Search for files"

    def test_from_plugin_sets_args_schema(self):
        plugin = FakePlugin(
            name="search_files",
            input_schema={
                "properties": {"query": {"type": "string"}},
                "required": ["query"],
            },
        )
        adapter = LangChainToolAdapter.from_plugin(plugin)
        assert adapter.args_schema is not None
        assert issubclass(adapter.args_schema, BaseModel)
        assert "query" in adapter.args_schema.model_fields

    def test_from_plugin_fallback_name(self):
        plugin = MagicMock()
        plugin.name = ""
        plugin.description = ""
        plugin.input_schema = {}
        adapter = LangChainToolAdapter.from_plugin(plugin)
        assert adapter.name == "unknown_tool"
        assert adapter.description == "No description"

    def test_from_plugin_none_attributes(self):
        plugin = MagicMock()
        plugin.name = None
        plugin.description = None
        plugin.input_schema = None
        adapter = LangChainToolAdapter.from_plugin(plugin)
        assert adapter.name == "unknown_tool"
        assert adapter.description == "No description"

    def test_from_plugin_schema_build_failure_falls_back(self):
        """If _build_pydantic_model raises, the adapter falls back to an empty schema."""
        plugin = FakePlugin(
            name="bad_schema",
            input_schema={"properties": {"x": {"type": "string"}}},
        )
        with patch(
            "agent_host.adapters.langchain.tools._build_pydantic_model",
            side_effect=[Exception("schema fail"), _build_pydantic_model("fallback", {})],
        ):
            adapter = LangChainToolAdapter.from_plugin(plugin)
        assert adapter.args_schema is not None
        assert len(adapter.args_schema.model_fields) == 0

    def test_run_success_returns_json(self):
        plugin = FakePlugin(execute_result=Success({"matches": 3}))
        adapter = LangChainToolAdapter.from_plugin(plugin)
        result = adapter._run()
        parsed = json.loads(result)
        assert parsed == {"matches": 3}

    def test_run_success_returns_string_directly(self):
        """When Success wraps a plain string, it should be returned as-is."""
        plugin = FakePlugin(execute_result=Success("plain text result"))
        adapter = LangChainToolAdapter.from_plugin(plugin)
        result = adapter._run()
        assert result == "plain text result"

    def test_run_failure_returns_error_json(self):
        error = AgentError(
            code=ErrorCode.NOT_FOUND,
            message="File not found",
            retryable=False,
        )
        plugin = FakePlugin(execute_result=Failure(error))
        adapter = LangChainToolAdapter.from_plugin(plugin)
        result = adapter._run()
        parsed = json.loads(result)
        assert parsed["error"] is True
        assert parsed["code"] == "not_found"
        assert parsed["message"] == "File not found"
        assert parsed["retryable"] is False

    def test_run_failure_with_retryable_error(self):
        error = AgentError(
            code=ErrorCode.TIMEOUT,
            message="Request timed out",
            retryable=True,
        )
        plugin = FakePlugin(execute_result=Failure(error))
        adapter = LangChainToolAdapter.from_plugin(plugin)
        result = adapter._run()
        parsed = json.loads(result)
        assert parsed["retryable"] is True
        assert parsed["code"] == "timeout"

    def test_run_failure_with_non_agent_error(self):
        """Failure wrapping a plain string instead of AgentError."""
        plugin = FakePlugin(execute_result=Failure("something went wrong"))
        adapter = LangChainToolAdapter.from_plugin(plugin)
        result = adapter._run()
        parsed = json.loads(result)
        assert parsed["error"] is True
        assert parsed["code"] == "internal"

    def test_run_unexpected_return(self):
        """Plugin returns something that is neither Success nor Failure."""
        plugin = FakePlugin(execute_result="unexpected string")
        adapter = LangChainToolAdapter.from_plugin(plugin)
        result = adapter._run()
        parsed = json.loads(result)
        assert parsed["error"] is True
        assert "Unexpected result type" in parsed["message"]
        assert "str" in parsed["message"]

    def test_run_plugin_raises_exception(self):
        plugin = FakePlugin()
        plugin._execute_result = None

        def raise_error(args):
            raise RuntimeError("boom")

        plugin.execute = raise_error
        adapter = LangChainToolAdapter.from_plugin(plugin)
        result = adapter._run()
        parsed = json.loads(result)
        assert parsed["error"] is True
        assert parsed["code"] == "internal"
        assert "boom" in parsed["message"]

    def test_run_plugin_none(self):
        """Adapter with no plugin configured returns an error."""
        adapter = LangChainToolAdapter(name="empty", description="no plugin")
        result = adapter._run()
        parsed = json.loads(result)
        assert parsed["error"] is True
        assert parsed["message"] == "Plugin not configured"

    @pytest.mark.asyncio
    async def test_arun_delegates_to_run(self):
        plugin = FakePlugin(execute_result=Success({"async": True}))
        adapter = LangChainToolAdapter.from_plugin(plugin)
        result = await adapter._arun()
        parsed = json.loads(result)
        assert parsed == {"async": True}

    def test_run_handles_none_value(self):
        plugin = FakePlugin(execute_result=Success(None))
        adapter = LangChainToolAdapter.from_plugin(plugin)
        result = adapter._run()
        assert result == "null"

    def test_run_handles_non_serializable(self):
        """Success with a non-JSON-serializable object should use default=str."""

        class WeirdObject:
            def __str__(self):
                return "weird_repr"

        plugin = FakePlugin(execute_result=Success(WeirdObject()))
        adapter = LangChainToolAdapter.from_plugin(plugin)
        result = adapter._run()
        parsed = json.loads(result)
        assert parsed["result"] == "weird_repr"

    def test_run_handles_list_value(self):
        plugin = FakePlugin(execute_result=Success([1, 2, 3]))
        adapter = LangChainToolAdapter.from_plugin(plugin)
        result = adapter._run()
        parsed = json.loads(result)
        assert parsed == [1, 2, 3]

    def test_run_passes_kwargs_to_plugin(self):
        received_args = {}

        def capture_args(arguments):
            received_args.update(arguments)
            return Success({"ok": True})

        plugin = FakePlugin(execute_result=capture_args)
        adapter = LangChainToolAdapter.from_plugin(plugin)
        adapter._run(query="hello", limit=5)
        assert received_args == {"query": "hello", "limit": 5}

    def test_name_sanitisation_in_schema(self):
        """Plugin names with hyphens/spaces should be sanitised for the model class name."""
        plugin = FakePlugin(name="my-custom tool")
        adapter = LangChainToolAdapter.from_plugin(plugin)
        assert adapter.args_schema.__name__ == "my_custom_tool_Schema"
