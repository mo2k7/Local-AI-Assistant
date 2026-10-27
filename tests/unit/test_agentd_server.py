"""agentd server (runtime/AgentVM/guest/agentd.py) over a socketpair with a fake spawner:
authentication, streaming, timeouts, signals, tickets and one run per lane connection."""

from __future__ import annotations

import asyncio
import base64
import json
import os
import socket
import threading
import sys
from collections.abc import AsyncIterator, Awaitable, Callable
from pathlib import Path
from typing import Any

import pytest

GUEST = Path(__file__).resolve().parents[2] / "runtime" / "AgentVM" / "guest"
sys.path.insert(0, str(GUEST))

import agentd  # noqa: E402
import agentd_protocol as proto  # noqa: E402

SECRET = bytes(range(32))


class FakeProcess:
    def __init__(self, chunks: list[tuple[str, bytes]], code: int | None = 0,
                 sig: int | None = None, hang: bool = False, ignore_int: bool = False) -> None:
        self.chunks = chunks
        self.result: tuple[int | None, int | None] = (None, None) if hang else (code, sig)
        self.ignore_int = ignore_int
        self.signals: list[str] = []
        self._done = asyncio.Event()
        if not hang:
            self._done.set()

    async def output(self) -> AsyncIterator[tuple[str, bytes]]:
        for chunk in self.chunks:
            yield chunk
        await self._done.wait()

    async def wait(self) -> tuple[int | None, int | None]:
        await self._done.wait()
        return self.result

    def signal(self, sig: str) -> None:
        self.signals.append(sig)
        number = {"INT": 2, "TERM": 15, "KILL": 9}[sig]
        if self._done.is_set() or (sig != "KILL" and self.ignore_int):
            return
        if sig == "KILL" or self.result == (None, None):
            self.result = (None, number)
            self._done.set()


class FakeSpawner:
    def __init__(self, make: Callable[[], FakeProcess]) -> None:
        self.make = make
        self.started: list[tuple[proto.RunRequest, int, dict[str, str]]] = []
        self.procs: list[FakeProcess] = []

    async def start(self, run: proto.RunRequest, lane: int, env: dict[str, str], *,
                    mac_socket: str | None = None, netns: int | None = None) -> FakeProcess:
        self.started.append((run, lane, env))
        self.mac_socket = mac_socket
        self.netns = netns
        proc = self.make()
        self.procs.append(proc)
        return proc


class Client:
    def __init__(self, reader: asyncio.StreamReader, writer: asyncio.StreamWriter) -> None:
        self.reader, self.writer = reader, writer
        self.frames = proto.FrameReader()
        self.pending: list[dict[str, Any]] = []

    async def send(self, msg: dict[str, Any]) -> None:
        self.writer.write(proto.encode(msg))
        await self.writer.drain()

    async def recv(self, timeout: float = 2.0) -> dict[str, Any] | None:
        while not self.pending:
            data = await asyncio.wait_for(self.reader.read(65536), timeout)
            if not data:
                return None
            self.pending.extend(self.frames.feed(data))
        return self.pending.pop(0)

    async def handshake(self, lane: int = 0, secret: bytes = SECRET) -> dict[str, Any] | None:
        client_nonce = os.urandom(16)
        await self.send({"type": "hello", "lane": lane, "client_nonce": client_nonce.hex()})
        challenge = await self.recv()
        assert challenge and challenge["type"] == "challenge"
        server_nonce = bytes.fromhex(challenge["server_nonce"])
        await self.send({"type": "auth",
                         "mac": proto.auth_mac(secret, server_nonce, client_nonce, lane)})
        ready = await self.recv()
        if ready and ready["type"] == "ready":
            assert ready["mac"] == proto.server_proof(SECRET, server_nonce, client_nonce, lane)
        return ready


async def _connect(server: agentd.AgentServer, lane: int = 0) -> tuple[Client, asyncio.Task]:
    a, b = socket.socketpair()
    sreader, swriter = await asyncio.open_connection(sock=a)
    task = asyncio.create_task(server.serve(sreader, swriter, lane))
    creader, cwriter = await asyncio.open_connection(sock=b)
    return Client(creader, cwriter), task


def _run_msg(run_id: str = "r1", **over: Any) -> dict[str, Any]:
    msg = {"type": "run", "run_id": run_id, "command": "true", "cwd": "/w", "env": {},
           "user": "lane", "timeout_s": 5, "tickets": [], "cgroup": {}}
    msg.update(over)
    return msg


def _short_dir() -> str:
    import tempfile

    return tempfile.mkdtemp(prefix="agd", dir="/tmp")  # unix socket paths max 104 bytes


def _go(coro: Callable[[], Awaitable[None]]) -> None:
    asyncio.run(asyncio.wait_for(coro(), 10))


