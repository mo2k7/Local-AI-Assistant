"""The backend's shell IPC client (S4a): one run = ``shell.run`` out, streamed
``shell.output`` and one ``shell.done`` back. Fake app only (no real shell).
"""

from __future__ import annotations

import asyncio
import re
from pathlib import Path
from typing import Any

import pytest

from agent_host.adapters.tools.shell.session_client import ShellSessionClient

ADDR = "app-1"


class FakeApp:
    """Records what the backend sends; tests answer through the client's handlers."""

    def __init__(self, deliver: bool = True) -> None:
        self.events: list[tuple[str, dict[str, Any]]] = []
        self.controls: list[tuple[str, dict[str, Any]]] = []
        self.deliver = deliver
        self.connected = True

    async def send_event(self, action: str, payload: dict[str, Any]) -> bool:
        self.events.append((action, payload))
        return self.deliver

    async def send_control(self, action: str, payload: dict[str, Any]) -> bool:
        self.controls.append((action, payload))
        return self.connected

    def is_connected(self) -> bool:
        return self.connected

    def run_ids(self) -> list[str]:
        return [p["run_id"] for a, p in self.events if a == "run"]


def make_client(**kw: Any) -> ShellSessionClient:
    defaults = dict(home="/Users/me", base_path="/usr/bin:/bin", allowed_roots=["/Users/me"],
                    done_grace_s=0.2, stop_wait_s=0.2, background_start_s=0.2, poll_s=0.01)
    defaults.update(kw)
    return ShellSessionClient(**defaults)


async def start_run(client: ShellSessionClient, app: FakeApp, session, **kw: Any):
    args = dict(command="echo hi", timeout_s=5, background=False)
    args.update(kw)
    before = len(app.run_ids())
    task = asyncio.create_task(client.run(
        session, send_event=app.send_event, send_control=app.send_control,
        client_connected=app.is_connected, **args,
    ))
    for _ in range(200):
        if len(app.run_ids()) > before:
            break
        await asyncio.sleep(0.001)
    return task, app.run_ids()[-1]


def done(run_id: str, **kw: Any) -> dict[str, Any]:
    payload = dict(run_id=run_id, exit_code=0, duration_ms=12, cwd="/Users/me/proj",
                   timed_out=False, stopped=False, refused=None, truncated_bytes=0,
                   output="", output_truncated_bytes=0)
    payload.update(kw)
    return payload


@pytest.mark.asyncio
async def test_run_sends_full_envelope_and_takes_output_from_done():
    client, app = make_client(), FakeApp()
    session = client.session("chat-1", ADDR)
    task, run_id = await start_run(
        client, app, session, command="git status", timeout_s=30,
        extra_write_paths=("/x/.git",), allow_network=True, allow_open=False,
        privileged_argv=(), env_overrides={"GIT_NO_LAZY_FETCH": "1"},
    )
    action, payload = app.events[0]
    assert action == "run"
    assert payload == {
        "run_id": run_id, "session_id": "chat-1", "command": "git status", "timeout_s": 30,
        "background": False, "extra_write_paths": ["/x/.git"], "allow_network": True,
        "allow_open": False, "privileged": False, "privileged_argv": [], "git_argv": [],
        "env_overrides": {"GIT_NO_LAZY_FETCH": "1"}, "base_path": "/usr/bin:/bin",
        "allowed_roots": ["/Users/me"], "home": "/Users/me", "cwd": "/Users/me",
        "hard_denied_writes": [],
    }
    assert client.handle_output(ADDR, {"run_id": run_id, "text": "a", "seq": 1})
    assert client.handle_output(ADDR, {"run_id": run_id, "text": "b", "seq": 2})
    assert client.handle_done(ADDR, done(run_id, output="AB\n", output_truncated_bytes=4))
    outcome = await task
    # Ruling 62h: the model's text is shell.done.output; the stream is only counted.
    assert outcome.output is not None and outcome.output.text() == "AB\n"
    assert outcome.streamed_chars == 2 and outcome.output_truncated_bytes == 4
    assert outcome.exit_code == 0 and outcome.cwd == "/Users/me/proj"
    assert session.cwd == "/Users/me/proj"  # carried for the next classification


