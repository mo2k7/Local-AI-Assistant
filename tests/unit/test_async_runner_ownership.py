"""The real async pytest plugins must release every loop they create."""

import getpass
import os
from pathlib import Path
import subprocess
import sys


def test_asyncio_to_anyio_transition_does_not_abandon_an_ambient_loop(tmp_path):
    probe = tmp_path / "test_transition.py"
    probe.write_text("""import asyncio
import gc
import pytest

@pytest.fixture
def anyio_backend():
    return "asyncio"

@pytest.mark.asyncio
async def test_first_runner():
    await asyncio.sleep(0)

@pytest.mark.anyio
async def test_second_runner():
    await asyncio.sleep(0)
    gc.collect()
""")
    root = Path(__file__).resolve().parents[2]
    environment = {
        key: value
        for key, value in os.environ.items()
        if not key.startswith("COV") and key != "PYTEST_ADDOPTS"
    }
    environment["PYTEST_DISABLE_PLUGIN_AUTOLOAD"] = "1"
    # A child regression must not inherit cleanup ownership of other pytest runs.
    shared_temp = tmp_path / "other-pytest-runs"
    shared_user_temp = shared_temp / f"pytest-of-{getpass.getuser()}"
    shared_user_temp.mkdir(parents=True, mode=0o700)
    sentinels = []
    for index in range(5):
        previous_run = shared_user_temp / f"pytest-{index}"
        previous_run.mkdir()
        sentinel = previous_run / "keep.txt"
        sentinel.write_text("another run's evidence")
        sentinels.append(sentinel)
    environment["PYTEST_DEBUG_TEMPROOT"] = str(shared_temp)
    result = subprocess.run(
        [
            sys.executable,
            "-m",
            "pytest",
            "-p",
            "pytest_asyncio.plugin",
            "-p",
            "anyio.pytest_plugin",
            "-p",
            "pytest_cov.plugin",
            "-p",
            "tests.conftest",
            "-c",
            str(root / "pyproject.toml"),
            "--confcutdir",
            str(tmp_path),
            "--basetemp",
            str(tmp_path / "child-state"),
            str(probe),
            "--no-cov",
            "-q",
            "--tb=short",
            "-o",
            f"cache_dir={tmp_path / 'cache'}",
            "-W",
            "error::ResourceWarning",
            "-W",
            "error::pytest.PytestUnraisableExceptionWarning",
        ],
        cwd=root,
        env=environment,
        capture_output=True,
        text=True,
        timeout=30,
    )
    assert result.returncode == 0, result.stdout + result.stderr
    assert "2 passed" in result.stdout
    assert all(path.exists() for path in sentinels), "Child cleaned another pytest run"
