"""A-17: dotenv can supply credentials/model metadata, never launch authority."""

import os
import subprocess
import sys
from pathlib import Path

import pytest

from agent_host import config, main

# Keep the real startup entry point before the autouse isolation fixture replaces
# main.load_dotenv with a no-op. All its filesystem inputs below are synthetic.
load_environment = main.load_dotenv


@pytest.fixture
def checkout(tmp_path, monkeypatch):
    import dotenv.main

    root = tmp_path / "checkout"
    root.mkdir()
    monkeypatch.setattr(config, "_get_project_root", lambda: root)
    monkeypatch.delenv("PYTHON_DOTENV_DISABLED", raising=False)
    monkeypatch.delenv("GOOGLE_API_KEY", raising=False)
    monkeypatch.delenv("AI_AGENT_MODEL_NAME", raising=False)
    monkeypatch.chdir(root)
    # The old unrestricted parent search is represented entirely by fixtures. The
    # red run must never discover a real developer .env outside this temp tree.
    def fixture_search(*_args, **_kwargs):
        local = Path.cwd() / ".env"
        return str(local if local.exists() else tmp_path / ".env")

    monkeypatch.setattr(dotenv.main, "find_dotenv", fixture_search)
    return root


def test_dotenv_is_pinned_to_install_root(checkout, monkeypatch):
    elsewhere = checkout.parent / "elsewhere"
    elsewhere.mkdir()
    (checkout / ".env").write_text("GOOGLE_API_KEY=checkout-fixture\n")
    (elsewhere / ".env").write_text("GOOGLE_API_KEY=wrong-fixture\n")
    monkeypatch.chdir(elsewhere)
    load_environment()
    assert os.environ.get("GOOGLE_API_KEY") == "checkout-fixture"


def test_missing_install_dotenv_never_searches_ancestors(checkout):
    (checkout.parent / ".env").write_text("GOOGLE_API_KEY=ancestor-fixture\n")
    load_environment()
    assert "GOOGLE_API_KEY" not in os.environ


@pytest.mark.parametrize(("key", "value"), [
    ("AI_AGENT_ALLOWED_ROOTS", "/"), ("AI_AGENT_OWNER_AUTH_MODE", "asserted"),
    ("AI_AGENT_ALLOW_INSECURE_TLS", "1"), ("AI_AGENT_AUDIT_ENCRYPT", "0"),
    ("AI_AGENT_AUDIT_INCLUDE_PROMPT", "true"), ("AI_AGENT_REQUIRE_NO_TRAINING", "false"),
    ("AI_AGENT_IPC_HOST", "0.0.0.0"), ("AI_AGENT_IPC_AUTH_TOKEN", "injected-fixture"),
    ("AI_AGENT_MEMORY_ROOT", "/tmp/attacker"), ("PYTHONPATH", "/tmp/inject"),
    ("HOME", "/tmp/attacker"), ("AI_AGENT_FUTURE_SECURITY_OVERRIDE", "1"),
])
def test_dotenv_never_sets_security_or_unknown_keys(checkout, monkeypatch, key, value):
    monkeypatch.delenv(key, raising=False)
    (checkout / ".env").write_text(f"{key}={value}\nGOOGLE_API_KEY=fixture\n")
    load_environment()
    assert key not in os.environ
    assert os.environ["GOOGLE_API_KEY"] == "fixture"


def test_launch_security_and_stdin_key_win_over_dotenv(checkout, monkeypatch):
    monkeypatch.setenv("AI_AGENT_ALLOWED_ROOTS", str(checkout / "owner-documents"))
    monkeypatch.setenv("GOOGLE_API_KEY", "stdin-fixture")
    (checkout / ".env").write_text("AI_AGENT_ALLOWED_ROOTS=/\nGOOGLE_API_KEY=dotenv-fixture\n")
    load_environment()
    assert os.environ["AI_AGENT_ALLOWED_ROOTS"] == str(checkout / "owner-documents")
    assert os.environ["GOOGLE_API_KEY"] == "stdin-fixture"


def test_dotenv_interpolation_cannot_capture_launch_secrets(checkout, monkeypatch):
    monkeypatch.setenv("AI_AGENT_IPC_AUTH_TOKEN", "launch-fixture-secret")
    (checkout / ".env").write_text("GOOGLE_API_KEY=${AI_AGENT_IPC_AUTH_TOKEN}\n")
    load_environment()
    assert os.environ.get("GOOGLE_API_KEY") != "launch-fixture-secret"


def test_backend_imports_never_add_shared_temp_code_path():
    result = subprocess.run([sys.executable, "-c",
        "import agent_host.adapters.tools.browse_web.handler; import sys; "
        "assert '/tmp/agent_libs' not in sys.path, 'shared temp code path is trusted'"],
        capture_output=True, text=True, timeout=20, check=False)
    assert result.returncode == 0, result.stderr