def test_unauthenticated_client_is_rejected() -> None:
    async def body() -> None:
        spawner = FakeSpawner(lambda: FakeProcess([]))
        server = agentd.AgentServer(SECRET, spawner)
        client, task = await _connect(server)
        reply = await client.handshake(secret=b"\x00" * 32)
        assert reply == {"type": "error", "code": "auth", "message": reply["message"]}
        assert await client.recv() is None  # closed
        await task
        assert spawner.started == []

    _go(body)


def test_run_before_auth_is_rejected() -> None:
    async def body() -> None:
        spawner = FakeSpawner(lambda: FakeProcess([]))
        client, task = await _connect(agentd.AgentServer(SECRET, spawner))
        await client.send(_run_msg())
        reply = await client.recv()
        assert reply and reply["type"] == "error" and reply["code"] == "auth"
        assert await client.recv() is None
        await task
        assert spawner.started == []

    _go(body)


def test_hello_for_another_lane_is_rejected() -> None:
    async def body() -> None:
        client, task = await _connect(agentd.AgentServer(SECRET, FakeSpawner(FakeProcess)),
                                      lane=1)
        await client.send({"type": "hello", "lane": 2, "client_nonce": "00" * 16})
        reply = await client.recv()
        assert reply and reply["code"] == "auth"
        await task

    _go(body)


def test_run_streams_and_exits() -> None:
    async def body() -> None:
        spawner = FakeSpawner(lambda: FakeProcess([("o", b"out1"), ("e", b"err"), ("o", b"out2")],
                                                  code=3))
        client, task = await _connect(agentd.AgentServer(SECRET, spawner), lane=0)
        assert (await client.handshake())["type"] == "ready"
        await client.send(_run_msg(command="make", cwd="/proj"))
        frames = [await client.recv() for _ in range(4)]
        assert [(f["stream"], base64.b64decode(f["data"])) for f in frames[:3]] == [
            ("o", b"out1"), ("e", b"err"), ("o", b"out2")]
        assert frames[3] == {"type": "exit", "run_id": "r1", "code": 3, "signal": None,
                             "timed_out": False}
        run, lane, env = spawner.started[0]
        assert (run.command, run.cwd, lane) == ("make", "/proj", 0)
        assert env["PATH"].startswith("/usr/local/sbin") and env["HOME"] == "/tmp"
        client.writer.close()
        await task

    _go(body)


def test_large_output_is_chunked_to_64_kib() -> None:
    async def body() -> None:
        blob = os.urandom(200_000)
        spawner = FakeSpawner(lambda: FakeProcess([("o", blob)]))
        client, task = await _connect(agentd.AgentServer(SECRET, spawner))
        await client.handshake()
        await client.send(_run_msg())
        got = b""
        while True:
            frame = await client.recv()
            assert frame is not None
            if frame["type"] == "exit":
                break
            data = base64.b64decode(frame["data"])
            assert len(data) <= proto.MAX_OUT_CHUNK
            got += data
        assert got == blob
        client.writer.close()
        await task

    _go(body)


def test_timeout_kills_process_group() -> None:
    async def body() -> None:
        proc = FakeProcess([], hang=True, ignore_int=True)  # only KILL ends it
        server = agentd.AgentServer(SECRET, FakeSpawner(lambda: proc), kill_grace_s=0.05)
        client, task = await _connect(server)
        await client.handshake()
        await client.send(_run_msg(timeout_s=0.05))
        frame = await client.recv()
        assert frame == {"type": "exit", "run_id": "r1", "code": None, "signal": 9,
                         "timed_out": True}
        assert proc.signals == ["INT", "KILL"]
        client.writer.close()
        await task

    _go(body)


def test_signal_maps_to_process_group() -> None:
    async def body() -> None:
        proc = FakeProcess([], hang=True)
        client, task = await _connect(agentd.AgentServer(SECRET, FakeSpawner(lambda: proc)))
        await client.handshake()
        await client.send(_run_msg(run_id="job"))
        await asyncio.sleep(0.05)
        await client.send({"type": "signal", "run_id": "other", "sig": "INT"})  # ignored
        await client.send({"type": "signal", "run_id": "job", "sig": "INT"})
        frame = await client.recv()
        assert frame == {"type": "exit", "run_id": "job", "code": None, "signal": 2,
                         "timed_out": False}
        assert proc.signals == ["INT"]
        client.writer.close()
        await task

    _go(body)


def test_tickets_exported_to_env() -> None:
    async def body() -> None:
        spawner = FakeSpawner(lambda: FakeProcess([]))
        client, task = await _connect(agentd.AgentServer(SECRET, spawner, bridge_dir=_short_dir()))
        await client.handshake()
        tickets = [{"argv_digest": "aa", "mac": "bb"}]
        await client.send(_run_msg(tickets=tickets,
                                   env={"AGENT_MAC_TICKETS": "forged", "FOO": "1"}))
        assert (await client.recv())["type"] == "exit"
        env = spawner.started[0][2]
        assert json.loads(env["AGENT_MAC_TICKETS"]) == tickets
        assert env["FOO"] == "1"
        client.writer.close()
        await task

    _go(body)


