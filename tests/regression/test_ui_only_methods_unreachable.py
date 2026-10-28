"""D-21 / X-9: UI-only IPC methods never become model tools or device-proxy calls.

Later phases extend UI_ONLY_METHODS and docs/redesign-protocol.md section 6 together.
"""

import ast
import json
import re
from pathlib import Path

import pytest

from agent_host.composition import _build_async_plugins, _build_strict_tool_executor
from agent_host.computer_use.actions import ACTION_NAMES
from agent_host.config import Config
from agent_host.schema_validator import SchemaNotFoundError, SchemaValidator
from agent_host.system_prompt import build_system_prompt

ROOT = Path(__file__).resolve().parents[2]
UI_ONLY_METHODS: tuple[str, ...] = (
    "permissions.*", "rules.*", "folders.*", "task.*", "files.undo", "files.plan_update",
    "plan.approve", "prompt.steer", "prompt.pause", "prompt.resume",
    "shell.rerun", "shell.history", "privacy.*", "history.*", "audit.status", "owner_auth.*",
    "tool.confirm", "shell.allow_list", "shell.allow_remove",
    # Session 3 (docs/mission-protocol.md)
    "layout.*", "mission.*", "spend.*", "bestof.*", "run.compare", "run.report",
    # Session 2 (docs/skills-inbox-protocol.md)
    "skill.*", "inbox.*", "run.background",
    # Session 6 (docs/usage-protocol.md)
    "usage.*", "model.warm", "prompt.prepare",
    # Session 7 (docs/memory-architecture/protocol.md)
    "context.*", "arch.*", "knowledge.*",
)
_D21_REQUIRED = frozenset({
    "permissions.*", "rules.*", "folders.*", "task.*", "files.undo", "files.plan_update",
    "plan.approve", "prompt.steer", "prompt.pause", "prompt.resume", "shell.rerun",
    "shell.history", "privacy.*", "history.*", "audit.status", "owner_auth.*",
})
_FAMILY_SAMPLES = ("list", "get", "set", "add", "remove", "restore", "update", "reset",
                   "set_mode", "receipt", "delete_all", "challenge", "register")
_METHOD_RE = re.compile(r"^[a-z_]+(\.[a-z_]+|\.\*)$")


def is_ui_only(name: str) -> bool:
    for entry in UI_ONLY_METHODS:
        if entry.endswith(".*") and name.startswith(entry[:-1]):
            return True
        if name == entry:
            return True
    return False


def concrete_names() -> list[str]:
    out: list[str] = []
    for entry in UI_ONLY_METHODS:
        out += [entry[:-1] + s for s in _FAMILY_SAMPLES] if entry.endswith(".*") else [entry]
    return out


def test_constant_is_well_formed():
    assert all(_METHOD_RE.fullmatch(name) for name in UI_ONLY_METHODS)
    assert len(UI_ONLY_METHODS) == len(set(UI_ONLY_METHODS))
    assert set(UI_ONLY_METHODS) >= _D21_REQUIRED


def test_no_model_function_declaration_is_ui_only(schemas_dir):
    tools = SchemaValidator(schemas_dir).get_all_tools_for_gemini()
    assert tools
    assert all(not is_ui_only(tool["name"]) and "." not in tool["name"] for tool in tools)


def test_no_schema_id_or_title_is_ui_only(schemas_dir):
    paths = list(schemas_dir.glob("*.json"))
    assert paths
    for path in paths:
        schema = json.loads(path.read_text())
        for key in ("$id", "title"):
            assert isinstance(schema[key], str) and not is_ui_only(schema[key]), (path, key)


def test_request_permission_tool_enum_names_model_tools_only(schemas_dir):
    tools = SchemaValidator(schemas_dir).get_all_tools_for_gemini()
    schema = json.loads((schemas_dir / "request_permission.json").read_text())
    allowed = schema["properties"]["tool"]["enum"]
    assert allowed and set(allowed) <= {tool["name"] for tool in tools}
    assert not any(is_ui_only(name) for name in allowed)


@pytest.mark.parametrize("name", concrete_names())
def test_validator_rejects_ui_only_names(schemas_dir, name):
    with pytest.raises(SchemaNotFoundError):
        SchemaValidator(schemas_dir).validate_tool_call(name, {})


def test_system_prompt_never_names_a_ui_only_method(schemas_dir):
    prompt = build_system_prompt(SchemaValidator(schemas_dir).get_all_tools_for_gemini())
    for entry in UI_ONLY_METHODS:
        suffix = re.escape(entry[:-1]) + "[a-z_]+" if entry.endswith(".*") else re.escape(entry)
        assert re.search(r"(?<![\w.])" + suffix + r"(?![\w])", prompt) is None, entry


def test_no_plugin_name_is_ui_only(tmp_path):
    config = Config(gemini_api_key="test", allowed_roots=[tmp_path],
                    memory_root=tmp_path / "state/memory", audit_log_path=tmp_path / "audit/log")
    executor, _ = _build_strict_tool_executor(config, event_bus=None)
    names = set(executor.list_plugins()) | set(_build_async_plugins())
    assert names and not any(is_ui_only(name) or "." in name for name in names)


def test_computer_use_actions_are_not_ui_only():
    assert ACTION_NAMES and not any(is_ui_only(name) or "." in name for name in ACTION_NAMES)


def test_model_callable_names_never_collide_with_ipc_handlers(schemas_dir):
    names = set()
    for name in ("main.py", "composition.py"):
        tree = ast.parse((ROOT / "agent_host" / name).read_text())
        for node in ast.walk(tree):
            if (isinstance(node, ast.Call) and isinstance(node.func, ast.Attribute)
                    and node.func.attr == "register_handler" and node.args
                    and isinstance(node.args[0], ast.Constant)
                    and isinstance(node.args[0].value, str)):
                names.add(node.args[0].value)
    tree = ast.parse((ROOT / "agent_host/ipc/server.py").read_text())
    feature_method = next(node for node in ast.walk(tree)
                          if isinstance(node, ast.FunctionDef) and node.name == "_auth_feature_list")
    base = next(node.value for node in ast.walk(feature_method)
                if isinstance(node, ast.Assign) and any(
                    isinstance(target, ast.Name) and target.id == "base_features"
                    for target in node.targets))
    assert isinstance(base, ast.Set)
    names.update(node.value for node in base.elts if isinstance(node, ast.Constant))
    assert names and "tool.confirm" in names and "auth.hello" in names
    tools = {tool["name"] for tool in SchemaValidator(schemas_dir).get_all_tools_for_gemini()}
    assert not names.intersection(tools | set(ACTION_NAMES))


def test_schema_validation_precedes_device_proxy():
    source = (ROOT / "agent_host/core/orchestrator.py").read_text()
    assert source.index("self._validator.validate_tool_call(tool_call.name") < source.index(
        "tool_call.name in _device_supported")
