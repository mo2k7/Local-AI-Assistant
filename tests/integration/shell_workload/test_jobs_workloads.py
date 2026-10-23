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
    """The sandbox denies network unless the run is approved for it; a background
    `python3 -m http.server` is not a network command, so it can't bind. Recorded."""
    app = world.app
    port = free_port()
    turn = run_one(app, chat, f"python3 -m http.server --bind 127.0.0.1 {port}",
                   background=True, owner=[("once", False)])
    (card,) = turn.cards
    assert "runs arbitrary code (python3)" in card["reasons"]
    response = turn.response
    assert response["background"] is True and response["log_path"]
    run = turn.runs[-1]
    assert run["allow_network"] is False
    if response["ok"] is False:
        # Ruling 82f: the bind failed before the app looked for the job, so the run is
        # reported as exited at once, with the log's end, and no job is listed.
        assert "exited immediately" in response["output"], response
        assert "Operation not permitted" in response["output"]
        world.record("long_running", "http_server_loopback_bound", False)
        assert _wait_gone(world, "http.server") == []
        return
    job_id, log_path = response["job_id"], response["log_path"]
    deadline = time.monotonic() + 8
    log = ""
    while time.monotonic() < deadline:
        log = Path(log_path).read_text(errors="replace") if Path(log_path).exists() else ""
        if "Error" in log or "Serving HTTP" in log:
            break
        time.sleep(0.2)
    bound = "Serving HTTP" in log
    world.record("long_running", "http_server_loopback_bound", bound)
    world.record("long_running", "http_server_log_tail", log.strip().splitlines()[-1:] or [])
    assert not bound and "Operation not permitted" in log
    job = _wait_job(world, chat, job_id, running=False, timeout=8)
    assert job["running"] is False  # it exited on its own; the app reported it
    assert _wait_gone(world, "http.server") == []
