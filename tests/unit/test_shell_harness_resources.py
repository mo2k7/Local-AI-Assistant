"""Real fixture subprocesses must release pipes as well as the child process."""

import builtins
import os
import shlex
import sys

import pytest

from tests.integration.shell_workload import workload


@pytest.mark.parametrize("already_exited", [False, True])
def test_harness_close_releases_both_pipes(tmp_path, already_exited):
    executable = tmp_path / "fixture-worker"
    body = (
        "pass\n"
        if already_exited
        else (
            "import json, sys\n"
            "for line in sys.stdin:\n"
            "    if json.loads(line).get('op') == 'quit':\n"
            "        break\n"
        )
    )
    # A shebang can't hold a path with spaces (this checkout's does), so start the
    # interpreter through /bin/sh with the path quoted.
    executable.write_text(f"#!/bin/sh\nexec {shlex.quote(sys.executable)} -c {shlex.quote(body)}\n")
    executable.chmod(0o700)
    app = workload.HarnessApp(
        executable,
        port=1,
        token="fixture-token",
        owner=workload.Owner(),
        log_path=tmp_path / "stderr.log",
        env={
            key: value
            for key, value in os.environ.items()
            if key
            in {"PATH", "HOME", "TMPDIR", "CFFIXED_USER_HOME", "__CFPREFERENCES_AVOID_DAEMON"}
        },
    )
    try:
        if already_exited:
            app.proc.wait(timeout=5)
        assert app.close(timeout=5) == 0
        assert app.proc.stdin.closed
        assert app.proc.stdout.closed
        assert app._stderr.closed
        assert not app._reader.is_alive()
        assert app.close(timeout=5) == 0
    finally:
        app.close(timeout=5)
        # Keep the RED version safe: assertions happen before this cleanup.
        app.proc.stdin.close()
        app.proc.stdout.close()


def test_failed_harness_launch_closes_its_log(tmp_path, monkeypatch):
    opened = []

    def recording_open(*args, **kwargs):
        handle = builtins.open(*args, **kwargs)
        opened.append(handle)
        return handle

    def failed_launch(*_args, **_kwargs):
        raise OSError("fixture spawn failure")

    monkeypatch.setattr(workload, "open", recording_open, raising=False)
    monkeypatch.setattr(workload.subprocess, "Popen", failed_launch)
    try:
        with pytest.raises(OSError, match="fixture spawn failure"):
            workload.HarnessApp(
                tmp_path / "unused",
                port=1,
                token="fixture-token",
                env={"HOME": str(tmp_path)},
                owner=workload.Owner(),
                log_path=tmp_path / "stderr.log",
            )
        assert opened and all(handle.closed for handle in opened)
    finally:
        for handle in opened:
            handle.close()


def test_harness_compile_failure_cannot_turn_workloads_into_skips(tmp_path, monkeypatch):
    from types import SimpleNamespace

    from tests.integration.shell_workload import harness_build

    monkeypatch.setattr(harness_build.tempfile, 'gettempdir', lambda: str(tmp_path))
    monkeypatch.setattr(harness_build, '_tool', lambda name: '/fixture/' + name)

    def compiler(command, **_kwargs):
        if '--version' in command:
            return SimpleNamespace(stdout='Fixture Swift version\n', returncode=0)
        return SimpleNamespace(stderr='fixture.swift: error: regression', returncode=1)

    monkeypatch.setattr(harness_build.subprocess, 'run', compiler)
    with pytest.raises(RuntimeError, match='harness build failed'):
        harness_build.build_harness()
