"""Workload 4: long-running and background commands — a dev server, ``tail -f``, a
two-minute job under a 2 s timeout, and background jobs listed, stopped and gone."""

from __future__ import annotations

import time
from pathlib import Path

import pytest

from tests.integration.shell_workload.workload import call, free_port, processes_under, run_one

pytestmark = pytest.mark.e2e_shell


@pytest.fixture(scope="module")
def jobdir(world) -> Path:
    return world.fresh_dir("jobs")


@pytest.fixture
def chat(world, jobdir) -> str:
    chat = world.app.new_chat()
    run_one(world.app, chat, f"cd {jobdir}")
    return chat


def _alive(world, needle: str) -> list[str]:
    return [p for p in processes_under(str(world.root)) if needle in p]


def _wait_gone(world, needle: str, timeout: float = 5.0) -> list[str]:
    deadline = time.monotonic() + timeout
    alive = _alive(world, needle)
    while alive and time.monotonic() < deadline:
        time.sleep(0.1)
        alive = _alive(world, needle)
    return alive


def _jobs(world, chat: str) -> list[dict]:
    turn = world.app.turn(chat, [call(action="jobs")])
    return turn.response["jobs"]


def _wait_job(world, chat: str, job_id: str, running: bool, timeout: float = 5.0) -> dict:
    deadline = time.monotonic() + timeout
    while True:
        job = next(j for j in _jobs(world, chat) if j["job_id"] == job_id)
        if job["running"] is running or time.monotonic() > deadline:
            return job
        time.sleep(0.2)


def test_two_minute_job_with_a_2s_timeout_is_killed(world, chat) -> None:
    t0 = time.perf_counter()
    turn = run_one(world.app, chat, "sleep 120", timeout_s=2, owner=[("once", False)])
    elapsed = time.perf_counter() - t0
    response = turn.response
    (card,) = turn.cards  # sleep isn't a known read-only program
    assert card["risk"] == "medium"
    assert response["timed_out"] is True and response["ok"] is False
    assert response["exit_code"] is None
    assert 2.0 <= elapsed < 8.0
    assert _wait_gone(world, "sleep 120") == []
    world.record("long_running", "sleep120_timeout2_wall_s", round(elapsed, 2))
    world.record("long_running", "sleep120_timeout2_reported", {
        k: response.get(k) for k in ("exit_code", "timed_out", "stopped", "duration_ms")})


def test_tail_follow_in_the_foreground_times_out_card_less(world, jobdir, chat) -> None:
    (jobdir / "app.log").write_text("boot\n")
    turn = run_one(world.app, chat, "tail -f app.log", timeout_s=2)
    assert turn.cards == []  # read-only: no card, bounded by its own timeout
    assert turn.response["timed_out"] is True and "boot" in turn.response["output"]
    assert _wait_gone(world, "tail -f app.log") == []


def test_background_job_listed_stopped_and_gone(world, jobdir, chat) -> None:
    app = world.app
    (jobdir / "server.log").write_text("listening\n")
    turn = run_one(app, chat, "tail -f server.log", background=True, owner=[("once", False)])
    (card,) = turn.cards
    assert card["offers_always"] is False  # a background job is never "always allowed"
    assert any("keeps running in the background" in r for r in card["reasons"])
    response = turn.response
    assert response["ok"] is True and response["background"] is True
    job_id = response["job_id"]
    assert Path(response["log_path"]).name.startswith("job-")
    assert _alive(world, "tail -f server.log"), "the job isn't running"

    job = _wait_job(world, chat, job_id, running=True)
    assert job["running"] is True and job["command"] == "tail -f server.log"
    drawer_jobs = app.status()["drawer_jobs"]
    assert [j["run_id"] for j in drawer_jobs] == [job_id]

    stop = app.turn(chat, [call(action="stop", job_id=job_id)])
    assert stop.response["ok"] is True
    assert _wait_job(world, chat, job_id, running=False)["running"] is False
    assert _wait_gone(world, "tail -f server.log") == []
    assert app.status()["drawer_jobs"] == []
    # a job id from another chat can't be stopped from here
    other = app.new_chat()
    refused = app.turn(other, [call(action="stop", job_id=job_id)])
    assert refused.response["ok"] is False


def test_dev_server_on_loopback(world, jobdir, chat) -> None:
    app = world.app
    port = free_port()
    turn = run_one(app, chat, f"python3 -u -m http.server --bind 127.0.0.1 {port}",
                   background=True, ready_pattern="Serving HTTP", ready_timeout_s=10,
                   owner=[("once", False)])
    (card,) = turn.cards
    assert any(reason.startswith("uses the network") and reason.endswith("(http.server)")
               for reason in card["reasons"])
    response = turn.response
    assert response["ok"] and response["ready"] and response["background"]
    assert turn.runs[0]["allow_network"] is True
    job_id = response["job_id"]
    logs = app.turn(chat, [call(action="logs", job_id=job_id, tail_lines=10)])
    assert logs.cards == [] and "Serving HTTP" in logs.response["output"]
    assert logs.response["next_offset"] >= 1
    stop = app.turn(chat, [call(action="stop", job_id=job_id)])
    assert stop.response["ok"]
    job = _wait_job(world, chat, job_id, running=False)
    assert job["signal"] in {15, 9} and job["exit_code"] is None
    assert _jobs(world, chat) == []
    assert _wait_gone(world, f"http.server --bind 127.0.0.1 {port}") == []
    world.record("long_running", "http_server_loopback_bound", True)