@pytest.mark.asyncio
async def test_install_protection_is_immutable_and_sent_with_every_run():
    paths = ["/fixture/backend", "/fixture/python"]
    client, app = make_client(hard_denied_writes=paths), FakeApp()
    paths.clear()
    task, run_id = await start_run(client, app, client.session("chat", ADDR))
    assert app.events[0][1]["hard_denied_writes"] == ["/fixture/backend", "/fixture/python"]
    assert client.handle_done(ADDR, done(run_id))
    await task


@pytest.mark.asyncio
async def test_late_duplicate_and_foreign_messages_are_ignored():
    client, app = make_client(), FakeApp()
    session = client.session("chat-1", ADDR)
    task, run_id = await start_run(client, app, session)
    assert not client.handle_output("someone-else", {"run_id": run_id, "text": "evil"})
    assert client.handle_output(ADDR, {"run_id": run_id, "text": "1", "seq": 1})
    assert not client.handle_output(ADDR, {"run_id": run_id, "text": "1", "seq": 1})  # dup
    assert not client.handle_output(ADDR, {"run_id": "nope", "text": "x"})
    assert not client.handle_done("someone-else", done(run_id, exit_code=7))
    assert client.handle_done(ADDR, done(run_id, exit_code=3, output="1"))
    assert not client.handle_done(ADDR, done(run_id, exit_code=9, output="evil"))  # dup
    assert not client.handle_output(ADDR, {"run_id": run_id, "text": "late"})
    outcome = await task
    assert outcome.exit_code == 3 and outcome.output is not None
    assert outcome.output.text() == "1" and outcome.streamed_chars == 1
    # after the run, its id is unknown: nothing more is accepted
    assert not client.handle_done(ADDR, done(run_id))


@pytest.mark.asyncio
async def test_output_is_bounded_head_and_tail():
    client, app = make_client(output_keep_chars=10), FakeApp()
    session = client.session("chat-1", ADDR)
    task, run_id = await start_run(client, app, session)
    for i in range(100):
        client.handle_output(ADDR, {"run_id": run_id, "text": f"{i:03d}"})
    client.handle_done(ADDR, done(run_id, output="".join(f"{i:03d}" for i in range(100))))
    outcome = await task
    out = outcome.output
    assert out is not None and outcome.streamed_chars == 300
    assert out.overflowed and out.total_chars == 300
    assert out.head == "0000010020" and out.tail.endswith("099") and len(out.tail) <= 10


@pytest.mark.asyncio
async def test_undelivered_run_is_an_error_without_waiting():
    client, app = make_client(), FakeApp(deliver=False)
    session = client.session("chat-1", ADDR)
    outcome = await client.run(session, command="ls", timeout_s=100, background=False,
                               send_event=app.send_event, send_control=app.send_control,
                               client_connected=app.is_connected)
    assert outcome.error and "app" in outcome.error.lower()


@pytest.mark.asyncio
async def test_no_done_times_out_sends_stop_and_reports():
    client, app = make_client(), FakeApp()
    session = client.session("chat-1", ADDR)
    outcome = await client.run(session, command="sleep 1e9", timeout_s=0.05, background=False,
                               send_event=app.send_event, send_control=app.send_control,
                               client_connected=app.is_connected)
    assert outcome.timed_out and outcome.error
    assert [a for a, _ in app.controls] == ["stop"]
    assert app.controls[0][1]["run_id"] == app.run_ids()[0]


