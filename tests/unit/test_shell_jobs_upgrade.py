"""Job status is OS metadata; log text and readiness are redacted model output."""

from __future__ import annotations

import asyncio
import json
import time
from pathlib import Path

import jsonschema
import pytest

from agent_host.adapters.tools.shell.classifier import classify
from tests.unit.test_shell_tool import h as _shell_harness_fixture

h = _shell_harness_fixture


def job_app(h, *, exit_code=None, signal=None):
    started = time.monotonic()
    answer = h.app._answer

    def respond(run_id):
        background = h.app.runs[-1]["background"]
        h.app.done = (
            {
                "background_pid": 4242,
                "log_path": str(h.proj / "job.log"),
                "exit_code": None,
                "log_device": 17,
                "log_inode": 23,
            }
            if background
            else {}
        )
        h.app.output = (
            ""
            if background
            else ("boot\nListening on 127.0.0.1\n" if time.monotonic() - started >= 1 else "boot\n")
        )
        answer(run_id)
        if exit_code is not None or signal is not None:
            h.client.handle_jobs(
                "app-1",
                {
                    "session_id": "chat-1",
                    "jobs": [
                        {
                            "run_id": h.app.runs[0]["run_id"],
                            "running": False,
                            "exit_code": exit_code,
                            "signal": signal,
                        }
                    ],
                },
            )

    h.app._answer = respond


@pytest.mark.asyncio
async def test_waits_for_redacted_ready_log_after_one_second(h):
    job_app(h)
    started = time.monotonic()
    result = await h.run(
        "sleep 30", background=True, ready_pattern=r"Listening on 127\.0\.0\.1", ready_timeout_s=3
    )
    assert result["ready"] is True and 0.9 <= time.monotonic() - started < 2.5
    assert "Listening on" in result["output"] and len(h.approver.requests) == 1
    assert all(not r["allow_network"] for r in h.app.runs)


@pytest.mark.asyncio
async def test_early_exit_status_survives_done_race_and_is_listed_once(h):
    job_app(h, exit_code=3)
    result = await h.run("exit 3", background=True, ready_pattern="never", ready_timeout_s=3)
    assert result["ready"] is False and result["exit_code"] == 3 and not result["ok"]
    assert "exited" in result["summary"].lower() and "boot" in result["output"]
    first = await h.call({"action": "jobs"})
    assert first["jobs"][0]["exit_code"] == 3 and first["jobs"][0]["signal"] is None
    assert (await h.call({"action": "jobs"}))["jobs"] == []


@pytest.mark.asyncio
async def test_logs_page_only_redacted_done_text_without_card(h):
    job_app(h)
    job = await h.run("sleep 30", background=True)
    h.app._answer = type(h.app)._answer.__get__(h.app)
    h.app.done = {}
    secret = "ghp_" + "aB0123456789" * 4
    h.app.output = "one\ntwo\n" + secret + "\nfour\n"
    h.app.stream = "DRAWER-ONLY-PRIVATE-TEXT"
    page = await h.call(
        {"action": "logs", "job_id": job["job_id"], "since_offset": 1, "tail_lines": 2}
    )
    assert page["ok"] and page["next_offset"] == 3
    assert "two" in page["output"] and secret not in page["output"]
    assert "DRAWER" not in page["output"] and "four" not in page["output"]
    final = await h.call(
        {
            "action": "logs",
            "job_id": job["job_id"],
            "since_offset": page["next_offset"],
            "tail_lines": 2,
        }
    )
    assert final["output"] == "four\n" and final["next_offset"] == 4
    assert len(h.approver.requests) == 1
    assert not h.app.runs[-1]["allow_network"] and not h.app.runs[-1]["extra_write_paths"]
    assert h.app.runs[-1].get("log_read_job_id") == job["job_id"]


@pytest.mark.asyncio
@pytest.mark.parametrize(
    "fields",
    [
        {"ready_pattern": "("},
        {"ready_pattern": "a" * 201},
        {"ready_pattern": "a", "ready_timeout_s": 0},
        {"ready_pattern": "a", "ready_timeout_s": 121},
        {"ready_pattern": "a", "ready_timeout_s": True},
    ],
)
async def test_invalid_readiness_never_launches(h, fields):
    result = await h.run("sleep 30", background=True, **fields)
    assert not result["ok"] and not h.app.runs and not h.approver.requests


