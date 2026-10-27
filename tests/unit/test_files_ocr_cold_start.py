"""Real accurate OCR must work cold while preserving worker isolation."""

import os
import resource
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


def _worker_cpu_seconds() -> float:
    """CPU time of this process's finished children: the read workers."""
    usage = resource.getrusage(resource.RUSAGE_CHILDREN)
    return usage.ru_utime + usage.ru_stime


def patient_workers(monkeypatch) -> None:
    """Lift the worker's wall-clock limit for a test: a cold Vision compile on a loaded machine
    ran 90.2 s, past the 90 s image budget, and the read came back empty. Costs are then checked
    as the workers' own CPU time, which scheduler waits don't inflate."""
    from agent_host.adapters.tools.files import read

    bounded = read.run_bounded

    def run(command, **limits):
        return bounded(command, **dict(limits, timeout=max(limits["timeout"], 600)))

    monkeypatch.setattr(read, "run_bounded", run)


def test_cold_accurate_ocr_and_next_worker_both_return_actual_fixture_text(tmp_path, monkeypatch):
    native_home = Path(os.environ["CFFIXED_USER_HOME"])
    assert not (native_home / "Library").exists(), "The first worker must compile from a cold home"
    # The production install deny also applies in tests; stage owner input elsewhere.
    fixture = tmp_path / FIXTURE.name
    shutil.copyfile(FIXTURE, fixture)
    plugin = FilesPlugin(plan_store=InMemoryPlanStore(), allowed_roots=[tmp_path])
    patient_workers(monkeypatch)
    costs = []
    for _ in range(2):
        started, wall = _worker_cpu_seconds(), time.monotonic()
        result = plugin.execute({"action": "read", "path": str(fixture)})
        costs.append(_worker_cpu_seconds() - started)
        assert isinstance(result, Success)
        assert result.value["text"].strip() == "READER SAMPLE", (
            result.value, {"worker_cpu_seconds": costs[-1], "wall": time.monotonic() - wall},
        )
        assert "message" not in result.value
    assert costs[0] > 0 and costs[1] > 0, costs   # the workers' CPU really is what's measured
    assert costs[0] < 95
    # Most of a cold compile runs in the system's model compiler, outside the worker, so an
    # absolute bound can't tell a cache hit from a miss; the same machine's cold read can. A
    # reused cache cost 0.98 s against 8.89 s cold (9x); a miss would cost about the same again.
    assert costs[1] < costs[0] / 3, (
        "A new worker should reuse the on-device compilation cache", costs)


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