def test_no_tickets_means_no_ticket_variable_even_if_the_caller_sets_one() -> None:
    async def body() -> None:
        spawner = FakeSpawner(lambda: FakeProcess([]))
        client, task = await _connect(agentd.AgentServer(SECRET, spawner))
        await client.handshake()
        await client.send(_run_msg(env={"AGENT_MAC_TICKETS": "[]", "PATH": "/evil"}))
        assert (await client.recv())["type"] == "exit"
        env = spawner.started[0][2]
        assert "AGENT_MAC_TICKETS" not in env and env["PATH"] != "/evil"
        client.writer.close()
        await task

    _go(body)


def test_one_run_at_a_time_per_connection() -> None:
    async def body() -> None:
        proc = FakeProcess([], hang=True)
        spawner = FakeSpawner(lambda: proc)
        client, task = await _connect(agentd.AgentServer(SECRET, spawner))
        await client.handshake()
        await client.send(_run_msg(run_id="a"))
        await client.send(_run_msg(run_id="b"))
        reply = await client.recv()
        assert reply and reply["type"] == "error" and reply["code"] == "busy"
        assert len(spawner.started) == 1
        await client.send({"type": "signal", "run_id": "a", "sig": "KILL"})
        assert (await client.recv())["type"] == "exit"
        client.writer.close()
        await task

    _go(body)


def test_bad_run_is_refused_without_closing() -> None:
    async def body() -> None:
        spawner = FakeSpawner(lambda: FakeProcess([]))
        client, task = await _connect(agentd.AgentServer(SECRET, spawner))
        await client.handshake()
        await client.send(_run_msg(cwd="relative"))
        reply = await client.recv()
        assert reply and reply["code"] == "bad_request"
        await client.send(_run_msg())
        assert (await client.recv())["type"] == "exit"
        client.writer.close()
        await task

    _go(body)


def test_connection_drop_kills_the_run() -> None:
    async def body() -> None:
        proc = FakeProcess([], hang=True)
        client, task = await _connect(agentd.AgentServer(SECRET, FakeSpawner(lambda: proc)))
        await client.handshake()
        await client.send(_run_msg())
        await asyncio.sleep(0.05)
        client.writer.close()
        await task
        assert proc.signals[-1] == "KILL"

    _go(body)


def test_newer_connection_replaces_the_older_one_on_a_lane() -> None:
    async def body() -> None:
        server = agentd.AgentServer(SECRET, FakeSpawner(lambda: FakeProcess([])))
        first, first_task = await _connect(server, lane=1)
        await first.handshake(lane=1)
        second, second_task = await _connect(server, lane=1)
        await second.handshake(lane=1)
        assert await first.recv() is None  # the old connection was closed
        await first_task
        await second.send(_run_msg())
        assert (await second.recv())["type"] == "exit"
        second.writer.close()
        await second_task

    _go(body)


def test_spawn_failure_reports_error_and_exit() -> None:
    class Broken:
        async def start(self, run: proto.RunRequest, lane: int, env: dict[str, str]) -> Any:
            raise OSError(2, "No such file or directory")

    async def body() -> None:
        client, task = await _connect(agentd.AgentServer(SECRET, Broken()))
        await client.handshake()
        await client.send(_run_msg())
        err = await client.recv()
        done = await client.recv()
        assert err and err["code"] == "spawn"
        assert done == {"type": "exit", "run_id": "r1", "code": 127, "signal": None,
                        "timed_out": False}
        client.writer.close()
        await task

    _go(body)


def _cfg(**over: Any) -> str:
    raw: dict[str, Any] = {"lanes": 4, "lane_uid": 501, "time": 1761510000.5,
                           "mounts": [{"tag": "root0", "path": "/Users/o/p", "ro": True}]}
    raw.update(over)
    return json.dumps(raw)


def test_guest_config_parses() -> None:
    cfg = agentd.parse_config(_cfg())
    assert (cfg.lanes, cfg.lane_uid) == (4, 501)
    assert cfg.mounts == (agentd.Mount("root0", "/Users/o/p", True),)


@pytest.mark.parametrize("over", [
    {"lanes": 0}, {"lanes": 65}, {"lanes": True}, {"lane_uid": 0}, {"lane_uid": -1},
    {"time": 0}, {"mounts": [{"tag": "a b", "path": "/x"}]},
    {"mounts": [{"tag": "t", "path": "relative"}]}, {"mounts": [{"tag": "t", "path": "/etc"}]},
    {"mounts": [{"tag": "t", "path": "/usr/local"}]}, {"mounts": [{"tag": "t", "path": "/a/../b"}]},
    {"mounts": [{"tag": "t", "path": "/a\nb"}]}, {"mounts": [{"tag": "t", "path": "/x", "ro": 1}]},
    {"mounts": [{"tag": "t", "path": "/x"}, {"tag": "t", "path": "/y"}]},
    {"mounts": [{"tag": "t", "path": "/x"}, {"tag": "u", "path": "/x"}]},
])
def test_guest_config_refuses_unsafe_values(over: dict[str, Any]) -> None:
    with pytest.raises(ValueError):
        agentd.parse_config(_cfg(**over))