@pytest.mark.asyncio
async def test_timeout_reports_not_ready_without_stopping_job(h):
    job_app(h)
    result = await h.run("sleep 30", background=True, ready_pattern="never", ready_timeout_s=1)
    assert not result["ready"] and "not ready yet" in result["summary"].lower()
    assert not h.app.controls


@pytest.mark.asyncio
async def test_readiness_cancellation_stops_original_job(h):
    job_app(h)
    task = asyncio.create_task(
        h.run("sleep 30", background=True, ready_pattern="never", ready_timeout_s=30)
    )
    for _ in range(50):
        if len(h.app.runs) >= 2:
            break
        await asyncio.sleep(0.01)
    assert not task.done()
    task.cancel()
    with pytest.raises(asyncio.CancelledError):
        await task
    assert ("stop", {"run_id": h.app.runs[0]["run_id"], "session_id": "chat-1"}) in h.app.controls


@pytest.mark.asyncio
async def test_catastrophic_pattern_has_real_cpu_timeout(h):
    job_app(h)
    # Install the large redacted log after launch; pattern must terminate with a clear error.
    initial = type(h.app)._answer.__get__(h.app)

    def hostile_log(run_id):
        h.app.done = (
            {
                "background_pid": 4242,
                "log_path": str(h.proj / "job.log"),
                "exit_code": None,
                "log_device": 17,
                "log_inode": 23,
            }
            if h.app.runs[-1]["background"]
            else {}
        )
        h.app.output = "" if h.app.runs[-1]["background"] else "a" * 20000 + "!"
        initial(run_id)

    h.app._answer = hostile_log
    started = time.monotonic()
    result = await h.run("sleep 30", background=True, ready_pattern="(a+)+$", ready_timeout_s=2)
    assert time.monotonic() - started < 1
    assert not result["ready"] and "pattern" in result["summary"].lower()


@pytest.mark.asyncio
async def test_unknown_job_or_bad_offset_never_reads(h):
    for fields in (
        {"job_id": "foreign"},
        {"job_id": "foreign", "since_offset": -1},
        {"job_id": "foreign", "tail_lines": 501},
    ):
        assert not (await h.call({"action": "logs", **fields}))["ok"]
    assert not h.app.runs


def test_python_http_server_explicitly_requests_network(tmp_path):
    for command in (
        "python3 -m http.server --bind 127.0.0.1 8000",
        "python3 -u -m http.server --bind 127.0.0.1 8000",
    ):
        result = classify(command, cwd=tmp_path, allowed_roots=[tmp_path], home=tmp_path)
        assert result.network and not result.read_only


def test_job_schema_bounds():
    schema = json.loads((Path(__file__).parents[2] / "schemas/shell.json").read_text())
    jsonschema.validate(
        {
            "action": "run",
            "command": "sleep 2",
            "background": True,
            "ready_pattern": "ready",
            "ready_timeout_s": 1,
        },
        schema,
    )
    jsonschema.validate(
        {"action": "logs", "job_id": "j", "tail_lines": 500, "since_offset": 0}, schema
    )


@pytest.mark.asyncio
async def test_live_job_limit_refuses_without_evicting_stop_authority(h):
    from agent_host.adapters.tools.shell.session_client import ShellJob

    session = h.client.existing_session("chat-1")
    for i in range(50):
        session.jobs[str(i)] = ShellJob(command="sleep 30", started_at=0, pid=i + 1)
    result = await h.run("sleep 30", background=True)
    assert not result["ok"] and not h.app.runs and len(session.jobs) == 50


@pytest.mark.asyncio
async def test_readiness_options_are_invalid_without_background(h):
    result = await h.run("pwd", ready_pattern="ready")
    assert not result["ok"] and not h.app.runs


@pytest.mark.asyncio
async def test_logs_keep_original_git_section_filter(h):
    from tests.unit.test_shell_tool import _stub

    job_app(h)
    h.plugin.configure(
        classify_fn=lambda *a, **kw: _stub(read_only=True, output_filter="git_sensitive")
    )
    job = await h.run("git diff", background=True)
    h.app._answer = type(h.app)._answer.__get__(h.app)
    h.app.done = {}
    h.app.output = "diff --git a/.env b/.env\n--- a/.env\n+++ b/.env\n+PRIVATE_UNPATTERNED_VALUE\n"
    result = await h.call({"action": "logs", "job_id": job["job_id"]})
    assert "PRIVATE_UNPATTERNED_VALUE" not in result["output"]