@pytest.mark.asyncio
async def test_done_after_stop_is_used():
    client, app = make_client(stop_wait_s=2.0), FakeApp()
    session = client.session("chat-1", ADDR)

    async def answer_stop():
        while not app.controls:
            await asyncio.sleep(0.005)
        client.handle_done(ADDR, done(app.run_ids()[0], exit_code=None, stopped=True))

    outcome, _ = await asyncio.gather(
        client.run(session, command="yes", timeout_s=0.05, background=False,
                   send_event=app.send_event, send_control=app.send_control,
                   client_connected=app.is_connected),
        answer_stop(),
    )
    assert outcome.timed_out and outcome.stopped and outcome.exit_code is None
    assert outcome.error is None


@pytest.mark.asyncio
async def test_disconnect_mid_run_is_an_error():
    client, app = make_client(), FakeApp()
    session = client.session("chat-1", ADDR)
    task, _ = await start_run(client, app, session, timeout_s=60)
    app.connected = False
    outcome = await asyncio.wait_for(task, 2.0)
    assert outcome.error and "disconnect" in outcome.error.lower()


@pytest.mark.asyncio
async def test_forget_client_fails_running_runs_and_drops_sessions():
    client, app = make_client(), FakeApp()
    session = client.session("chat-1", ADDR)
    session.cwd = "/Users/me/elsewhere"
    task, _ = await start_run(client, app, session, timeout_s=60)
    client.forget_client(ADDR)
    outcome = await asyncio.wait_for(task, 2.0)
    assert outcome.error and "disconnect" in outcome.error.lower()
    assert client.session("chat-1", ADDR).cwd == "/Users/me"  # fresh state after reconnect


@pytest.mark.asyncio
async def test_cancelling_the_prompt_stops_the_run():
    client, app = make_client(), FakeApp()
    session = client.session("chat-1", ADDR)
    task, run_id = await start_run(client, app, session, timeout_s=60)
    task.cancel()
    with pytest.raises(asyncio.CancelledError):
        await task
    assert app.controls == [("stop", {"run_id": run_id, "session_id": "chat-1"})]
    assert not client.handle_output(ADDR, {"run_id": run_id, "text": "late"})


class _SlowDelivery(FakeApp):
    """The app already has ``shell.run`` while the backend's send still finishes its own
    bookkeeping (the outbox's mark_sent hop, slow on a loaded machine)."""

    def __init__(self) -> None:
        super().__init__()
        self.hold = asyncio.Event()

    async def send_event(self, action: str, payload: dict[str, Any]) -> bool:
        self.events.append((action, payload))
        await self.hold.wait()
        return True


@pytest.mark.asyncio
async def test_a_cancel_while_the_run_is_still_being_sent_stops_it():
    """An interrupt, the owner's Stop or a prompt cancel that lands after the app received
    ``shell.run`` but before the send returned must still send ``shell.stop``: otherwise the
    command keeps running in the app with nothing waiting for it. (A stop for a run the app
    never got is ignored, shell protocol §2.2.)"""
    client, app = make_client(), _SlowDelivery()
    session = client.session("chat-1", ADDR)
    task, run_id = await start_run(client, app, session, timeout_s=60)
    task.cancel()
    with pytest.raises(asyncio.CancelledError):
        await task
    assert app.controls == [("stop", {"run_id": run_id, "session_id": "chat-1"})]
    assert not client.handle_output(ADDR, {"run_id": run_id, "text": "late"})


@pytest.mark.asyncio
async def test_end_session_sends_shell_end_and_fails_runs():
    client, app = make_client(), FakeApp()
    session = client.session("chat-1", ADDR)
    task, _ = await start_run(client, app, session, timeout_s=60)
    await client.end_session("chat-1")
    outcome = await asyncio.wait_for(task, 2.0)
    assert outcome.error and "ended" in outcome.error.lower()
    assert ("end", {"session_id": "chat-1"}) in app.controls


@pytest.mark.asyncio
async def test_end_unknown_session_sends_nothing():
    client = make_client()
    await client.end_session("never-used")  # no error, nothing to send


