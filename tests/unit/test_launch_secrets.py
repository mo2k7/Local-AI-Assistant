"""Per-launch IPC credentials travel only through a bounded private stdin pipe."""

import io
import json
import os

import pytest

from agent_host import secret_handoff

TOKEN = "fixture-local-launch-token-" + "x" * 32
KEY = "fixture-settings-api-key"
FLAG = "AI_AGENT_LAUNCH_SECRETS_STDIN"


@pytest.fixture(autouse=True)
def clean(monkeypatch):
    for name in (FLAG, "AI_AGENT_API_KEY_STDIN", "GOOGLE_API_KEY", "AI_AGENT_IPC_AUTH_TOKEN"):
        monkeypatch.delenv(name, raising=False)


def envelope(**changes):
    return json.dumps({"version": 1, "ipc_token": TOKEN, "api_key": KEY} | changes) + "\n"


def consume(stream):
    return secret_handoff.consume_launch_secrets(stream)


def test_without_flag_does_not_read_stdin():
    stream = io.StringIO(envelope())
    assert consume(stream) is None
    assert stream.tell() == 0


def test_handoff_is_in_memory_only_and_api_key_beats_environment(monkeypatch):
    monkeypatch.setenv(FLAG, "1")
    monkeypatch.setenv("GOOGLE_API_KEY", "stale-env-key")
    result = consume(io.StringIO(envelope()))
    assert result.ipc_token == TOKEN
    assert FLAG not in os.environ
    assert "AI_AGENT_IPC_AUTH_TOKEN" not in os.environ
    assert os.environ["GOOGLE_API_KEY"] == KEY
    assert TOKEN not in repr(result)
    assert KEY not in repr(result)


def test_key_optional_and_never_clears_provider_config(monkeypatch):
    monkeypatch.setenv(FLAG, "1")
    monkeypatch.setenv("GOOGLE_API_KEY", "explicit-cli-key")
    raw = json.dumps({"version": 1, "ipc_token": TOKEN}) + "\n"
    assert consume(io.StringIO(raw)).ipc_token == TOKEN
    assert os.environ["GOOGLE_API_KEY"] == "explicit-cli-key"


@pytest.mark.parametrize("raw", [
    "", "not-json\n", "[]\n", "null\n", envelope().rstrip("\n"),
    envelope(version=True), envelope(version=2), envelope(ipc_token=""),
    envelope(ipc_token="short"), envelope(ipc_token="x" * 257),
    envelope(ipc_token="x" * 32 + "\n"), envelope(ipc_token="☃" * 32),
    envelope(ipc_token=None), envelope(api_key=True), envelope(api_key=""),
    envelope(api_key="hello\nworld"), envelope(api_key="x" * 5000),
    envelope(api_key="nul\x00key"), envelope(unknown="ignored secret"),
    '{"version":1,"version":2,"ipc_token":"' + TOKEN + '"}\n',
    envelope(version=float("nan")), envelope()[:-2] + ',"api_key":"duplicate"}\n',
])
def test_malformed_handoff_fails_closed_without_echoing_secrets(monkeypatch, capsys, raw):
    monkeypatch.setenv(FLAG, "1")
    with pytest.raises(SystemExit) as error:
        consume(io.StringIO(raw))
    assert error.value.code == 2
    assert FLAG not in os.environ
    assert "GOOGLE_API_KEY" not in os.environ
    output = capsys.readouterr()
    assert TOKEN not in output.out + output.err
    assert KEY not in output.out + output.err
    assert "AI_AGENT_IPC_AUTH_TOKEN" not in os.environ


def test_bounded_read_even_for_unterminated_stream(monkeypatch):
    class Bounded(io.StringIO):
        def readline(self, size=-1):
            assert 0 < size <= 4097
            return super().readline(size)

    monkeypatch.setenv(FLAG, "1")
    stream = Bounded("x" * 100_000)
    with pytest.raises(SystemExit):
        consume(stream)
    assert stream.tell() <= 4097


def test_conflicting_stdin_protocols_fail_closed_without_reading(monkeypatch):
    monkeypatch.setenv(FLAG, "1")
    monkeypatch.setenv("AI_AGENT_API_KEY_STDIN", "1")
    stream = io.StringIO(envelope())
    with pytest.raises(SystemExit):
        consume(stream)
    assert stream.tell() == 0


def test_legacy_handoff_is_also_bounded(monkeypatch):
    class Bounded(io.StringIO):
        def readline(self, size=-1):
            assert 0 < size <= 4097
            return super().readline(size)

    monkeypatch.setenv("AI_AGENT_API_KEY_STDIN", "1")
    with pytest.raises(SystemExit):
        secret_handoff.consume_api_key_from_stdin(Bounded("x" * 100_000))


def test_main_consumes_handoff_before_config_and_passes_token_directly():
    # Composition contract: no intermediate env assignment or secret CLI argument.
    import ast
    from pathlib import Path

    source = Path("agent_host/main.py").read_text()
    tree = ast.parse(source)
    main = next(n for n in tree.body if isinstance(n, ast.FunctionDef) and n.name == "main")
    calls = [n for n in ast.walk(main) if isinstance(n, ast.Call)]
    handoff = next(n for n in calls if getattr(n.func, "id", None) == "consume_launch_secrets")
    dotenv = next(n for n in calls if getattr(n.func, "id", None) == "load_dotenv")
    assert handoff.lineno < dotenv.lineno
    server = next(n for n in calls if getattr(n.func, "id", None) == "run_server")
    assert any(k.arg == "launch_secrets" for k in server.keywords)


def test_settings_never_displays_the_local_launch_token_as_pairing_credential():
    from pathlib import Path

    source = Path("ui/AIAgentUI/Views/Settings/GeneralSettingsPane.swift").read_text()
    section = source.split("private var pairingSection", 1)[1].split("private func copyRow", 1)[0]
    assert "launcher.authToken" not in section
