"""Missing audit keys stop composition with a configuration error, before any listener/model."""

from types import SimpleNamespace

import pytest

from agent_host import main as entry
from agent_host.memory.keychain import KeychainError


@pytest.fixture
def config(tmp_path, monkeypatch):
    settings = SimpleNamespace(
        audit_log_path=tmp_path / "audit.log", model_name="fixture-model",
        schemas_dir=tmp_path / "schemas", memory_root=tmp_path / "memory",
        allowed_roots=[tmp_path], search_scan_limit=500,
    )

    def missing():
        raise KeychainError("fixture key unavailable")

    def forbidden(*args, **kwargs):
        pytest.fail("Audit failure must stop before external runtime composition")

    monkeypatch.setattr("agent_host.memory.keychain.get_or_create_master_key", missing)
    monkeypatch.setattr(entry, "GeminiClient", forbidden)
    monkeypatch.setattr("agent_host.ipc.server.IPCServer", forbidden)
    return settings


@pytest.mark.asyncio
async def test_server_reports_key_unavailable_without_binding(config, caplog):
    assert await entry.run_server(config) == entry.EXIT_CONFIG_ERROR
    assert "Audit logging initialization failed" in caplog.text
    assert not config.audit_log_path.exists()


def test_cli_reports_key_unavailable_without_model_or_tool_execution(config, monkeypatch, capsys):
    monkeypatch.setattr(entry, "consume_api_key_from_stdin", lambda: None)
    monkeypatch.setattr(entry, "load_dotenv", lambda: None)
    monkeypatch.setattr(entry, "setup_logging", lambda _: None)
    monkeypatch.setattr(entry.Config, "from_env", lambda: config)
    monkeypatch.setattr(entry, "SchemaValidator", lambda _: SimpleNamespace(
        get_all_tools_for_gemini=lambda: [{"name": "fixture"}],
    ))
    monkeypatch.setattr(entry, "run_preflight_migration", lambda _: SimpleNamespace(
        already_migrated=True, marker_path=config.memory_root / "fixture-marker",
    ))
    monkeypatch.setattr(entry, "MemoryManager", lambda _: object())
    monkeypatch.setattr("agent_host.adapters.tools.files.FilesPlugin", lambda **_: object())
    monkeypatch.setattr("agent_host.adapters.tools.browse_web.BrowseWebPlugin", lambda **_: object())
    monkeypatch.setattr(entry, "ToolExecutor", lambda **_: object())
    assert entry.main(["fixture prompt", "--no-color"]) == entry.EXIT_CONFIG_ERROR
    output = capsys.readouterr()
    assert "Audit logging initialization failed" in output.err + output.out
    assert not config.audit_log_path.exists()