@pytest.mark.asyncio
async def test_path_tracking_known_reported_and_unknown():
    client, app = make_client(), FakeApp()
    session = client.session("chat-1", ADDR)
    assert session.path == "/usr/bin:/bin"  # fresh session: the base PATH we sent
    task, run_id = await start_run(client, app, session, may_change_env=True)
    client.handle_done(ADDR, done(run_id, path="/Users/me/proj/.venv/bin:/usr/bin:/bin"))
    await task
    assert session.path == "/Users/me/proj/.venv/bin:/usr/bin:/bin"
    task, run_id = await start_run(client, app, session, may_change_env=True)
    client.handle_done(ADDR, done(run_id))  # app didn't report PATH after a risky run
    await task
    assert session.path is None


@pytest.mark.asyncio
async def test_background_run_becomes_a_job_and_jobs_snapshot_updates_it():
    client, app = make_client(), FakeApp()
    session = client.session("chat-1", ADDR)
    task, run_id = await start_run(client, app, session, command="npm run dev",
                                   background=True)
    client.handle_done(ADDR, done(run_id, exit_code=None, background_pid=4242,
                                  log_path="/tmp/job.log"))
    outcome = await task
    assert outcome.background_pid == 4242
    jobs = client.jobs(session)
    assert jobs[0]["job_id"] == run_id and jobs[0]["running"] is True
    assert jobs[0]["command"] == "npm run dev"
    assert client.handle_jobs(ADDR, {"session_id": "chat-1",
                                     "jobs": [{"run_id": run_id, "running": False,
                                               "exit_code": 0}]})
    ended = client.jobs(session)
    assert ended[0]["running"] is False
    assert ended[0]["exit_code"] == 0
    assert client.jobs(session) == []
    assert not client.handle_jobs("someone-else", {"session_id": "chat-1", "jobs": []})


@pytest.mark.asyncio
async def test_stop_job_only_for_this_sessions_jobs():
    client, app = make_client(), FakeApp()
    session = client.session("chat-1", ADDR)
    task, run_id = await start_run(client, app, session, background=True)
    client.handle_done(ADDR, done(run_id, exit_code=None, background_pid=1))
    await task
    other = client.session("chat-2", ADDR)
    assert await client.stop_job(other, run_id, app.send_control) is False
    assert await client.stop_job(session, run_id, app.send_control) is True
    assert app.controls[-1] == ("stop", {"run_id": run_id, "session_id": "chat-1"})


@pytest.mark.asyncio
async def test_session_lru_bound_ends_the_oldest():
    client, app = make_client(max_sessions=2), FakeApp()
    for sid in ("a", "b"):
        s = client.session(sid, ADDR)
        task, run_id = await start_run(client, app, s)
        client.handle_done(ADDR, done(run_id))
        await task
    client.session("c", ADDR)
    for _ in range(50):
        if ("end", {"session_id": "a"}) in app.controls:
            break
        await asyncio.sleep(0.005)
    assert ("end", {"session_id": "a"}) in app.controls


@pytest.mark.asyncio
async def test_malformed_done_fields_are_coerced_safely():
    client, app = make_client(), FakeApp()
    session = client.session("chat-1", ADDR)
    task, run_id = await start_run(client, app, session)
    client.handle_done(ADDR, {"run_id": run_id, "exit_code": True, "duration_ms": "x",
                              "cwd": "relative/dir", "timed_out": "yes", "refused": 5,
                              "truncated_bytes": -3})
    outcome = await task
    assert outcome.exit_code is None and outcome.duration_ms == 0
    assert outcome.timed_out is False and outcome.refused is None
    assert outcome.truncated_bytes == 0
    assert session.cwd == "/Users/me"  # a relative cwd is never trusted


