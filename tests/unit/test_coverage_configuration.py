"""Coverage must preserve the line scope without silently changing collectors."""

import os
from pathlib import Path
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[2]


def run_probe(tmp_path, source, *, coverage_config=None):
    probe = tmp_path / "test_probe.py"
    probe.write_text(source)
    environment = {
        key: value
        for key, value in os.environ.items()
        if not key.startswith("COV") and key != "PYTEST_ADDOPTS"
    }
    environment.update(
        COVERAGE_FILE=str(tmp_path / ".coverage"), PYTEST_DISABLE_PLUGIN_AUTOLOAD="1"
    )
    return subprocess.run(
        [
            sys.executable,
            "-m",
            "pytest",
            "-p",
            "pytest_cov.plugin",
            "-c",
            str(ROOT / "pyproject.toml"),
            str(probe),
            "--confcutdir",
            str(tmp_path),
            *(["--cov-config", str(coverage_config)] if coverage_config is not None else []),
            "--cov-report=",
            "-o",
            f"cache_dir={tmp_path / 'cache'}",
            "-q",
            "--tb=short",
        ],
        env=environment,
        cwd=ROOT,
        capture_output=True,
        text=True,
        timeout=30,
    )


def test_real_pytest_uses_monitoring_with_the_existing_coverage_scope(tmp_path):
    result = run_probe(
        tmp_path,
        """def test_collector(request):
    cov = request.config.pluginmanager.get_plugin("_cov").cov_controller.cov
    assert cov._collector.core.tracer_class.__name__ == "SysMonitor"
    assert cov.config.source == ["agent_host"]
    assert cov.config.branch is False
""",
    )
    assert result.returncode == 0, result.stdout + result.stderr


def test_unsupported_monitoring_configuration_stops_before_any_test_runs(tmp_path):
    config = tmp_path / "unsupported.ini"
    config.write_text(
        "[run]\ncore = sysmon\nsource = agent_host\ndynamic_context = test_function\n"
    )
    marker = tmp_path / "test-ran"
    result = run_probe(
        tmp_path,
        f"""from pathlib import Path

def test_must_not_run():
    Path({str(marker)!r}).write_text("ran")
""",
        coverage_config=config,
    )
    assert result.returncode != 0, result.stdout + result.stderr
    assert "Can't use core=sysmon" in result.stdout + result.stderr
    assert not marker.exists(), "An unsupported collector must fail before falling back"
