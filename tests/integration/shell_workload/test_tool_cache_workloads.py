"""Real offline installs through backend -> native sandbox, with a measured cache hit."""

from __future__ import annotations

import shlex
import sys

import pytest

from tests.integration.shell_workload.local_packages import make_local_packages
from tests.integration.shell_workload.workload import run_one

pytestmark = pytest.mark.e2e_shell


def test_two_offline_installs_reuse_persistent_pip_cache(world) -> None:
    project = world.fresh_dir("tool-caches")
    wheels = make_local_packages(project)
    cache = world.home / "Library/Caches/com.aiagent.shell/pip"
    snapshots = []
    timings = []
    for index in range(2):
        # A new chat and fresh venv force an install, rather than "already satisfied".
        chat = world.app.new_chat()
        run_one(world.app, chat, f"cd {shlex.quote(str(project))}")
        venv = f"venv{index}"
        made = run_one(world.app, chat, f"{shlex.quote(sys.executable)} -m venv {venv}",
                       owner=[("once", False)], timeout=120)
        assert made.response["exit_code"] == 0, made.response
        assert made.runs[-1]["allow_network"] is False
        install = run_one(
            world.app, chat,
            f"{venv}/bin/python -m pip --disable-pip-version-check install -v --no-index "
            f"--find-links {shlex.quote(str(wheels))} --no-build-isolation "
            "codex-wheel-probe==1.0 codex-cache-probe==1.0",
            owner=[("once", False)], timeout=120,
        )
        assert install.response["exit_code"] == 0, install.response
        assert install.runs[-1]["allow_network"] is False
        assert "Successfully installed" in install.response["output"]
        if index:
            assert "Using cached codex_cache_probe-1.0-py3-none-any.whl" in install.response["output"]
            assert "BUILDING_LOCAL_CACHE_PROBE" not in install.response["output"]
        else:
            assert "BUILDING_LOCAL_CACHE_PROBE" in install.response["output"]
        cached = list(cache.rglob("codex_cache_probe-1.0-py3-none-any.whl"))
        assert len(cached) == 1, install.response["output"]
        snapshots.append((cached[0], cached[0].stat().st_mtime_ns, cached[0].read_bytes()))
        timings.append(install.response["duration_ms"])
        cli = run_one(world.app, chat, f"{venv}/bin/codex_wheel_probe; {venv}/bin/codex_cache_probe",
                      owner=[("once", False)])
        assert cli.response["exit_code"] == 0, cli.response
        assert cli.response["output"] == "offline wheel CLI works\ncached wheel CLI works\n"
        world.app.delete_chat(chat)
    assert snapshots[0] == snapshots[1]  # Reused the same cache entry, without rebuilding it.
    world.record("toolchain", "pip_cold_warm_ms", timings)
    world.record("toolchain", "pip_cached_wheels", 1)