@pytest.mark.asyncio
async def test_session_owned_by_new_client_is_reset():
    client = make_client()
    s = client.session("chat-1", ADDR)
    s.cwd = "/Users/me/x"
    assert client.session("chat-1", "app-2").cwd == "/Users/me"


# ---------------------------------------------------------------------------
# docs/shell-protocol.md stays in sync with the wire
# ---------------------------------------------------------------------------

_DOC = Path(__file__).resolve().parents[2] / "docs" / "shell-protocol.md"


def _table_fields(heading: str) -> list[str]:
    text = _DOC.read_text(encoding="utf-8")
    section = text.split(heading, 1)[1].split("\n#", 1)[0]
    return re.findall(r"^\| `([a-z_]+)` \|", section, flags=re.MULTILINE)


@pytest.mark.asyncio
async def test_protocol_doc_lists_exactly_the_shell_run_fields():
    client, app = make_client(), FakeApp()
    session = client.session("chat-1", ADDR)
    # Union of legal envelopes: log reads and scoped egress are intentionally disjoint.
    task, run_id = await start_run(client, app, session, log_read_job_id="retained-job")
    client.handle_done(ADDR, done(run_id))
    await task
    from agent_host.adapters.tools.shell.egress_proxy import EgressProxy
    proxy = await EgressProxy().start(frozenset({"example.com"}), run_id="contract")
    task2, id2 = await start_run(client, app, session, allow_network=True, egress=proxy)
    client.handle_done(ADDR, done(id2))
    await task2
    task3, id3 = await start_run(client, app, session, vm=True, vm_install=True,
                                 mac_tickets=[{"ticket_id": "t"}])
    client.handle_done(ADDR, done(id3))
    await task3
    task4, id4 = await start_run(client, app, session, vm="edit",
                                 vm_workspace={"id": "task-1", "refresh": []},
                                 vm_proxy={"port": 1, "user": "shell", "password": "p" * 20},
                                 write_roots=["/Users/o/site"],  # a project's run (slice B)
                                 visible_roots=["/Users/o/ref", "/Users/o/site"])  # slice C
    client.handle_done(ADDR, done(id4))
    await task4
    assert set(_table_fields("### 2.1 `shell.run`")) == (
        set(app.events[0][1]) | set(app.events[1][1]) | set(app.events[2][1])
        | set(app.events[3][1]))
    assert app.events[3][1]["vm"] == "edit" and "vm_workspace" not in app.events[2][1]
    assert "network_proxy_port" not in app.events[0][1]
    assert "log_read_job_id" not in app.events[1][1]
    # Agent environment: `vm` is sent only when set, so older apps see no new field.
    assert "vm" not in app.events[0][1] and "vm" not in app.events[1][1]
    assert app.events[2][1]["vm"] is True


def test_protocol_doc_lists_every_shell_done_field_the_backend_reads():
    import inspect

    from agent_host.adapters.tools.shell import session_client

    source = inspect.getsource(session_client)
    read = set(re.findall(r'params\.get\("([a-z_]+)"\)', source)) - {"run_id", "text", "seq",
                                                                    "session_id", "jobs"}
    documented = set(_table_fields("### 3.2 `shell.done`"))
    header = _DOC.read_text(encoding="utf-8").split("### 3.2 `shell.done`", 1)[1]
    signature = header.split("\n\n", 2)[1]
    assert read <= documented | set(re.findall(r"([a-z_]+)\??[,}]", signature))
    assert {"path", "hint", "background_pid", "log_path"} <= documented


# ---------------------------------------------------------------------------
# Fix round 1 (M2, M3)
# ---------------------------------------------------------------------------


@pytest.mark.asyncio
async def test_seq_may_start_at_zero():
    client, app = make_client(), FakeApp()
    session = client.session("chat-1", ADDR)
    task, run_id = await start_run(client, app, session)
    assert client.handle_output(ADDR, {"run_id": run_id, "text": "FIRST ", "seq": 0})
    assert client.handle_output(ADDR, {"run_id": run_id, "text": "SECOND", "seq": 1})
    assert not client.handle_output(ADDR, {"run_id": run_id, "text": "again", "seq": 0})
    client.handle_done(ADDR, done(run_id))
    assert (await task).streamed_chars == len("FIRST SECOND")