def test_privileged_runs_get_root_home_and_lane_runs_tmp() -> None:
    lane = agentd.run_environment(proto.parse_run(_run_msg()), {})
    root = agentd.run_environment(proto.parse_run(_run_msg(user="privileged")),
                                  {"HTTP_PROXY": "http://127.0.0.1:3128"})
    assert (lane["HOME"], lane["USER"]) == ("/tmp", "lane")
    assert (root["HOME"], root["USER"], root["HTTP_PROXY"]) == ("/root", "root",
                                                                "http://127.0.0.1:3128")


def test_runs_with_binds_sync_before_reporting_exit() -> None:
    async def body() -> None:
        synced: list[str] = []
        server = agentd.AgentServer(SECRET, FakeSpawner(lambda: FakeProcess([])),
                                    sync=lambda: synced.append("sync"))
        client, task = await _connect(server)
        await client.handshake()
        await client.send(_run_msg(run_id="plain"))
        assert (await client.recv())["type"] == "exit" and synced == []
        await client.send(_run_msg(run_id="edit", binds=[{"source": "t/0", "path": "/w"}]))
        assert (await client.recv())["type"] == "exit" and synced == ["sync"]
        client.writer.close()
        await task

    _go(body)


def test_binds_only_replace_granted_folders_from_inside_the_workspaces_share(tmp_path) -> None:
    share = tmp_path / "ws"
    (share / "task-1" / "0").mkdir(parents=True)
    os.symlink(tmp_path, share / "task-1" / "escape")
    mounts = (agentd.Mount("root0", "/Users/o/p", True),)
    good = (proto.Bind("task-1/0", "/Users/o/p"),)
    assert agentd.resolve_binds(good, mounts, str(share)) == {
        "/Users/o/p": os.path.realpath(share / "task-1" / "0")}
    for bad in [(proto.Bind("task-1/0", "/Users/o/other"),),
                (proto.Bind("task-1/escape", "/Users/o/p"),),
                (proto.Bind("task-1/missing", "/Users/o/p"),)]:
        with pytest.raises(PermissionError):
            agentd.resolve_binds(bad, mounts, str(share))
    with pytest.raises(PermissionError):
        agentd.resolve_binds(good, mounts, None)


def test_a_run_sees_exactly_its_visible_folders() -> None:
    # Slice C: the other granted folders stay empty mount points in the run's namespace.
    mounts = (agentd.Mount("root0", "/Users/o/a", True), agentd.Mount("root1", "/Users/o/b", True))
    assert agentd.visible_mounts(None, mounts) == mounts
    assert agentd.visible_mounts(("/Users/o/b",), mounts) == (mounts[1],)
    assert agentd.visible_mounts((), mounts) == ()
    with pytest.raises(PermissionError, match="not a granted folder"):
        agentd.visible_mounts(("/Users/o/c",), mounts)  # never more than the VM has
    with pytest.raises(PermissionError, match="not one of this run's folders"):
        # An edit run's clone only stands in for one of its own folders.
        agentd.visible_mounts(("/Users/o/a",), mounts, (proto.Bind("task-1/0", "/Users/o/b"),))
    assert agentd.visible_mounts(("/Users/o/a",), mounts, (proto.Bind("task-1/0", "/Users/o/a"),)) \
        == (mounts[0],)


def test_guest_config_accepts_a_workspaces_share() -> None:
    assert agentd.parse_config(_cfg(workspaces_tag="ws")).workspaces_tag == "ws"
    with pytest.raises(ValueError):
        agentd.parse_config(_cfg(workspaces_tag="root0"))  # clashes with a granted folder
    with pytest.raises(ValueError):
        agentd.parse_config(_cfg(workspaces_tag="a b"))


def test_proxy_credentials_become_the_lanes_proxy_env() -> None:
    run = proto.parse_run(_run_msg(proxy={"user": "shell", "password": "aia-proxy-" + "a" * 24},
                                   env={"HTTPS_PROXY": "http://evil:1"}))
    env = agentd.run_environment(run, {}, lane=2)
    url = "http://shell:aia-proxy-" + "a" * 24 + "@127.0.0.1:3130"
    assert env["HTTPS_PROXY"] == env["http_proxy"] == env["PIP_PROXY"] == url
    assert env["NO_PROXY"] == ""
    plain = agentd.run_environment(proto.parse_run(_run_msg(env={"HTTP_PROXY": "http://x:1"})), {})
    assert "HTTP_PROXY" not in plain  # no proxy, no network: a caller can't set one


