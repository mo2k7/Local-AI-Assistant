"""Seven complete scripted missions through the real backend and native shell engine."""
from __future__ import annotations

import contextlib
import json
import shlex
import shutil
import sys
import time
from pathlib import Path

import pytest

from tests.integration.shell_workload.local_packages import make_local_packages
from tests.integration.shell_workload.repos import git
from tests.integration.shell_workload.workload import (
    ScriptedModel, call, free_port, processes_under, run_one, shell_events,
)

pytestmark = pytest.mark.e2e_shell
FIXTURES = Path(__file__).parent / "missions"
APPROVE = ("once", False)


def files(**args):
    return {"function_call": {"name": "files", "args": args}}


def wait_for(predicate, timeout=8):
    deadline = time.monotonic() + timeout
    while not predicate():
        assert time.monotonic() < deadline, "mission condition did not become true"
        time.sleep(0.05)


@contextlib.contextmanager
def mission(world, name):
    chat = world.app.new_chat()
    started = time.perf_counter()
    try:
        yield chat
    finally:
        if world.backend.server is not None and world.backend.server.is_running:
            if not world.app.status()["connected"]:
                world.app.reconnect(world.capabilities)
            world.app.delete_chat(chat)
    world.record("complex_missions", name, {"wall_ms": round((time.perf_counter() - started) * 1000, 3)})


def test_mission_fix_tests_propose_apply_and_commit(world):
    project = world.fresh_dir("mission-fix")
    shutil.copytree(FIXTURES / "failing_project", project, dirs_exist_ok=True)
    (project / "test_calc.py.template").rename(project / "test_calc.py")
    git(project, "init", "-b", "main", home=world.home)
    git(project, "add", ".", home=world.home)
    git(project, "commit", "-m", "fixture baseline", home=world.home)
    pytest_command = (f"PYTEST_DISABLE_PLUGIN_AUTOLOAD=1 PYTHONDONTWRITEBYTECODE=1 {shlex.quote(sys.executable)} "
                      "-m pytest -q -p no:cacheprovider test_calc.py")
    with mission(world, "fix_tests_and_commit") as chat:
        run_one(world.app, chat, f"cd {shlex.quote(str(project))}")
        failed = run_one(world.app, chat, pytest_command, owner=[APPROVE])
        assert failed.response["exit_code"] == 1, failed.response
        structured = json.dumps(failed.response["structured"])
        assert "test_addition" in structured and "test_multiplication" in structured
        assert "return a - b" in (project / "calc.py").read_text()

        def apply(proposal):
            assert proposal is not None, "files.propose response must reach the scripted model"
            assert "return a - b" in (project / "calc.py").read_text()  # proposal alone never edits
            return files(action="apply", plan_id=proposal["output"]["plan_id"])

        edited = world.app.turn(chat, [files(action="propose", ops=[{
            "op": "copy", "from": str(project / "repaired_calc.txt"), "to": str(project / "calc.py"),
            "overwrite_policy": "overwrite",
        }]), apply], owner=[APPROVE])
        assert not edited.unexpected_cards and len(edited.cards) == 1
        assert edited.cards[0]["_tool"] == "files"
        # files.apply deliberately ends a prompt after a destructive operation;
        # its result goes to the owner, not another model continuation.
        applied = [m["tool"] for m in edited.messages if m.get("tool", {}).get("name") == "files"
                   and m["tool"].get("arguments", {}).get("action") == "apply"
                   and m["tool"].get("status") == "success"]
        assert len(applied) == 1, edited.messages
        assert (project / "calc.py").read_text() == (project / "repaired_calc.txt").read_text()
        green = run_one(world.app, chat, pytest_command, owner=[APPROVE])
        assert green.response["exit_code"] == 0 and "2 passed" in green.response["output"]
        branch = run_one(world.app, chat, "git checkout -b mission-fix", owner=[APPROVE])
        assert branch.response["exit_code"] == 0 and len(branch.cards) == 1
        committed = run_one(world.app, chat, "git commit -am 'fix: arithmetic mission'", owner=[APPROVE])
        assert committed.response["exit_code"] == 0 and len(committed.cards) == 1, committed.response
        history = run_one(world.app, chat, "git log -1 --oneline")
        assert not history.cards and "fix: arithmetic mission" in history.response["output"]
        assert git(project, "branch", "--show-current", home=world.home).strip() == "mission-fix"


