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
    monkeypatch.setattr(read, "_WARMED", set())
    assert read.read_file(path, {})["text"] == "fixture parsed text"
    for command, _ in calls:
        # Child interpreters start with fresh flags. Keep imports inside the signed
        # app read-only and prevent user site packages from replacing locked code.
        flags = command[1:command.index("-m")]
        assert {"-B", "-E", "-s"}.issubset(flags)
    if kind in ("png", "jpeg"):
        # The one-time model compile runs first, under its own bound, never the image's.
        warm, _ = calls.pop(0)
        assert warm[-1] == "--warm"
    assert len(calls) == 1
    command, limits = calls[0]
    assert command[-1] == kind
    assert limits["timeout"] == wall_limit
    assert limits["max_output"] == 4 * 1024**2
    assert limits["memory_mb"] == 512
    assert limits["isolate"] is True


def _fake_reader(monkeypatch, *, warm=b'{"warmed": true}', image=b'{"text": "fixture text"}'):
    """run_bounded stand-in: records each worker call; `warm`/`image` are its reply or raise."""
    from agent_host.adapters.tools.files import read

    calls: list[tuple[list[str], dict]] = []

    def bounded(command, **limits):
        calls.append((list(command), limits))
        reply = warm if "--warm" in command else image
        if isinstance(reply, Exception):
            raise reply
        return reply

    monkeypatch.setattr(read, "run_bounded", bounded)
    monkeypatch.setattr(read, "_WARMED", set())
    return read, calls


def test_a_timed_out_image_says_so_in_plain_words(tmp_path, monkeypatch):
    from agent_host.contracts.types.errors import AdapterError

    read, _ = _fake_reader(monkeypatch,
                           image=AdapterError("Reader time limit exceeded", source="files"))
    photo = tmp_path / "photo.png"
    photo.write_bytes(b"fixture image")
    result = read.read_file(photo, {})
    assert result["message"] == "Text recognition timed out on this image."
    assert result["text"] == ""
    report = tmp_path / "report.pdf"     # other parsers keep their own wording
    report.write_bytes(b"fixture document")
    assert read.read_file(report, {})["message"] == \
        "Can't read this document within the parser limits."


def test_the_one_time_compile_never_counts_against_an_image_budget(tmp_path, monkeypatch):
    read, calls = _fake_reader(monkeypatch)
    for name in ("one.png", "two.jpeg"):
        image = tmp_path / name
        image.write_bytes(b"fixture image")
        assert read.read_file(image, {})["text"] == "fixture text"
    warms = [limits for command, limits in calls if "--warm" in command]
    reads = [limits for command, limits in calls if "--warm" not in command]
    assert len(warms) == 1                                   # once per native home
    assert warms[0]["timeout"] == read.OCR_WARM_UP_TIMEOUT_S == 600
    assert [limits["timeout"] for limits in reads] == [90, 90]   # recognition keeps its budget
    assert calls[0][0][-1] == "--warm"                         # and it runs first


def test_a_failed_warm_up_never_blocks_the_read(tmp_path, monkeypatch):
    from agent_host.contracts.types.errors import AdapterError

    read, calls = _fake_reader(monkeypatch,
                               warm=AdapterError("Reader time limit exceeded", source="files"))
    image = tmp_path / "photo.png"
    image.write_bytes(b"fixture image")
    assert read.read_file(image, {})["text"] == "fixture text"
    assert read.read_file(image, {})["text"] == "fixture text"
    assert sum("--warm" in command for command, _ in calls) == 1   # not retried on every read


def test_a_cold_compile_longer_than_the_image_budget_still_reads(tmp_path, monkeypatch):
    """Real Vision, a cold native home, and an image budget (20 s) below a cold compile (about
    45 s idle, more under load): the compile happens in the warm-up, under its own bound."""
    from agent_host.adapters.tools.files import read

    native_home = Path(os.environ["CFFIXED_USER_HOME"])
    assert not (native_home / "Library").exists(), "The compile must start from a cold home"
    monkeypatch.setattr(read, "_WARMED", set())
    monkeypatch.setattr(read, "OCR_IMAGE_TIMEOUT_S", 20)
    fixture = tmp_path / FIXTURE.name
    shutil.copyfile(FIXTURE, fixture)
    plugin = FilesPlugin(plan_store=InMemoryPlanStore(), allowed_roots=[tmp_path])
    result = plugin.execute({"action": "read", "path": str(fixture)})
    assert isinstance(result, Success)
    assert result.value["text"].strip() == "READER SAMPLE", result.value
