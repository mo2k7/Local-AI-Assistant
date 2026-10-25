"""Evaluate launcher paths without building, signing, or launching the app."""

import os
import re
import subprocess
from pathlib import Path

import pytest

ROOT = Path(__file__).resolve().parents[2]


def _paths(
    tmp_path: Path, name: str, *, build_override: Path | None = None,
    bundle_override: Path | None = None,
) -> list[str]:
    scripts = tmp_path / name / "scripts"
    scripts.mkdir(parents=True)
    setup = scripts / "dev_env.sh"
    setup.write_text((ROOT / "scripts/dev_env.sh").read_text())
    assignment = re.search(
        r'^APP_BUNDLE=".*"$', (ROOT / "scripts/run_frontend.sh").read_text(), re.MULTILINE
    )
    assert assignment is not None
    toolchain_assignment = re.search(
        r'^CACHE_ROOT=".*"$', (ROOT / "scripts/start_latest_app.sh").read_text(), re.MULTILINE
    )
    assert toolchain_assignment is not None
    env = {
        key: value
        for key, value in os.environ.items()
        if not key.startswith("AI_AGENT_") and key not in {"BASH_ENV", "ENV"}
    }
    env["HOME"] = str(tmp_path / "home")
    env["AI_AGENT_LOCAL_CACHE_ROOT"] = str(tmp_path / "cache")
    if build_override is not None:
        env["AI_AGENT_SWIFT_BUILD_DIR"] = str(build_override)
    if bundle_override is not None:
        env["AI_AGENT_APP_BUNDLE"] = str(bundle_override)
    command = 'source "$1" --run-id fixture\n' + assignment.group()
    command += "\n" + toolchain_assignment.group()
    command += '\nprintf "%s\\n%s\\n%s\\n" "$AI_AGENT_SWIFT_BUILD_DIR" "$APP_BUNDLE" "$CACHE_ROOT"'
    result = subprocess.run(
        ["/bin/bash", "-c", command, "fixture", str(setup)],
        env=env,
        capture_output=True,
        text=True,
        check=True,
        timeout=5,
    )
    return result.stdout.splitlines()


@pytest.mark.parametrize("index", [0, 1, 2], ids=["swift-build", "app-bundle", "toolchain"])
def test_separate_checkouts_have_separate_build_and_bundle_paths(tmp_path, index):
    first = _paths(tmp_path, "first checkout")
    second = _paths(tmp_path, "second checkout")
    assert first[index] != second[index]
    assert Path(first[index]).is_relative_to(tmp_path / "cache")
    assert Path(second[index]).is_relative_to(tmp_path / "cache")
    # Environment setup must not assemble or delete either checkout's artifacts.
    assert not Path(first[index]).exists()
    assert not Path(second[index]).exists()


def test_explicit_build_directory_is_preserved(tmp_path):
    override = tmp_path / "explicit build"
    assert _paths(tmp_path, "checkout", build_override=override)[0] == str(override)


def test_explicit_bundle_directory_is_preserved_without_creating_it(tmp_path):
    override = tmp_path / "packaging fixture" / "AIAgent.app"
    assert _paths(tmp_path, "checkout", bundle_override=override)[1] == str(override)
    assert not override.exists()