@pytest.mark.asyncio
async def test_logs_with_capture_gaps_fail_closed(h):
    job_app(h)
    job = await h.run("sleep 30", background=True)
    h.app._answer = type(h.app)._answer.__get__(h.app)
    h.app.done = {"output_has_gaps": True}
    h.app.output = "PRIVATE_FRAGMENT"
    result = await h.call({"action": "logs", "job_id": job["job_id"]})
    assert not result["ok"] and "PRIVATE_FRAGMENT" not in result["output"]


def test_job_fixture_matches_protocol_and_backend(h):
    from agent_host.adapters.tools.shell.session_client import ShellJob
    import re

    root = Path(__file__).parents[2]
    fixture = json.loads((root / "tests/fixtures/shell/protocol/shell_jobs.json").read_text())
    section = (
        (root / "docs/shell-protocol.md").read_text().split("<!-- example: shell.jobs -->", 1)[1]
    )
    assert json.loads(re.search(r"```json\n(.*?)\n```", section, re.S).group(1)) == fixture
    session = h.client.existing_session("chat-1")
    for job_id in ("a", "b"):
        session.jobs[job_id] = ShellJob(command="sleep 30", started_at=0)
    assert h.client.handle_jobs("app-1", fixture)
    assert session.jobs["b"].exit_code == 3 and session.jobs["b"].signal is None
    assert [job["job_id"] for job in h.client.jobs(session)] == ["a", "b"]
    assert [job["job_id"] for job in h.client.jobs(session)] == ["a"]


@pytest.mark.asyncio
async def test_live_log_cursor_does_not_skip_an_appended_partial_line(h):
    job_app(h)
    job = await h.run("sleep 30", background=True)
    h.app._answer = type(h.app)._answer.__get__(h.app)
    h.app.done = {}
    h.app.output = "one\npart"
    first = await h.call({"action": "logs", "job_id": job["job_id"], "since_offset": 0})
    assert first["output"] == "one\npart" and first["next_offset"] == 1
    h.app.output = "one\npartial\n"
    second = await h.call(
        {"action": "logs", "job_id": job["job_id"], "since_offset": first["next_offset"]}
    )
    assert second["output"] == "partial\n" and second["next_offset"] == 2


@pytest.mark.parametrize("replacement", [None, "symlink", "hardlink", "regular"])
def test_pinned_log_reader_refuses_replacements(tmp_path, replacement):
    import os
    import subprocess
    from agent_host.adapters.tools.shell.jobs import pinned_read_command

    log = tmp_path / "job.log"
    log.write_text("original log\n")
    with log.open("rb") as pinned:
        st = os.fstat(pinned.fileno())
        command = pinned_read_command(str(log), st.st_dev, st.st_ino)
        secret = tmp_path / "secret"
        secret.write_text("PRIVATE-SENTINEL\n")
        if replacement:
            log.unlink()
            if replacement == "symlink":
                log.symlink_to(secret)
            elif replacement == "hardlink":
                os.link(secret, log)
            else:
                log.write_text("PRIVATE-SENTINEL\n")
        result = subprocess.run(
            ["/bin/bash", "--noprofile", "--norc", "-c", command],
            capture_output=True,
            text=True,
            timeout=5,
        )
    if replacement:
        assert result.returncode != 0 and "PRIVATE-SENTINEL" not in result.stdout
    else:
        assert result.returncode == 0 and result.stdout == "original log\n"


@pytest.mark.asyncio
async def test_logs_without_pinned_identity_fail_closed(h):
    h.app.done = {"background_pid": 4242, "log_path": str(h.proj / "job.log")}
    job = await h.run("sleep 30", background=True)
    count = len(h.app.runs)
    result = await h.call({"action": "logs", "job_id": job["job_id"]})
    assert not result["ok"] and len(h.app.runs) == count


@pytest.mark.asyncio
async def test_readiness_signal_uses_normal_model_result_format(h):
    job_app(h, signal=15)
    result = await h.run("sleep 30", background=True, ready_pattern="never", ready_timeout_s=3)
    assert result["ready"] is False and not result["ok"]
    assert result["exit_code"] is None and result["signal"] == "SIGTERM"