def test_jobs_snapshot_with_bad_run_ids_is_ignored_safely():
    client = make_client()
    client.session("chat-1", ADDR)
    assert client.handle_jobs(ADDR, {"session_id": "chat-1", "jobs": [
        {"run_id": ["unhashable"], "running": True}, {"run_id": {"x": 1}}, "junk", None,
    ]})


# ---------------------------------------------------------------------------
# Ruling 62h: shell.done.output is the model's text; the stream is never kept
# ---------------------------------------------------------------------------

_FIXTURES = Path(__file__).resolve().parents[1] / "fixtures" / "shell" / "protocol"
_EXAMPLE_RE = re.compile(r"<!-- example: ([\w.]+) -->\n```json\n(.*?)\n```", re.DOTALL)
_EXAMPLE_FIXTURES = {
    "shell.output": "shell_output.json",
    "shell.done": "shell_done.json",
    "shell.done.truncated": "shell_done_truncated.json",
    "shell.done.background": "shell_done_background.json",
    "shell.done.selected": "shell_done_selected.json",
    "shell.structured": "shell_structured.json",
    "shell.output.result": "shell_output_result.json",
    "shell.jobs": "shell_jobs.json",
}


def _fixture(name: str) -> dict[str, Any]:
    import json

    return json.loads((_FIXTURES / name).read_text(encoding="utf-8"))


def test_protocol_doc_examples_are_the_fixtures() -> None:
    import json

    examples = {name: json.loads(body)
                for name, body in _EXAMPLE_RE.findall(_DOC.read_text(encoding="utf-8"))}
    assert set(examples) == set(_EXAMPLE_FIXTURES)
    for name, fixture in _EXAMPLE_FIXTURES.items():
        assert examples[name] == _fixture(fixture), name
    assert sorted(p.name for p in _FIXTURES.glob("*.json")) == sorted(
        _EXAMPLE_FIXTURES.values())


@pytest.mark.asyncio
@pytest.mark.parametrize("fixture", ["shell_done.json", "shell_done_truncated.json",
                                     "shell_done_background.json", "shell_done_selected.json"])
async def test_fixture_done_messages_are_read_as_documented(fixture: str) -> None:
    client, app = make_client(), FakeApp()
    session = client.session("chat-1", ADDR)
    task, run_id = await start_run(client, app, session)
    params = {**_fixture(fixture), "run_id": run_id}
    stream = {**_fixture("shell_output.json"), "run_id": run_id}
    assert client.handle_output(ADDR, stream)
    assert client.handle_done(ADDR, params)
    outcome = await task
    assert outcome.output is not None and outcome.output.text() == params["output"]
    assert outcome.output_truncated_bytes == params["output_truncated_bytes"]
    assert outcome.output_has_gaps is params.get("output_has_gaps", False)
    assert outcome.output_omitted_bytes == params.get("output_omitted_bytes", 0)
    assert outcome.truncated_bytes == params["truncated_bytes"]
    assert outcome.streamed_chars == len(stream["text"])
    assert outcome.exit_code == params["exit_code"] and outcome.cwd == params["cwd"]
    assert session.path == params["path"]


@pytest.mark.asyncio
@pytest.mark.parametrize("value", ["<missing>", None, 12, ["a"], {"text": "a"}, True, b"x"])
async def test_done_without_a_string_output_has_no_output(value: Any) -> None:
    client, app = make_client(), FakeApp()
    session = client.session("chat-1", ADDR)
    task, run_id = await start_run(client, app, session)
    assert client.handle_output(ADDR, {"run_id": run_id, "text": "streamed text", "seq": 1})
    params = done(run_id, output_truncated_bytes="9")
    if value == "<missing>":
        del params["output"]
    else:
        params["output"] = value
    client.handle_done(ADDR, params)
    outcome = await task
    assert outcome.output is None  # never the stream
    assert outcome.streamed_chars == len("streamed text")
    assert outcome.output_truncated_bytes == 0  # a wrong type becomes 0


