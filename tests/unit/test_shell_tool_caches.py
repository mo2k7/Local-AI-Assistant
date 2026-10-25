"""The fixed tool cache is writable, never a trusted executable directory."""

from pathlib import Path

import pytest

from agent_host.adapters.tools.shell.classifier import classify
from agent_host.adapters.tools.shell.program_paths import (
    build_base_path,
    is_writable,
    programs_from_writable_dirs,
)


@pytest.mark.parametrize("relative", ["", "pip/x", "cargo/bin/ls", "npm/_cacache/x"])
def test_cache_is_writable_even_without_an_allowed_home_root(tmp_path: Path, relative: str):
    home = tmp_path / "home"
    cache = home / "Library/Caches/com.aiagent.shell"
    assert is_writable(cache / relative, [], home, temp_dirs=())


@pytest.mark.parametrize("relative", [
    "Preferences/x", "LaunchAgents/x", "Caches/com.aiagent.shell-other/x", "Caches/other/x",
])
def test_cache_exception_does_not_expand_to_other_library_paths(tmp_path: Path, relative: str):
    home = tmp_path / "home"
    assert not is_writable(home / "Library" / relative, [home], home, temp_dirs=())


def test_cache_programs_are_excluded_from_base_path_and_flagged_when_carried(tmp_path: Path):
    home = tmp_path / "home"
    binary_dir = home / "Library/Caches/com.aiagent.shell/cargo/bin"
    binary_dir.mkdir(parents=True)
    program = binary_dir / "ls"
    program.write_text("#!/bin/sh\necho planted\n")
    program.chmod(0o700)
    path = build_base_path(str(binary_dir), developer_bin=None, roots=[], home=home, temp_dirs=())
    assert str(binary_dir) not in path.split(":")
    flagged, unknown = programs_from_writable_dirs(
        ["ls", str(program)], path=f"{binary_dir}:/usr/bin", cwd=home, roots=[], home=home,
        temp_dirs=(),
    )
    assert flagged == ["ls", str(program)]
    assert not unknown


def test_cache_write_is_an_ordinary_write_but_still_needs_a_card(tmp_path: Path):
    home = tmp_path / "home"
    project = home / "work"
    project.mkdir(parents=True)
    destination = home / "Library/Caches/com.aiagent.shell/pip/x"
    result = classify(f"echo cached > '{destination}'", cwd=project, allowed_roots=[project],
                      home=home)
    assert result.refusal is None
    assert not result.read_only
    assert result.outside_writes == ()
    assert "protected" not in " ".join(result.reasons)
