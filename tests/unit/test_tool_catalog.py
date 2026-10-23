"""The executable catalog must match the intentionally supported tools."""

from pathlib import Path

from agent_host.composition import _build_async_plugins, _build_strict_tool_executor
from agent_host.config import Config
from agent_host.schema_validator import SchemaValidator


def test_generate_image_absent(tmp_path: Path, schemas_dir: Path) -> None:
    """Removed image generation must not be advertised or executable."""
    validator = SchemaValidator(schemas_dir)
    config = Config(gemini_api_key="test", allowed_roots=[tmp_path])
    executor, _ = _build_strict_tool_executor(config, event_bus=None)
    advertised = {tool["name"] for tool in validator.get_all_tools_for_gemini()}
    registered = set(executor.list_plugins()) | set(_build_async_plugins())
    assert "generate_image" not in advertised
    assert "generate_image" not in registered
