"""Real accurate OCR must work cold while preserving worker isolation."""

import os
import shutil
from pathlib import Path
import sys
import time

import pytest

from agent_host.adapters.storage.in_memory_plan_store import InMemoryPlanStore
from agent_host.adapters.tools.files import FilesPlugin, process
from agent_host.contracts.types.result import Success

# Capture production configuration before the per-test isolation fixture runs.
PRODUCTION_ENVIRONMENT = process._WORKER_ENVIRONMENT
FIXTURE = Path(__file__).parents[1] / "fixtures/files/sample.png"


def test_production_worker_preserves_explicit_native_home_without_secrets(tmp_path, monkeypatch):
    monkeypatch.setattr(process, "_WORKER_ENVIRONMENT", PRODUCTION_ENVIRONMENT)
    monkeypatch.setenv("CFFIXED_USER_HOME", str(tmp_path))
    monkeypatch.setenv("__CFPREFERENCES_AVOID_DAEMON", "1")
    monkeypatch.setenv("GOOGLE_API_KEY", "fixture-secret")
    monkeypatch.setenv("AI_AGENT_MEMORY_MASTER_KEY_B64", "fixture-secret")
    _, environment = process.isolated([sys.executable, "-c", "pass"])
    assert environment["CFFIXED_USER_HOME"] == str(tmp_path)
    assert environment["__CFPREFERENCES_AVOID_DAEMON"] == "1"
    assert "GOOGLE_API_KEY" not in environment
    assert not any(key.startswith("AI_AGENT_") for key in environment)


def test_cold_accurate_ocr_and_next_worker_both_return_actual_fixture_text(tmp_path):
    native_home = Path(os.environ["CFFIXED_USER_HOME"])
    assert not (native_home / "Library").exists(), "The first worker must compile from a cold home"
    # The production install deny also applies in tests; stage owner input elsewhere.
    fixture = tmp_path / FIXTURE.name
    shutil.copyfile(FIXTURE, fixture)
    plugin = FilesPlugin(plan_store=InMemoryPlanStore(), allowed_roots=[tmp_path])
    timings = []
    for _ in range(2):
        started = time.monotonic()
        result = plugin.execute({"action": "read", "path": str(fixture)})
        timings.append(time.monotonic() - started)
        assert isinstance(result, Success)
        assert result.value["text"].strip() == "READER SAMPLE", (
            result.value, {"worker_seconds": timings[-1]},
        )
        assert "message" not in result.value
    assert timings[0] < 95
    assert timings[1] < 15, "A new worker should reuse the on-device compilation cache"


@pytest.mark.parametrize(
    ("kind", "wall_limit"), [("png", 90), ("jpeg", 90), ("pdf", 15), ("docx", 15)]
)
def test_image_initialization_budget_keeps_other_parser_and_output_limits(
    tmp_path, monkeypatch, kind, wall_limit
):
    from agent_host.adapters.tools.files import read

    path = tmp_path / f"fixture.{kind}"
    path.write_bytes(b"fixture parser input")
    calls = []

    def bounded(command, **kwargs):
        calls.append((command, kwargs))
        return b'{"text": "fixture parsed text"}'

    monkeypatch.setattr(read, "run_bounded", bounded)
    assert read.read_file(path, {})["text"] == "fixture parsed text"
    command, limits = calls[0]
    assert command[-1] == kind
    assert limits["timeout"] == wall_limit
    assert limits["max_output"] == 4 * 1024**2
    assert limits["memory_mb"] == 512
    assert limits["isolate"] is True
