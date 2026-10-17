"""The Mac app hands the Gemini API key to the backend over stdin, not argv/env.

Environment variables of a running process are readable by any other process
of the same user (``ps eww``), so the launcher pipes the key instead and sets
only a flag. The backend must take it before ``load_dotenv()`` so the key the
user saved in Settings wins over ``.env``.
"""

from __future__ import annotations

import io
import os

import pytest

from agent_host.secret_handoff import API_KEY_STDIN_FLAG, consume_api_key_from_stdin


@pytest.fixture(autouse=True)
def _clean_env(monkeypatch: pytest.MonkeyPatch) -> None:
    monkeypatch.delenv("GOOGLE_API_KEY", raising=False)
    monkeypatch.delenv(API_KEY_STDIN_FLAG, raising=False)


def test_noop_without_flag(monkeypatch: pytest.MonkeyPatch) -> None:
    stream = io.StringIO("should-not-be-read\n")
    assert consume_api_key_from_stdin(stream) is False
    assert "GOOGLE_API_KEY" not in os.environ
    assert stream.tell() == 0  # stdin untouched


def test_reads_key_into_process_env_and_clears_flag(monkeypatch: pytest.MonkeyPatch) -> None:
    monkeypatch.setenv(API_KEY_STDIN_FLAG, "1")
    monkeypatch.setenv("GOOGLE_API_KEY", "stale-env-key")  # inherited value loses
    assert consume_api_key_from_stdin(io.StringIO("  fresh-settings-key \n")) is True
    assert os.environ["GOOGLE_API_KEY"] == "fresh-settings-key"
    assert API_KEY_STDIN_FLAG not in os.environ  # never leaks to grandchildren


def test_empty_stdin_fails_closed(monkeypatch: pytest.MonkeyPatch) -> None:
    monkeypatch.setenv(API_KEY_STDIN_FLAG, "1")
    with pytest.raises(SystemExit) as exc:
        consume_api_key_from_stdin(io.StringIO(""))
    assert exc.value.code != 0
    assert "GOOGLE_API_KEY" not in os.environ


def test_beats_dotenv(monkeypatch: pytest.MonkeyPatch, tmp_path) -> None:
    from dotenv import load_dotenv

    env_file = tmp_path / ".env"
    env_file.write_text("GOOGLE_API_KEY=dotenv-key\n")
    monkeypatch.setenv(API_KEY_STDIN_FLAG, "1")
    consume_api_key_from_stdin(io.StringIO("settings-key\n"))
    load_dotenv(env_file)  # override=False, like main()
    assert os.environ["GOOGLE_API_KEY"] == "settings-key"