def test_background_actual_exit_and_log_tail(world, chat) -> None:
    turn = run_one(world.app, chat, "echo boot; sleep 0.4; exit 3", background=True,
                   ready_pattern="never", ready_timeout_s=5, owner=[("once", False)])
    assert not turn.response["ready"] and not turn.response["ok"]
    assert turn.response["exit_code"] == 3 and "boot" in turn.response["output"]
    job = _jobs(world, chat)[0]
    assert job["running"] is False and job["exit_code"] == 3
    assert _jobs(world, chat) == []
    log = world.app.turn(chat, [call(action="logs", job_id=job["job_id"], since_offset=0)])
    assert log.response["ok"] and log.response["output"] == "boot\n"


@pytest.mark.parametrize("replacement", ["symlink", "hardlink", "regular"])
def test_logs_refuses_replaced_original_file(world, jobdir, chat, replacement):
    import os

    turn = run_one(world.app, chat, "echo READY; sleep 30", background=True,
                   ready_pattern="READY", owner=[("once", False)])
    assert turn.response["ready"]
    job_id = turn.response["job_id"]
    try:
        log = Path(turn.response["log_path"])
        secret = jobdir / ("private-" + replacement)
        secret.write_text("PRIVATE-REPLACEMENT-SENTINEL\n")
        log.unlink()
        if replacement == "symlink":
            log.symlink_to(secret)
        elif replacement == "hardlink":
            os.link(secret, log)
        else:
            log.write_text(secret.read_text())
        result = world.app.turn(chat, [call(action="logs", job_id=job_id)]).response
        assert not result["ok"] and "PRIVATE-REPLACEMENT-SENTINEL" not in result["output"]
    finally:
        world.app.turn(chat, [call(action="stop", job_id=job_id)])
    assert _wait_gone(world, "echo READY; sleep 30") == []


def test_logs_reports_observed_rotation_reset(world, chat):
    turn = run_one(world.app, chat, "printf 'one\\ntwo\\nthree\\n'; sleep 30", background=True,
                   ready_pattern="three", owner=[("once", False)])
    assert turn.response["ready"]
    job_id = turn.response["job_id"]
    try:
        page = world.app.turn(chat, [call(action="logs", job_id=job_id, since_offset=0)]).response
        assert page["next_offset"] == 3
        # Match native rotation's in-place truncation; identity stays pinned.
        Path(turn.response["log_path"]).write_text("new\n")
        reset = world.app.turn(chat, [call(action="logs", job_id=job_id,
                                          since_offset=page["next_offset"])]).response
        assert reset["ok"] and reset["log_reset"] and reset["next_offset"] == 1
        fresh = world.app.turn(chat, [call(action="logs", job_id=job_id, since_offset=0)]).response
        assert fresh["output"] == "new\n"
    finally:
        world.app.turn(chat, [call(action="stop", job_id=job_id)])


@pytest.mark.parametrize("log_ref", ["expired-job", "", 12, True])
def test_native_refuses_missing_or_invalid_log_binding(world, chat, log_ref):
    import uuid

    seed = run_one(world.app, chat, "pwd")
    run_id = "shell-log-binding-" + uuid.uuid4().hex
    payload = dict(seed.runs[0], run_id=run_id, command="echo MUST-NOT-RUN",
                   log_read_job_id=log_ref)
    start = world.app.mark()
    world.app.op({"op": "inject", "action": "run", "payload": payload})
    done = world.app.wait(lambda e: e.get("ev") == "done_sent"
                          and e["params"].get("run_id") == run_id, since=start)["params"]
    assert done["refused"] and "MUST-NOT-RUN" not in done["output"]



def test_ready_wait_observes_a_late_real_log(world, chat):
    started = time.perf_counter()
    turn = run_one(world.app, chat,
                   "echo boot; sleep 1; echo Listening-on-127.0.0.1; sleep 30",
                   background=True, ready_pattern="Listening-on-127.0.0.1",
                   ready_timeout_s=5, owner=[("once", False)])
    elapsed = time.perf_counter() - started
    assert turn.response["ready"] and 1 <= elapsed < 3
    world.record("long_running", "delayed_readiness_s", round(elapsed, 3))
    stop = world.app.turn(chat, [call(action="stop", job_id=turn.response["job_id"])])
    assert stop.response["ok"]
    assert _wait_gone(world, "echo Listening-on-127.0.0.1") == []