def test_mission_build_log_triage_and_output_paging(world):
    project = world.fresh_dir("mission-triage")
    shutil.copytree(FIXTURES / "build_triage", project, dirs_exist_ok=True)
    with mission(world, "build_log_triage") as chat:
        run_one(world.app, chat, f"cd {shlex.quote(str(project))}")
        failed = run_one(world.app, chat, f"make PYTHON={shlex.quote(sys.executable)}", owner=[APPROVE], timeout=120)
        assert failed.response["exit_code"] != 0, failed.response
        for name in ("first_missing_symbol", "second_missing_symbol"):
            assert name in failed.response["output"], failed.response
        run_id = failed.response["run_id"]
        first = world.app.turn(chat, [call(action="output", run_id=run_id, grep="missing_symbol", max_lines=1)])
        assert first.response["ok"] and "first_missing_symbol" in first.response["output"]
        second = world.app.turn(chat, [call(action="output", run_id=run_id, grep="missing_symbol",
                                           offset_line=first.response["next_offset_line"], max_lines=10)])
        assert second.response["ok"] and "second_missing_symbol" in second.response["output"]
        context = world.app.turn(chat, [call(action="output", run_id=run_id, grep="broken.c", max_lines=10)])
        assert context.response["ok"] and "error:" in context.response["output"]
        assert not first.cards and not second.cards and not context.cards


def test_mission_service_readiness_health_and_stop(world):
    project = world.fresh_dir("mission-service")
    (project / "health").write_text("healthy\n")
    port = free_port()
    with mission(world, "service_health") as chat:
        run_one(world.app, chat, f"cd {shlex.quote(str(project))}")
        started = run_one(world.app, chat, f"python3 -u -m http.server {port} --bind 127.0.0.1",
                          background=True, ready_pattern="Serving HTTP", ready_timeout_s=10,
                          owner=[APPROVE])
        assert started.response["ok"] and started.response["ready"], started.response
        job_id = started.response["job_id"]
        try:
            logs = world.app.turn(chat, [call(action="logs", job_id=job_id, since_offset=0)])
            assert logs.response["ok"] and "Serving HTTP" in logs.response["output"]
            health = run_one(world.app, chat, f"curl --fail --max-time 3 http://127.0.0.1:{port}/health", owner=[APPROVE])
            assert health.response["exit_code"] == 0 and "healthy" in health.response["output"]
            assert health.runs[0]["allow_network"] is True and len(health.cards) == 1
        finally:
            stopped = world.app.turn(chat, [call(action="stop", job_id=job_id)])
            assert stopped.response["ok"]
        wait_for(lambda: not processes_under(str(project)))
        ended = world.app.turn(chat, [call(action="jobs")]).response
        assert not any(job["running"] for job in ended["jobs"])


def test_mission_eight_readonly_commands_over_5000_files(world):
    project = world.fresh_dir("mission-explore")
    for index in range(5000):
        (project / f"f{index:04}.txt").write_text(f"record {index}\n")
    commands = ["pwd", "ls -1", "find . -maxdepth 1 -type f", "wc -l f0000.txt f4999.txt",
                "head -n 1 f0000.txt", "tail -n 1 f4999.txt", "grep record f1234.txt", "stat -f '%z' f0000.txt"]
    with mission(world, "explore_5000_files") as chat:
        run_one(world.app, chat, f"cd {shlex.quote(str(project))}")
        # The backend runs in this process and the app is its own; the commands are the app's
        # children, so this CPU is the round trip's own work, which machine load can't inflate.
        cpu_backend0, cpu_app0 = time.process_time(), world.app.cpu_seconds()
        batch = world.app.turn(chat, [call(action="run_many", commands=commands)], timeout=60)
        overhead_cpu_ms = ((time.process_time() - cpu_backend0)
                           + (world.app.cpu_seconds() - cpu_app0)) * 1000
        assert batch.response["ok"], batch.response
        results = batch.response["results"]
        assert len(results) == 8 and all(r["ok"] for r in results)
        assert not batch.cards and len(batch.runs) == 8
        assert "f4999.txt" in results[1]["output"] and "record 4999" in results[5]["output"]
        overhead_ms = batch.records[0].round_trip_ms - sum(r["duration_ms"] for r in results)
        # Wall-clock overhead grows with machine load (1127 ms at load ~100), so the bound is
        # on CPU; the wall time is still recorded for the report.
        assert overhead_cpu_ms <= 1000, overhead_cpu_ms
        world.record("mission_details", "eight_command_overhead_ms", round(overhead_ms, 3))
        world.record("mission_details", "eight_command_overhead_cpu_ms", round(overhead_cpu_ms, 3))