@pytest.mark.asyncio
async def test_done_output_is_bounded_like_the_rest() -> None:
    client, app = make_client(output_keep_chars=1_000), FakeApp()
    session = client.session("chat-1", ADDR)
    task, run_id = await start_run(client, app, session)
    text = "H" * 1_000 + "M" * 5_000 + "T" * 1_000
    client.handle_done(ADDR, done(run_id, output=text, output_truncated_bytes=-5))
    outcome = await task
    out = outcome.output
    assert out is not None and out.overflowed and out.total_chars == 7_000
    assert out.head == "H" * 1_000 and out.tail == "T" * 1_000
    assert outcome.output_truncated_bytes == 0


@pytest.mark.asyncio
async def test_runs_without_done_have_no_output_even_after_streaming() -> None:
    client, app = make_client(), FakeApp()
    session = client.session("chat-1", ADDR)
    task, run_id = await start_run(client, app, session, timeout_s=0)
    assert client.handle_output(ADDR, {"run_id": run_id, "text": "partial", "seq": 1})
    outcome = await task  # no shell.done: timeout, stop, no answer
    assert outcome.timed_out and outcome.error and outcome.output is None
    assert outcome.streamed_chars == len("partial")
    task, run_id = await start_run(client, app, session)
    assert client.handle_output(ADDR, {"run_id": run_id, "text": "partial", "seq": 1})
    client.forget_client(ADDR)
    outcome = await task
    assert outcome.error and outcome.output is None


@pytest.mark.asyncio
async def test_disconnect_then_prompt_cancel_logs_no_unretrieved_future():
    """W1 workload: on a disconnect the composition's handler forgets the connection's
    shells (aborting the waiting run's future) and THEN the prompt is cancelled, so no
    one ever reads the abort and asyncio logged "Future exception was never retrieved"
    on every disconnect with a command running."""
    import gc

    loop = asyncio.get_running_loop()
    reported: list[dict[str, Any]] = []
    previous = loop.get_exception_handler()
    loop.set_exception_handler(lambda _loop, context: reported.append(context))
    try:
        client, app = make_client(poll_s=5.0), FakeApp()
        session = client.session("chat-1", ADDR)
        task, _ = await start_run(client, app, session, command="sleep 30", timeout_s=30)
        client.forget_client(ADDR)
        task.cancel()
        with pytest.raises(asyncio.CancelledError):
            await task
        del task
        gc.collect()
        await asyncio.sleep(0)
    finally:
        loop.set_exception_handler(previous)
    assert [c.get("message") for c in reported] == []



@pytest.mark.asyncio
async def test_vm_changes_are_read_only_when_present():
    client, app = make_client(), FakeApp()
    session = client.session("chat-1", ADDR)
    task, run_id = await start_run(client, app, session, vm="edit",
                                   vm_workspace={"id": "task-1", "refresh": []})
    params = done(run_id)
    params["vm_changes"] = [{"root": "/w", "relative": "a.txt", "kind": "upsert"}, "junk"]
    params["vm_clones"] = [{"root": "/w", "clone": "/c"}]
    client.handle_done(ADDR, params)
    outcome = await task
    assert outcome.vm_changes == ({"root": "/w", "relative": "a.txt", "kind": "upsert"},)
    assert outcome.vm_clones == ({"root": "/w", "clone": "/c"},)
    task2, id2 = await start_run(client, app, session)
    client.handle_done(ADDR, done(id2))
    assert (await task2).vm_changes is None  # the host engine ran it: nothing to land