@pytest.mark.parametrize("proxy", [{"user": "a b", "password": "x" * 20}, {"user": "s"},
                                   {"user": "s", "password": "short"}, "x"])
def test_bad_proxy_credentials_are_refused(proxy) -> None:
    with pytest.raises(proto.ProtocolError):
        proto.parse_run(_run_msg(proxy=proxy))


def test_tunnel_names_the_lane_then_pipes_both_ways() -> None:
    async def body() -> None:
        host_side: dict[str, Any] = {}

        async def host(reader: asyncio.StreamReader, writer: asyncio.StreamWriter) -> None:
            frames = proto.FrameReader()
            data = await reader.read(4096)
            got = frames.feed(data[:4 + int.from_bytes(data[:4], "big")])
            host_side["header"] = got[0]
            rest = data[4 + int.from_bytes(data[:4], "big"):]
            rest += await reader.read(4096) if not rest else b""
            host_side["payload"] = rest
            writer.write(b"HTTP/1.1 200 OK\r\n\r\n")
            await writer.drain()
            writer.close()

        server = await asyncio.start_server(host, "127.0.0.1", 0)
        port = server.sockets[0].getsockname()[1]

        async def open_host():
            return await asyncio.open_connection("127.0.0.1", port)

        lane_server = await asyncio.start_server(
            lambda r, w: agentd.tunnel(3, r, w, open_host=open_host), "127.0.0.1", 0)
        lane_port = lane_server.sockets[0].getsockname()[1]
        reader, writer = await asyncio.open_connection("127.0.0.1", lane_port)
        writer.write(b"CONNECT pypi.org:443 HTTP/1.1\r\n\r\n")
        await writer.drain()
        reply = await asyncio.wait_for(reader.read(100), 3)
        assert reply.startswith(b"HTTP/1.1 200")
        assert host_side["header"] == {"type": "tunnel", "lane": 3}
        assert host_side["payload"].startswith(b"CONNECT pypi.org:443")
        writer.close()
        server.close()
        lane_server.close()

    _go(body)



def test_sync_flushes_and_answers() -> None:
    async def body() -> None:
        synced: list[str] = []
        server = agentd.AgentServer(SECRET, FakeSpawner(lambda: FakeProcess([])),
                                    sync=lambda: synced.append("sync"))
        client, task = await _connect(server)
        await client.handshake()
        await client.send({"type": "sync"})
        assert await client.recv() == {"type": "synced"} and synced == ["sync"]
        client.writer.close()
        await task

    _go(body)


def test_guest_config_env_disk_flag() -> None:
    assert agentd.parse_config(_cfg(env_disk=True)).env_disk is True
    assert agentd.parse_config(_cfg()).env_disk is False
    with pytest.raises(ValueError):
        agentd.parse_config(_cfg(env_disk="yes"))



def test_a_ticketed_run_gets_its_own_bridge_socket_and_it_goes_away() -> None:
    async def body() -> None:
        spawner = FakeSpawner(lambda: FakeProcess([]))
        directory = _short_dir()
        client, task = await _connect(agentd.AgentServer(SECRET, spawner, bridge_dir=directory))
        await client.handshake()
        await client.send(_run_msg(run_id="rb", tickets=[{"ticket_id": "t"}]))
        assert (await client.recv())["type"] == "exit"
        assert spawner.mac_socket == f"{directory}/rb.sock"
        assert not os.path.exists(spawner.mac_socket)  # removed with the run
        await client.send(_run_msg(run_id="plain"))
        assert (await client.recv())["type"] == "exit" and spawner.mac_socket is None
        client.writer.close()
        await task

    _go(body)


def test_bridge_call_stamps_the_run_and_pipes_the_answer() -> None:
    async def body() -> None:
        seen: dict[str, Any] = {}

        async def host(reader: asyncio.StreamReader, writer: asyncio.StreamWriter) -> None:
            frames = proto.FrameReader()
            while not seen:
                got = frames.feed(await reader.read(65536))
                if got:
                    seen.update(got[0])
            writer.write(proto.encode({"type": "out", "stream": "o", "data": "aGk="}))
            writer.write(proto.encode({"type": "exit", "code": 0}))
            await writer.drain()
            writer.close()

        server = await asyncio.start_server(host, "127.0.0.1", 0)
        port = server.sockets[0].getsockname()[1]

        async def open_host():
            return await asyncio.open_connection("127.0.0.1", port)

        directory = _short_dir()
        path = f"{directory}/b.sock"
        bridge = await asyncio.start_unix_server(
            lambda r, w: agentd.bridge_call("run-9", SECRET, r, w, open_host), path=path)
        reader, writer = await asyncio.open_unix_connection(path)
        ticket = {"ticket_id": "tid", "argv_digest": proto.argv_digest(["notify", "hi"])}
        writer.write(proto.encode({"type": "x", "argv": ["notify", "hi"], "ticket": ticket,
                                   "stdin": ""}))
        await writer.drain()
        frames = proto.FrameReader()
        replies: list[dict[str, Any]] = []
        while len(replies) < 2:
            data = await asyncio.wait_for(reader.read(65536), 3)
            if not data:
                break
            replies.extend(frames.feed(data))
        assert [r["type"] for r in replies] == ["out", "exit"]
        assert seen["run_id"] == "run-9" and seen["argv"] == ["notify", "hi"]
        assert seen["mac"] == proto.bridge_stamp(SECRET, "run-9",
                                                 proto.argv_digest(["notify", "hi"]), "tid")
        writer.close()
        bridge.close()
        server.close()

    _go(body)