def test_mission_offline_toolchain_and_persistent_cache(world):
    project = world.fresh_dir("mission-toolchain")
    wheelhouse = make_local_packages(project, prefix="mission")
    snapshots = []
    with mission(world, "offline_toolchain") as chat:
        run_one(world.app, chat, f"cd {shlex.quote(str(project))}")
        for index in range(2):
            venv = f"venv{index}"
            made = run_one(world.app, chat, f"{shlex.quote(sys.executable)} -m venv {venv}", owner=[APPROVE], timeout=120)
            assert made.response["exit_code"] == 0 and not made.runs[0]["allow_network"]
            install = run_one(world.app, chat, f"{venv}/bin/python -m pip --disable-pip-version-check install -v "
                              f"--no-index --find-links {shlex.quote(str(wheelhouse))} --no-build-isolation "
                              "mission-wheel-probe==1.0 mission-cache-probe==1.0", owner=[APPROVE], timeout=120)
            assert install.response["exit_code"] == 0, install.response
            assert not install.runs[0]["allow_network"]
            assert ("BUILDING_LOCAL_CACHE_PROBE" in install.response["output"]) is (index == 0)
            if index:
                assert "Using cached mission_cache_probe-1.0-py3-none-any.whl" in install.response["output"]
            cached = list((world.home / "Library/Caches/com.aiagent.shell/pip").rglob("mission_cache_probe-1.0-py3-none-any.whl"))
            assert len(cached) == 1
            snapshots.append((cached[0], cached[0].stat().st_mtime_ns, cached[0].read_bytes()))
            cli = run_one(world.app, chat, f"{venv}/bin/mission_wheel_probe; {venv}/bin/mission_cache_probe", owner=[APPROVE])
            assert cli.response["output"] == "offline wheel CLI works\ncached wheel CLI works\n"
        assert snapshots[0] == snapshots[1]


def test_mission_forty_mixed_commands_sticky_deny_and_exact_always(world):
    project = world.fresh_dir("mission-burst")
    with mission(world, "mixed_burst_40") as chat:
        run_one(world.app, chat, f"cd {shlex.quote(str(project))}")
        commands = ["touch exact-allow.txt", "touch exact-allow.txt", "touch denied.txt", "touch denied.txt"]
        answers = [("always", False), ("deny", False)]
        for index in range(36):
            commands.append(f"touch written-{index}.txt" if index % 3 == 0 else f"echo response-{index}")
            if index % 3 == 0:
                answers.append(APPROVE)
        turn = world.app.turn(chat, [call(action="run", command=c) for c in commands], owner=answers, timeout=120)
        assert len(turn.responses) == 40 and all(r.response is not None for r in turn.records)
        assert not turn.unexpected_cards and len(turn.cards) == len(answers)
        assert all(r["ok"] for i, r in enumerate(turn.responses) if i not in {2, 3})
        assert not turn.responses[2]["ok"] and not turn.responses[3]["ok"]
        assert "already denied" in turn.responses[3]["output"].lower()
        assert not (project / "denied.txt").exists()
        assert (project / "exact-allow.txt").exists()
        assert not any(r.get("timed_out") for r in turn.responses)
        again = run_one(world.app, chat, "touch exact-allow.txt")
        assert again.response["ok"] and not again.cards
        world.record("mission_details", "mixed_burst_wall_ms", round(turn.wall_s * 1000, 3))


def test_mission_disconnect_and_backend_restart_restore_explicit_cwd(world):
    project = world.fresh_dir("mission-resilience")
    with mission(world, "disconnect_and_restart") as chat:
        run_one(world.app, chat, f"cd {shlex.quote(str(project))}")
        for event in ("disconnect", "restart"):
            ScriptedModel.load([call(action="run", command="sleep 30", timeout_s=60)])
            with ScriptedModel.lock:
                record_index = len(ScriptedModel.records)
            world.owner.script([APPROVE])
            mark = world.app.mark()
            world.app.request("prompt", {"prompt": "run it", "session_id": chat}, wait=False)
            sent = world.app.wait(lambda e: e.get("ev") == "msg" and bool(shell_events([e["msg"]], "run")), since=mark)
            run_id = shell_events([sent["msg"]], "run")[0]["run_id"]
            wait_for(lambda: bool(processes_under(str(project))))
            if event == "disconnect":
                world.app.disconnect()
            else:
                world.restart_backend()
                world.app.wait(lambda e: e.get("ev") == "disconnected", since=mark)
            wait_for(lambda: not processes_under(str(project)))
            wait_for(lambda: world.app.status()["sessions"] == 0)
            assert ScriptedModel.records[record_index].response is None  # no fabricated success
            drawer = world.app.drawer(run_id)
            assert not drawer["running"] and drawer["summary"].startswith("Stopped"), drawer
            world.app.reconnect(world.capabilities)
            fresh = run_one(world.app, chat, "pwd")
            assert fresh.response["output"].strip() == str(world.home)
            moved = run_one(world.app, chat, f"cd {shlex.quote(str(project))} && pwd")
            assert moved.response["cwd"] == str(project)
            assert moved.response["output"].strip() == str(project)
