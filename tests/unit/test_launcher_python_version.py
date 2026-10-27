"""The launcher builds the Python env on 3.13 everywhere (CLAUDE.md: Python 3.13 required).

Only iCloud checkouts pinned python3.13; elsewhere `poetry install --sync` let Poetry build a
missing env with Homebrew's default python3 (3.14 by now), and fresh worktrees and test folders
silently got a 3.14 (sometimes empty) env. `_ensure_python_313_venv` runs before the env check.
"""

from __future__ import annotations

import re
import shutil
import subprocess
from pathlib import Path

import pytest

SOURCE = (Path(__file__).resolve().parents[2] / "scripts/start_latest_app.sh").read_text()
PYTHON_313 = shutil.which("python3.13")
pytestmark = pytest.mark.skipif(PYTHON_313 is None, reason="needs python3.13 on PATH")

PRELUDE = """
_log() { printf 'LOG %s: %s\\n' "$1" "$2"; }
_die() { printf 'DIE %s: %s\\n' "$1" "$2"; exit 1; }
"""


def _function(name: str) -> str:
    match = re.search(r"^" + re.escape(name) + r"\(\) \{\n.*?^\}", SOURCE, re.M | re.S)
    assert match, f"{name} not found in start_latest_app.sh"
    return match.group(0)


def _run(project: Path, path: str | None = None) -> subprocess.CompletedProcess[str]:
    env = {"PATH": path or f"{Path(PYTHON_313).parent}:/usr/bin:/bin", "HOME": str(project)}
    script = PRELUDE + _function("_ensure_python_313_venv") + \
        f'\nPROJECT_ROOT="{project}"\n_ensure_python_313_venv\n'
    return subprocess.run(["/bin/bash", "-c", script], capture_output=True, text=True,
                          env=env, timeout=120, check=False)


def _version(python: Path) -> str:
    return subprocess.run([str(python), "-c", "import sys; print('%d.%d' % sys.version_info[:2])"],
                          capture_output=True, text=True, check=True).stdout.strip()


def test_a_fresh_checkout_gets_a_python_313_env(tmp_path: Path) -> None:
    result = _run(tmp_path)
    assert result.returncode == 0, result.stdout + result.stderr
    assert _version(tmp_path / ".venv/bin/python") == "3.13"
    assert "rebuilding" not in result.stdout          # nothing to rebuild


def test_an_env_on_another_python_is_rebuilt_on_313(tmp_path: Path) -> None:
    # What Poetry left behind with Homebrew's default python3.
    fake = tmp_path / ".venv/bin/python"
    fake.parent.mkdir(parents=True)
    fake.write_text("#!/bin/sh\necho 3.14\n")
    fake.chmod(0o755)
    (tmp_path / ".venv/lib-from-3.14").mkdir()
    result = _run(tmp_path)
    assert result.returncode == 0, result.stdout + result.stderr
    assert "LOG python: The Python env runs 3.14, not 3.13: rebuilding it on python3.13" \
        in result.stdout
    assert _version(tmp_path / ".venv/bin/python") == "3.13"
    assert not (tmp_path / ".venv/lib-from-3.14").exists()


def test_a_313_env_is_reused_as_is(tmp_path: Path) -> None:
    assert _run(tmp_path).returncode == 0
    marker = tmp_path / ".venv/kept"
    marker.write_text("x")
    result = _run(tmp_path)
    assert result.returncode == 0 and marker.exists(), result.stdout


def test_an_icloud_style_link_rebuilds_the_real_folder(tmp_path: Path) -> None:
    real = tmp_path / ".venv.nosync/bin/python"
    real.parent.mkdir(parents=True)
    real.write_text("#!/bin/sh\necho 3.14\n")
    real.chmod(0o755)
    (tmp_path / ".venv").symlink_to(".venv.nosync")
    result = _run(tmp_path)
    assert result.returncode == 0, result.stdout + result.stderr
    assert (tmp_path / ".venv").is_symlink()
    assert _version(tmp_path / ".venv.nosync/bin/python") == "3.13"


def test_without_python_313_it_stops_naming_the_formula(tmp_path: Path) -> None:
    result = _run(tmp_path, path="/usr/bin:/bin")
    assert result.returncode == 1
    assert "DIE python: Python 3.13 is required but python3.13 isn't on PATH. " \
        "Install it: brew install python@3.13" in result.stdout
    assert not (tmp_path / ".venv").exists()


def test_the_env_check_runs_it_first() -> None:
    body = _function("_prepare_python_env")
    assert body.index("_ensure_python_313_venv") < body.index("_poetry_env_check")