async def _mac_call(open_host, argv: list[str], forward=None) -> list[dict[str, Any]]:
    directory = _short_dir()
    path = f"{directory}/b.sock"
    bridge = await asyncio.start_unix_server(
        lambda r, w: agentd.bridge_call("run-p", SECRET, r, w, open_host, forward=forward),
        path=path)
    reader, writer = await asyncio.open_unix_connection(path)
    ticket = {"ticket_id": "tid", "argv_digest": proto.argv_digest(argv)}
    writer.write(proto.encode({"type": "x", "argv": argv, "ticket": ticket, "stdin": ""}))
    await writer.drain()
    frames = proto.FrameReader()
    replies: list[dict[str, Any]] = []
    while not replies or replies[-1]["type"] != "exit":
        data = await asyncio.wait_for(reader.read(65536), 3)
        if not data:
            break
        replies.extend(frames.feed(data))
    writer.close()
    bridge.close()
    return replies


def _host_answering(*frames: dict[str, Any]):
    async def host(reader: asyncio.StreamReader, writer: asyncio.StreamWriter) -> None:
        await reader.read(65536)
        for frame in frames:
            writer.write(proto.encode(frame))
        await writer.drain()
        writer.close()

    return host


def test_a_forward_frame_opens_the_runs_mac_port_and_tunnels_it() -> None:
    async def body() -> None:
        free = socket.socket()
        free.bind(("127.0.0.1", 0))
        guest_port = free.getsockname()[1]
        free.close()
        host = await asyncio.start_server(_host_answering(
            {"type": "forward", "port": guest_port}, {"type": "exit", "code": 0}), "127.0.0.1", 0)
        host_port = host.sockets[0].getsockname()[1]
        tunnels: list[dict[str, Any]] = []

        async def service(reader: asyncio.StreamReader, writer: asyncio.StreamWriter) -> None:
            length = int.from_bytes(await reader.readexactly(4), "big")
            tunnels.append(json.loads(await reader.readexactly(length)))
            writer.write(b"pong:" + await reader.readexactly(4))  # the Mac's service answers
            await writer.drain()
            writer.close()

        svc = await asyncio.start_server(service, "127.0.0.1", 0)
        svc_port = svc.sockets[0].getsockname()[1]
        ports = agentd.MacPorts("run-p", SECRET, lambda: asyncio.open_connection("127.0.0.1", svc_port))

        async def open_host():
            return await asyncio.open_connection("127.0.0.1", host_port)

        replies = await _mac_call(open_host, ["port", str(guest_port)], ports.open)
        assert replies == [{"type": "exit", "code": 0}]  # the forward frame is agentd's own
        assert ports.ports == [guest_port]
        reader, writer = await asyncio.open_connection("127.0.0.1", guest_port)
        writer.write(b"ping")
        await writer.drain()
        assert await asyncio.wait_for(reader.read(100), 3) == b"pong:ping"
        assert tunnels == [{"type": "svc", "run_id": "run-p", "port": guest_port,
                            "mac": proto.service_stamp(SECRET, "run-p", guest_port)}]
        writer.close()
        ports.close()
        with pytest.raises(OSError):
            await asyncio.open_connection("127.0.0.1", guest_port)  # closed with the run
        host.close()
        svc.close()

    _go(body)


def test_a_port_in_use_or_no_forwarder_ends_the_call_with_why() -> None:
    async def body() -> None:
        busy = socket.socket()
        busy.bind(("127.0.0.1", 0))
        busy.listen(1)
        taken = busy.getsockname()[1]
        host = await asyncio.start_server(_host_answering(
            {"type": "forward", "port": taken}, {"type": "exit", "code": 0}), "127.0.0.1", 0)
        host_port = host.sockets[0].getsockname()[1]

        async def open_host():
            return await asyncio.open_connection("127.0.0.1", host_port)

        ports = agentd.MacPorts("run-p", SECRET, open_host)
        replies = await _mac_call(open_host, ["port", str(taken)], ports.open)
        assert replies[-1]["code"] == 1 and "already in use" in replies[-1]["error"]
        replies = await _mac_call(open_host, ["port", str(taken)], None)
        assert replies[-1]["code"] == 1 and "can't open Mac ports" in replies[-1]["error"]
        busy.close()
        host.close()

    _go(body)


def test_mac_ports_cap_per_run() -> None:
    async def body() -> None:
        ports = agentd.MacPorts("run-p", SECRET, lambda: None)
        opened = []
        for _ in range(agentd.MAX_MAC_PORTS):
            probe = socket.socket()
            probe.bind(("127.0.0.1", 0))
            port = probe.getsockname()[1]
            probe.close()
            assert await ports.open(port) is None
            opened.append(port)
        assert await ports.open(opened[0]) is None  # already open: fine
        assert "at most" in (await ports.open(1) or "")
        ports.close()
        assert ports.ports == []
        assert "ended" in (await ports.open(opened[0]) or "")  # never after the run

    _go(body)


def test_the_guest_mac_clis_request_is_one_agentd_accepts() -> None:
    from importlib.machinery import SourceFileLoader
    from importlib.util import module_from_spec, spec_from_loader

    loader = SourceFileLoader("guest_mac_cli", str(GUEST / "mac"))
    spec = spec_from_loader("guest_mac_cli", loader)
    assert spec is not None
    cli = module_from_spec(spec)
    loader.exec_module(cli)
    argv = ["notify", "hi"]
    ticket = {"ticket_id": "tid", "argv_digest": proto.argv_digest(argv)}

    async def body() -> None:
        seen: dict[str, Any] = {}

        async def host(reader: asyncio.StreamReader, writer: asyncio.StreamWriter) -> None:
            length = int.from_bytes(await reader.readexactly(4), "big")
            seen.update(json.loads(await reader.readexactly(length)))
            writer.write(proto.encode({"type": "exit", "code": 0}))
            await writer.drain()
            writer.close()

        server = await asyncio.start_server(host, "127.0.0.1", 0)
        port = server.sockets[0].getsockname()[1]
        directory = _short_dir()
        path = f"{directory}/c.sock"
        bridge = await asyncio.start_unix_server(
            lambda r, w: agentd.bridge_call("run-c", SECRET, r, w,
                                            lambda: asyncio.open_connection("127.0.0.1", port)),
            path=path)
        reader, writer = await asyncio.open_unix_connection(path)
        writer.write(cli.request_frame(argv, ticket, "", "/Users/o/proj"))
        await writer.drain()
        frames = proto.FrameReader()
        replies: list[dict[str, Any]] = []
        while not replies:
            replies.extend(frames.feed(await asyncio.wait_for(reader.read(65536), 3)))
        assert replies == [{"type": "exit", "code": 0}]
        assert seen["argv"] == argv and seen["run_id"] == "run-c"
        assert seen["cwd"] == "/Users/o/proj"  # host commands start where the call ran
        writer.close()
        bridge.close()
        server.close()

    _go(body)


class FakeNetwork(agentd.RunNetwork):
    """Records what a run's namespace is asked for; listens on the host's loopback."""

    made: list[FakeNetwork] = []

    def __init__(self, fd: int | None = 77) -> None:
        super().__init__(fd)
        self.served: list[int] = []
        self.servers: list[Any] = []
        self.closed = False
        FakeNetwork.made.append(self)

    async def listen(self, port: int) -> socket.socket:
        self.served.append(port)
        return agentd._listen_in(None, 0)  # any free port: the test only counts listeners

    async def serve(self, port: int, handler: Any) -> Any:
        server = await super().serve(port, handler)
        self.servers.append(server)
        return server

    def close(self) -> None:
        self.closed = True
        self.fd = None


def test_each_run_gets_its_own_network_with_its_proxy_inside() -> None:
    async def body() -> None:
        FakeNetwork.made.clear()

        async def network() -> agentd.RunNetwork:
            return FakeNetwork()

        spawner = FakeSpawner(lambda: FakeProcess([]))
        client, task = await _connect(agentd.AgentServer(SECRET, spawner, network=network), lane=2)
        await client.handshake(lane=2)
        await client.send(_run_msg(run_id="net-1", proxy={"user": "u", "password": "p" * 16}))
        assert (await client.recv())["type"] == "exit"
        await client.send(_run_msg(run_id="net-2"))
        assert (await client.recv())["type"] == "exit"
        first, second = FakeNetwork.made
        assert first.served == [proto.PROXY_PORT_BASE + 2]  # the lane's proxy, in the run's ns
        assert second.served == []  # no proxy, no listener: no way out at all
        assert all(not s.is_serving() for s in first.servers)  # closed with the run
        assert first.closed and second.closed
        assert spawner.netns == 77  # the holder joins the run's namespace
        client.writer.close()
        await task

    _go(body)


def test_no_private_network_means_no_run() -> None:
    async def body() -> None:
        async def network() -> agentd.RunNetwork:
            raise OSError(1, "Operation not permitted")

        spawner = FakeSpawner(lambda: FakeProcess([]))
        client, task = await _connect(agentd.AgentServer(SECRET, spawner, network=network))
        await client.handshake()
        await client.send(_run_msg(run_id="nonet"))
        error = await client.recv()
        assert error["type"] == "error" and "network" in error["message"]
        exit_ = await client.recv()
        assert exit_["type"] == "exit" and exit_["code"] == 127
        assert spawner.started == []  # fail closed: never spawned on the shared loopback
        client.writer.close()
        await task

    _go(body)


def test_fresh_thread_results_nobody_awaits_are_discarded() -> None:
    async def body() -> None:
        discarded: list[int] = []
        gate = threading.Event()

        def slow() -> int:
            gate.wait(2)
            return 5

        waiter = asyncio.ensure_future(agentd._on_fresh_thread(slow, discard=discarded.append))
        await asyncio.sleep(0.05)
        waiter.cancel()
        gate.set()
        for _ in range(100):
            if discarded:
                break
            await asyncio.sleep(0.01)
        assert discarded == [5]
        with pytest.raises(ZeroDivisionError):
            await agentd._on_fresh_thread(lambda: 1 // 0, discard=discarded.append)

    _go(body)


def test_bridge_digest_matches_the_backend() -> None:
    from agent_host.core.mac_bridge import argv_digest

    for argv in (["open", "a b.pdf"], ["notify", "é", ""], ["x"] * 3):
        assert proto.argv_digest(argv) == argv_digest(argv)


def test_guest_mac_cli_picks_its_ticket_by_digest(tmp_path) -> None:
    import json as _json
    import subprocess

    script = GUEST / "mac"
    env = {"PATH": "/usr/bin:/bin", "AGENT_MAC_TICKETS": _json.dumps([
        {"ticket_id": "t1", "argv_digest": proto.argv_digest(["open", "report.pdf"])}])}
    unticketed = subprocess.run([sys.executable, str(script), "open", "-a", "Terminal"],
                                env=env, capture_output=True, text=True, check=False)
    assert unticketed.returncode == 126
    assert "this call was not in the agent's command" in unticketed.stderr
    ticketed = subprocess.run([sys.executable, str(script), "open", "report.pdf"], env=env,
                              capture_output=True, text=True, check=False)
    assert ticketed.returncode == 127 and "bridge" in ticketed.stderr  # no socket outside a run


class _GatedSpawner(FakeSpawner):
    """A spawn that waits for the test: signals can arrive while the run is starting."""

    def __init__(self, make: Callable[[], FakeProcess]) -> None:
        super().__init__(make)
        self.entered = asyncio.Event()
        self.gate = asyncio.Event()

    async def start(self, run: proto.RunRequest, lane: int, env: dict[str, str], *,
                    mac_socket: str | None = None, netns: int | None = None) -> FakeProcess:
        self.entered.set()
        await self.gate.wait()
        return await super().start(run, lane, env, mac_socket=mac_socket, netns=netns)


def test_a_signal_sent_while_the_run_starts_is_delivered() -> None:
    """Regression: a Stop that arrived before the process existed was dropped, so the
    command ran on. The strongest signal sent meanwhile is delivered once it starts."""
    async def body() -> None:
        proc = FakeProcess([], hang=True)
        spawner = _GatedSpawner(lambda: proc)
        client, task = await _connect(agentd.AgentServer(SECRET, spawner))
        await client.handshake()
        await client.send(_run_msg(run_id="job"))
        await asyncio.wait_for(spawner.entered.wait(), 2)
        await client.send({"type": "signal", "run_id": "other", "sig": "KILL"})  # not this run
        await client.send({"type": "signal", "run_id": "job", "sig": "TERM"})
        await client.send({"type": "signal", "run_id": "job", "sig": "KILL"})
        await client.send({"type": "signal", "run_id": "job", "sig": "INT"})  # weaker: KILL stays
        await asyncio.sleep(0.05)  # agentd reads all three while the spawn waits
        spawner.gate.set()
        frame = await client.recv()
        assert frame == {"type": "exit", "run_id": "job", "code": None, "signal": 9,
                         "timed_out": False}
        assert proc.signals == ["KILL"]
        client.writer.close()
        await task

    _go(body)


def test_a_signal_while_starting_is_not_carried_into_the_next_run() -> None:
    async def body() -> None:
        procs = [FakeProcess([], hang=True), FakeProcess([], code=0)]
        spawner = _GatedSpawner(lambda: procs.pop(0))
        client, task = await _connect(agentd.AgentServer(SECRET, spawner))
        await client.handshake()
        await client.send(_run_msg(run_id="a"))
        await asyncio.wait_for(spawner.entered.wait(), 2)
        await client.send({"type": "signal", "run_id": "a", "sig": "KILL"})
        await asyncio.sleep(0.05)
        spawner.gate.set()
        first = await client.recv()
        assert first is not None and first["signal"] == 9
        await client.send(_run_msg(run_id="b"))
        second = await client.recv()
        assert second == {"type": "exit", "run_id": "b", "code": 0, "signal": None,
                          "timed_out": False}
        client.writer.close()
        await task

    _go(body)
