#!/usr/bin/env python3
"""agentd: the guest agent of the agent's Linux VM. Runs as root and as PID 1 (agent-init
execs it), so it also reaps every orphan.

One listener per lane on AF_VSOCK port 10000 + lane, accepting only the host (CID 2). The
host connects to each lane, both sides prove they know the boot secret (agentd_protocol),
and the lane runs commands one at a time:

* user "lane": the owner's uid, no capabilities, no_new_privs; fresh PID, mount, UTS and
  IPC namespaces with their own /proc and a private /tmp.
* user "privileged" (package installs): root in the same kind of namespaces, but with the
  agent's secrets and the consoles masked, /proc/sys and /sys read-only, and the
  capabilities that could undo that (SYS_ADMIN, SYS_PTRACE, SYS_MODULE, MKNOD, ...) dropped
  from the bounding set.

Every run gets a cgroup (memory.max, cpu.weight, pids.max) and its command is never PID 1
of its namespace: a small init (a fork of agentd) forwards INT/TERM to the command's
process group and, when the command ends, takes the whole namespace down with it.

Standard library only; the guest runs Python 3.12.
"""

from __future__ import annotations

import asyncio
import base64
import contextlib
import hmac
import json
import os
import re
import signal
import socket
import struct
import sys
import threading
import time
import traceback
from collections.abc import AsyncIterator, Awaitable, Callable, Mapping
from dataclasses import dataclass
from typing import Any, NoReturn, Protocol

sys.path.insert(0, os.path.dirname(os.path.realpath(__file__)))

import agentd_protocol as proto  # noqa: E402

RUN_DIR = "/run/agentd"
SECRET_PATH = RUN_DIR + "/secret"
CONFIG_PATH = RUN_DIR + "/config.json"
LANES_PATH = RUN_DIR + "/lanes"
PREPARED_PATH = RUN_DIR + "/prepared"
CGROUP_ROOT = "/sys/fs/cgroup/agentd"
# The lanes' root: an overlay whose lower layer is the image (agentd's own root, never
# writable through it) and whose upper layer keeps what the agent installs. Every run
# pivots into it, so agentd, its interpreter and /run/agentd are out of every lane's reach.
ENV_ROOT = RUN_DIR + "/env"
ENV_UPPER = RUN_DIR + "/envstore"
ENV_DISK = "/dev/vda"  # the persistent environment (Phase D): ext4, made on first boot
SHARES_DIR = RUN_DIR + "/shares"
OLD_ROOT = "/.oldroot"
PYTHON_FLAGS = ("-I", "-S")  # never load site-packages (.pth files) into agentd

BASE_PATH = "/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin"
# Set by agentd only; a run's env can't override them.
PROXY_ENV_KEYS = ("HTTPS_PROXY", "HTTP_PROXY", "ALL_PROXY", "https_proxy", "http_proxy",
                  "all_proxy", "npm_config_proxy", "npm_config_https_proxy", "PIP_PROXY")
RESERVED_ENV = frozenset({"PATH", "HOME", "USER", "LOGNAME", "SHELL", "AGENT_MAC_TICKETS",
                          "NO_PROXY", "no_proxy", *PROXY_ENV_KEYS})
HANDSHAKE_TIMEOUT_S = 10.0
OUTPUT_DRAIN_S = 2.0
DEFAULT_PIDS_MAX = 4096
QUEUE_HIGH_WATER = 64  # output chunks buffered before agentd stops reading a run's pipes

SIGNAL_NUMBERS = {"INT": signal.SIGINT, "TERM": signal.SIGTERM, "KILL": signal.SIGKILL}
SIGNAL_SEVERITY = {"INT": 1, "TERM": 2, "KILL": 3}


def run_environment(run: proto.RunRequest, extra: Mapping[str, str],
                    lane: int = 0) -> dict[str, str]:
    """The run's environment: a fixed base, the caller's variables (never the reserved
    ones), agentd's own (`extra`), the lane's egress proxy when the run has one (no proxy:
    no network at all, the VM has no network device), then the bridge tickets."""
    env = {"PATH": BASE_PATH, "LANG": "C.UTF-8", "TERM": "dumb", "TMPDIR": "/tmp",
           "SHELL": "/bin/sh"}
    if run.user == "lane":
        env.update(HOME="/tmp", USER="lane", LOGNAME="lane")
    else:
        # Installs into the agent's own environment (Alpine marks system Python as
        # externally managed; this is the agent's machine, not the owner's).
        env.update(HOME="/root", USER="root", LOGNAME="root", PIP_BREAK_SYSTEM_PACKAGES="1")
    env.update({k: v for k, v in run.env.items() if k not in RESERVED_ENV})
    env.update(extra)
    if run.proxy is not None:
        user, password = run.proxy
        url = f"http://{user}:{password}@127.0.0.1:{proto.PROXY_PORT_BASE + lane}"
        env.update(dict.fromkeys(PROXY_ENV_KEYS, url))
        env.update(NO_PROXY="", no_proxy="")
    if run.tickets:
        env["AGENT_MAC_TICKETS"] = json.dumps(list(run.tickets), separators=(",", ":"),
                                              sort_keys=True)
    return env


class RunningProcess(Protocol):
    def output(self) -> AsyncIterator[tuple[str, bytes]]:
        """(stream "o" | "e", bytes) in arrival order, until both streams end."""
        ...

    async def wait(self) -> tuple[int | None, int | None]:
        """(exit code, None) or (None, signal number). Safe to call more than once."""
        ...

    def signal(self, sig: str) -> None:
        """INT/TERM to the command's process group; KILL ends the whole lane namespace."""
        ...


class Spawner(Protocol):
    async def start(self, run: proto.RunRequest, lane: int, env: dict[str, str], *,
                    mac_socket: str | None = None) -> RunningProcess: ...


class AgentServer:
    """Authenticates lane connections and runs their commands (one at a time per lane)."""

    def __init__(self, secret: bytes, spawner: Spawner, *, kill_grace_s: float = 2.0,
                 extra_env: Mapping[str, str] | None = None,
                 sync: Callable[[], None] = os.sync,
                 bridge_dir: str = RUN_DIR + "/mac",
                 open_host: Callable[[], Any] | None = None,
                 open_service: Callable[[], Any] | None = None,
                 network: Callable[[], Awaitable[Any]] | None = None,
                 open_tunnel: Callable[[], Any] | None = None) -> None:
        if len(secret) != proto.SECRET_BYTES:
            raise ValueError("the secret must be 32 bytes")
        self.secret = secret
        self.spawner = spawner
        self.kill_grace_s = kill_grace_s
        self.extra_env = dict(extra_env or {})
        self.sync = sync
        self.bridge_dir = bridge_dir
        self.open_host = open_host or _open_bridge_host
        self.open_service = open_service or _open_service_host
        self.open_tunnel = open_tunnel
        # Each run's own network namespace (only `lo`); elsewhere (tests) the current one.
        self.network = network or (RunNetwork.create if sys.platform.startswith("linux")
                                   else SharedNetwork.create)
        self.lanes: dict[int, _Connection] = {}

    async def serve(self, reader: asyncio.StreamReader, writer: asyncio.StreamWriter,
                    lane: int) -> None:
        await _Connection(self, reader, writer, lane).handle()


class _Connection:
    def __init__(self, server: AgentServer, reader: asyncio.StreamReader,
                 writer: asyncio.StreamWriter, lane: int) -> None:
        self.server, self.reader, self.writer, self.lane = server, reader, writer, lane
        self._frames = proto.FrameReader()
        self._pending: list[dict[str, Any]] = []
        self._send_lock = asyncio.Lock()
        self._closed = False
        self._run_task: asyncio.Task[None] | None = None
        self._proc: RunningProcess | None = None
        self._run_id: str | None = None
        # The run still starting, and the strongest signal sent meanwhile (delivered once
        # its process exists: a Stop pressed at once must not be lost).
        self._starting: str | None = None
        self._pending_signal: str | None = None

    async def handle(self) -> None:
        try:
            if not await self._authenticate():
                return
            previous = self.server.lanes.get(self.lane)
            self.server.lanes[self.lane] = self
            if previous is not None:
                await previous.close()  # the host reconnected: the newer connection wins
            await self._loop()
        except (proto.ProtocolError, OSError, asyncio.IncompleteReadError):
            pass
        finally:
            await self._stop_run()
            if self.server.lanes.get(self.lane) is self:
                del self.server.lanes[self.lane]
            await self._close_writer()

    async def close(self) -> None:
        await self._stop_run()
        await self._close_writer()

    async def _next(self) -> dict[str, Any] | None:
        while not self._pending:
            data = await self.reader.read(65536)
            if not data:
                return None
            self._pending.extend(self._frames.feed(data))
        return self._pending.pop(0)

    async def _authenticate(self) -> bool:
        hello = await asyncio.wait_for(self._next(), HANDSHAKE_TIMEOUT_S)
        client_nonce = proto.parse_nonce(hello.get("client_nonce")) if hello else None
        if hello is None or hello["type"] != "hello" or not proto.is_int(hello.get("lane")) \
                or hello["lane"] != self.lane or client_nonce is None:
            await self._send_error("auth", "expected hello for this lane")
            return False
        server_nonce = os.urandom(proto.NONCE_BYTES)
        await self._send({"type": "challenge", "server_nonce": server_nonce.hex()})
        auth = await asyncio.wait_for(self._next(), HANDSHAKE_TIMEOUT_S)
        mac = auth.get("mac") if auth is not None and auth["type"] == "auth" else None
        expected = proto.auth_mac(self.server.secret, server_nonce, client_nonce, self.lane)
        if not isinstance(mac, str) or not mac.isascii() \
                or not hmac.compare_digest(mac.encode(), expected.encode()):
            await self._send_error("auth", "authentication failed")
            return False
        await self._send({"type": "ready", "lane": self.lane,
                          "mac": proto.server_proof(self.server.secret, server_nonce,
                                                    client_nonce, self.lane)})
        return True

    async def _loop(self) -> None:
        while True:
            msg = await self._next()
            if msg is None:
                return
            kind = msg["type"]
            if kind == "run":
                if self._run_task is not None and not self._run_task.done():
                    await self._send_error("busy", "a command is already running in this lane")
                    continue
                try:
                    run = proto.parse_run(msg)
                except proto.ProtocolError as exc:
                    await self._send_error("bad_request", str(exc))
                    continue
                self._starting, self._pending_signal = run.run_id, None
                self._run_task = asyncio.create_task(self._execute(run))
            elif kind == "sync":
                # Before the host snapshots the environment disk: everything on it now.
                self.server.sync()
                await self._send({"type": "synced"})
            elif kind == "signal":
                sig = msg.get("sig")
                if sig not in proto.SIGNALS:
                    await self._send_error("bad_request", "sig must be INT, TERM or KILL")
                elif self._proc is not None and msg.get("run_id") == self._run_id:
                    self._proc.signal(sig)
                elif self._proc is None and msg.get("run_id") == self._starting \
                        and self._run_task is not None and not self._run_task.done():
                    pending = self._pending_signal
                    if pending is None or SIGNAL_SEVERITY[sig] > SIGNAL_SEVERITY[pending]:
                        self._pending_signal = sig
            else:
                await self._send_error("bad_request", f"unknown message type {kind!r}")

    async def _execute(self, run: proto.RunRequest) -> None:
        env = run_environment(run, self.server.extra_env, self.lane)
        try:
            network = await self.server.network()
        except Exception as exc:  # noqa: BLE001 - no private network, no run (fail closed)
            await self._refuse_spawn(run, f"agentd: the run's network: {exc}")
            return
        forwards = MacPorts(run.run_id, self.server.secret, self.server.open_service, network)
        proxy = None
        bridge = None
        try:
            if run.proxy is not None:
                # The run's proxy port, inside its own namespace: only this run reaches it.
                lane = self.lane
                proxy = await network.serve(
                    proto.PROXY_PORT_BASE + lane,
                    lambda r, w: tunnel(lane, r, w, open_host=self.server.open_tunnel))
            bridge = await self._bridge_for(run, forwards) if run.tickets else None
            await self._execute_with(run, env, bridge, network)
        except Exception as exc:  # noqa: BLE001 - reported to the host, never fatal to agentd
            await self._refuse_spawn(run, f"{type(exc).__name__}: {exc}")
        finally:
            forwards.close()  # a Mac port lives exactly as long as the run that opened it
            if proxy is not None:
                proxy.close()
            if bridge is not None:
                server, path = bridge
                server.close()
                with contextlib.suppress(OSError):
                    os.unlink(path)
            network.close()

    async def _refuse_spawn(self, run: proto.RunRequest, why: str) -> None:
        self._starting = self._pending_signal = None
        await self._send_error("spawn", why)
        await self._send({"type": "exit", "run_id": run.run_id, "code": 127,
                          "signal": None, "timed_out": False})

    async def _bridge_for(self, run: proto.RunRequest,
                          forwards: MacPorts) -> tuple[Any, str] | None:
        """The run's own `mac` socket (bound into its namespace as /run/mac.sock): each call
        is stamped with this run, signed with the boot secret, and forwarded to the host."""
        os.makedirs(self.server.bridge_dir, mode=0o711, exist_ok=True)
        path = f"{self.server.bridge_dir}/{run.run_id}.sock"
        with contextlib.suppress(OSError):
            os.unlink(path)

        async def client(reader: asyncio.StreamReader, writer: asyncio.StreamWriter) -> None:
            await bridge_call(run.run_id, self.server.secret, reader, writer, self.server.open_host,
                              forward=forwards.open)

        server = await asyncio.start_unix_server(client, path=path)
        os.chmod(path, 0o666)  # the lane user connects; only this run's namespace sees it
        return server, path

    async def _execute_with(self, run: proto.RunRequest, env: dict[str, str],
                            bridge: tuple[Any, str] | None, network: Any) -> None:
        spawn: dict[str, Any] = {}
        if bridge is not None:
            spawn["mac_socket"] = bridge[1]
        if network.fd is not None:
            spawn["netns"] = network.fd
        try:
            proc = await self.server.spawner.start(run, self.lane, env, **spawn)
        except Exception as exc:  # noqa: BLE001 - reported to the host, never fatal to agentd
            await self._refuse_spawn(run, f"{type(exc).__name__}: {exc}")
            return
        self._proc, self._run_id = proc, run.run_id
        pending, self._pending_signal, self._starting = self._pending_signal, None, None
        if pending is not None:
            proc.signal(pending)
        pump = asyncio.create_task(self._pump(run.run_id, proc))
        waiter = asyncio.ensure_future(proc.wait())
        timed_out = False
        try:
            done, _ = await asyncio.wait({waiter}, timeout=run.timeout_s)
            if not done:
                timed_out = True
                proc.signal("INT")
                done, _ = await asyncio.wait({waiter}, timeout=self.server.kill_grace_s)
                if not done:
                    proc.signal("KILL")
            code, sig = await waiter
            try:
                await asyncio.wait_for(pump, OUTPUT_DRAIN_S)
            except TimeoutError:
                pump.cancel()
        except asyncio.CancelledError:
            proc.signal("KILL")
            pump.cancel()
            raise
        finally:
            self._proc = self._run_id = None
        if run.binds:
            # An edit run wrote a workspace clone: every write reaches the host before the
            # app looks at what changed.
            self.server.sync()
        await self._send({"type": "exit", "run_id": run.run_id, "code": code, "signal": sig,
                          "timed_out": timed_out})

    async def _pump(self, run_id: str, proc: RunningProcess) -> None:
        async for stream, data in proc.output():
            for start in range(0, len(data), proto.MAX_OUT_CHUNK):
                chunk = data[start:start + proto.MAX_OUT_CHUNK]
                await self._send({"type": "out", "run_id": run_id, "stream": stream,
                                  "data": base64.b64encode(chunk).decode("ascii")})

    async def _stop_run(self) -> None:
        task = self._run_task
        if task is None or task.done():
            return
        if self._proc is not None:
            self._proc.signal("KILL")
        else:
            self._pending_signal = "KILL"  # still starting: killed the moment it exists
        try:
            await asyncio.wait_for(asyncio.shield(task), self.server.kill_grace_s + 3)
        except (TimeoutError, asyncio.CancelledError):
            task.cancel()

    async def _send_error(self, code: str, message: str) -> None:
        await self._send({"type": "error", "code": code, "message": message})

    async def _send(self, msg: dict[str, Any]) -> None:
        async with self._send_lock:
            if self._closed or self.writer.is_closing():
                return
            try:
                self.writer.write(proto.encode(msg))
                await self.writer.drain()
            except (ConnectionError, OSError):
                self._closed = True

    async def _close_writer(self) -> None:
        self._closed = True
        with contextlib.suppress(Exception):
            self.writer.close()
            await self.writer.wait_closed()


# ---------------------------------------------------------------------------------------
# Guest configuration (the second line the host writes on hvc0 at boot)

_TAG = re.compile(r"[A-Za-z0-9_-]{1,36}")
_SYSTEM_TOPS = frozenset({"bin", "sbin", "etc", "dev", "proc", "sys", "lib", "usr", "tmp",
                          "root", "var", "run"})


@dataclass(frozen=True)
class Mount:
    tag: str
    path: str
    read_only: bool


@dataclass(frozen=True)
class GuestConfig:
    lanes: int
    lane_uid: int
    time: float
    mounts: tuple[Mount, ...]
    workspaces_tag: str | None = None  # read-write share of the run workspaces (binds only)
    env_disk: bool = False  # keep the agent's installs on /dev/vda (else a tmpfs)


def is_valid_mount_point(path: str) -> bool:
    """Same rule as LaneProtocol.isValidMountPoint: absolute, no '..', no control
    characters, never over the guest's own system folders."""
    if not path.startswith("/") or len(path) < 2 or "/../" in path or path.endswith("/..") \
            or any(ord(c) < 0x20 or ord(c) == 0x7F for c in path):
        return False
    top = path.strip("/").split("/")[0]
    return top not in _SYSTEM_TOPS


def parse_config(text: str) -> GuestConfig:
    raw = json.loads(text)
    if not isinstance(raw, dict):
        raise ValueError("config must be an object")
    lanes, uid, now = raw.get("lanes"), raw.get("lane_uid"), raw.get("time")
    if not proto.is_int(lanes) or not 1 <= lanes <= 64:
        raise ValueError("lanes must be 1-64")
    if not proto.is_int(uid) or not 0 < uid < 2**31:
        raise ValueError("lane_uid must be a positive uid (never root)")
    if isinstance(now, bool) or not isinstance(now, int | float) or now <= 0:
        raise ValueError("time must be the host's epoch seconds")
    mounts: list[Mount] = []
    entries = raw.get("mounts", [])
    if not isinstance(entries, list) or len(entries) > 64:
        raise ValueError("mounts must be a list")
    for entry in entries:
        if not isinstance(entry, dict):
            raise ValueError("a mount must be an object")
        tag, path, ro = entry.get("tag"), entry.get("path"), entry.get("ro", True)
        if not isinstance(tag, str) or not _TAG.fullmatch(tag):
            raise ValueError(f"invalid share tag {tag!r}")
        if not isinstance(path, str) or not is_valid_mount_point(path):
            raise ValueError(f"invalid mount point {path!r}")
        if not isinstance(ro, bool):
            raise ValueError("ro must be a boolean")
        mounts.append(Mount(tag, path, ro))
    if len({m.tag for m in mounts}) != len(mounts) or len({m.path for m in mounts}) != len(mounts):
        raise ValueError("duplicate share tag or mount point")
    workspaces = raw.get("workspaces_tag")
    if workspaces is not None and (not isinstance(workspaces, str) or not _TAG.fullmatch(workspaces)
                                   or workspaces in {m.tag for m in mounts}):
        raise ValueError("invalid workspaces tag")
    env_disk = raw.get("env_disk", False)
    if not isinstance(env_disk, bool):
        raise ValueError("env_disk must be a boolean")
    return GuestConfig(lanes=lanes, lane_uid=uid, time=float(now), mounts=tuple(mounts),
                       workspaces_tag=workspaces, env_disk=env_disk)


# ---------------------------------------------------------------------------------------
# Linux: libc calls, guest preparation and the lane spawner. Never imported on macOS.

MS_RDONLY, MS_NOSUID, MS_NODEV, MS_NOEXEC = 1, 2, 4, 8
MS_REMOUNT, MS_BIND, MS_REC, MS_PRIVATE = 32, 4096, 16384, 1 << 18
MNT_DETACH = 2
SYS_PIVOT_ROOT = 41  # aarch64 (the guest is always arm64)
PR_CAPBSET_DROP, PR_SET_NO_NEW_PRIVS = 24, 38
EINVAL = 22
# A run's /dev, by allowlist: (name, major, minor). Nothing else (no consoles, no disks).
DEV_NODES = (("null", 1, 3), ("zero", 1, 5), ("full", 1, 7), ("random", 1, 8),
             ("urandom", 1, 9), ("tty", 5, 0))
# Dropped from a privileged run's bounding set: each could undo the masks or reach the
# kernel (mounts, ptrace, modules, raw devices, open_by_handle_at, bpf, reboot, ...).
DROPPED_CAPS = (2, 9, 12, 16, 17, 19, 21, 22, 25, 27, 30, 32, 33, 34, 38, 39)

_libc_handle: Any = None


def _libc() -> Any:
    global _libc_handle
    if _libc_handle is None:
        import ctypes

        _libc_handle = ctypes.CDLL(None, use_errno=True)
    return _libc_handle


def _check(result: int, what: str) -> None:
    if result != 0:
        import ctypes

        err = ctypes.get_errno()
        raise OSError(err, f"{what}: {os.strerror(err)}")


def _mount(source: str | None, target: str, fstype: str | None, flags: int,
           data: str | None = None) -> None:
    import ctypes

    def enc(text: str | None) -> bytes | None:
        return text.encode() if text is not None else None

    _check(_libc().mount(enc(source), enc(target), enc(fstype), ctypes.c_ulong(flags),
                         enc(data)), f"mount {target}")


def _set_clock(epoch: float) -> None:
    import ctypes

    class Timespec(ctypes.Structure):
        _fields_ = [("tv_sec", ctypes.c_long), ("tv_nsec", ctypes.c_long)]

    ts = Timespec(int(epoch), int((epoch % 1) * 1e9))
    _check(_libc().clock_settime(0, ctypes.byref(ts)), "clock_settime")


def _write(path: str, text: str) -> None:
    with open(path, "w", encoding="ascii") as handle:
        handle.write(text)


def prepare_guest(cfg: GuestConfig) -> str | None:
    """Clock, lane user, the environment overlay, shares and cgroups. Returns the cgroup
    root, or None when cgroups are unavailable (runs then go without limits)."""
    with contextlib.suppress(OSError):
        _set_clock(cfg.time)
    uid = cfg.lane_uid
    with open("/etc/passwd", encoding="utf-8") as handle:
        has_lane = any(line.startswith("lane:") for line in handle)
    if not has_lane:  # before the overlay: lanes see it through the lower layer
        with open("/etc/passwd", "a", encoding="utf-8") as handle:
            handle.write(f"lane:x:{uid}:{uid}:lane:/tmp:/bin/sh\n")
        with open("/etc/group", "a", encoding="utf-8") as handle:
            handle.write(f"lane:x:{uid}:\n")
    os.makedirs(OLD_ROOT, mode=0o700, exist_ok=True)
    for path in (ENV_ROOT, ENV_UPPER, SHARES_DIR):
        os.makedirs(path, mode=0o700, exist_ok=True)
    if not (cfg.env_disk and _mount_env_disk()):
        _mount("envstore", ENV_UPPER, "tmpfs", MS_NOSUID | MS_NODEV, "mode=0700")
    for sub in ("upper", "work"):
        os.makedirs(f"{ENV_UPPER}/{sub}", mode=0o755, exist_ok=True)
        os.chmod(f"{ENV_UPPER}/{sub}", 0o755)  # the overlay root takes the upper root's mode
    _mount("agentenv", ENV_ROOT, "overlay", 0,
           f"lowerdir=/,upperdir={ENV_UPPER}/upper,workdir={ENV_UPPER}/work")
    for mount in cfg.mounts:
        source = f"{SHARES_DIR}/{mount.tag}"
        os.makedirs(source, mode=0o700, exist_ok=True)
        flags = MS_NOSUID | MS_NODEV | (MS_RDONLY if mount.read_only else 0)
        _mount(mount.tag, source, "virtiofs", flags)
        _makedirs_traversable(ENV_ROOT, mount.path)
    if cfg.workspaces_tag is not None:
        source = f"{SHARES_DIR}/{cfg.workspaces_tag}"
        os.makedirs(source, mode=0o700, exist_ok=True)
        _mount(cfg.workspaces_tag, source, "virtiofs", MS_NOSUID | MS_NODEV)
    _write(LANES_PATH, f"{cfg.lanes}\n")
    try:
        root = "/sys/fs/cgroup"
        _write(root + "/cgroup.subtree_control", "+cpu +memory +pids")
        os.makedirs(CGROUP_ROOT, exist_ok=True)
        _write(CGROUP_ROOT + "/cgroup.subtree_control", "+cpu +memory +pids")
        for lane in range(cfg.lanes):
            lane_dir = f"{CGROUP_ROOT}/lane-{lane}"
            os.makedirs(lane_dir, exist_ok=True)
            _write(lane_dir + "/cgroup.subtree_control", "+cpu +memory +pids")
        return CGROUP_ROOT
    except OSError as exc:
        print(f"agentd: cgroups unavailable ({exc}); runs have no limits", file=sys.stderr)
        return None


def _mount_env_disk() -> bool:
    """The persistent environment: ext4 on /dev/vda (formatted on first boot), holding the
    overlay's upper layer, so what the agent installs survives restarts. False when there
    is no disk (the caller falls back to a tmpfs)."""
    import subprocess

    if not os.path.exists(ENV_DISK):
        return False
    flags = MS_NOSUID | MS_NODEV
    try:
        _mount(ENV_DISK, ENV_UPPER, "ext4", flags)
    except OSError:
        # A blank disk: make the filesystem once. (A damaged one the host rolls back.)
        made = subprocess.run(["mkfs.ext4", "-q", "-F", "-L", "agentenv", "-m", "0", ENV_DISK],
                              capture_output=True, check=False)
        if made.returncode != 0:
            print(f"agentd: mkfs failed: {made.stderr[-300:]!r}", file=sys.stderr)
            return False
        _mount(ENV_DISK, ENV_UPPER, "ext4", flags)
    os.chmod(ENV_UPPER, 0o700)
    return True


def _makedirs_traversable(root: str, path: str) -> None:
    """Creates `path` under `root` with every new component 0755 (a lane walks it)."""
    current = root
    for part in path.strip("/").split("/"):
        current += "/" + part
        if not os.path.isdir(current):
            os.mkdir(current, 0o755)
            os.chmod(current, 0o755)


class ChildReaper:
    """PID 1 duty: reaps every child (orphans included) and hands each registered child's
    wait status to its future. Register right after fork, before any await."""

    def __init__(self) -> None:
        self._waiters: dict[int, asyncio.Future[int]] = {}

    def install(self, loop: asyncio.AbstractEventLoop) -> None:
        loop.add_signal_handler(signal.SIGCHLD, self.reap)

    def register(self, pid: int) -> asyncio.Future[int]:
        future: asyncio.Future[int] = asyncio.get_running_loop().create_future()
        self._waiters[pid] = future
        return future

    def reap(self) -> None:
        while True:
            try:
                pid, status = os.waitpid(-1, os.WNOHANG)
            except ChildProcessError:
                return
            if pid == 0:
                return
            future = self._waiters.pop(pid, None)
            if future is not None and not future.done():
                future.set_result(status)


def _close_except(keep: set[int]) -> None:
    for name in os.listdir("/proc/self/fd"):
        fd = int(name)
        if fd > 2 and fd not in keep:
            with contextlib.suppress(OSError):
                os.close(fd)


def _report(fd: int, text: str) -> None:
    with contextlib.suppress(OSError):
        os.write(fd, text.encode("utf-8", "replace"))


def _read_only_bind(path: str) -> None:
    _mount(path, path, None, MS_BIND)
    _mount(None, path, None, MS_BIND | MS_REMOUNT | MS_RDONLY | MS_NOSUID | MS_NODEV)


def visible_mounts(visible: tuple[str, ...] | None, mounts: tuple[Mount, ...],
                   binds: tuple[proto.Bind, ...] = ()) -> tuple[Mount, ...]:
    """The granted folders a run sees: every configured one (None), or exactly `visible`,
    each of which must be configured; an edit run's binds must be among them. The rest
    stay empty mount points in its namespace (workspaces with several folders, slice C)."""
    if visible is None:
        return mounts
    configured = {m.path for m in mounts}
    for path in visible:
        if path not in configured:
            raise PermissionError(f"{path} is not a granted folder")
    for bind in binds:
        if bind.path not in visible:
            raise PermissionError(f"{bind.path} is not one of this run's folders")
    return tuple(m for m in mounts if m.path in set(visible))


def resolve_binds(binds: tuple[proto.Bind, ...], mounts: tuple[Mount, ...],
                  workspaces: str | None) -> dict[str, str]:
    """{mount path: workspace clone folder} for an edit run. A bind may only stand in for a
    configured granted folder, and its source must resolve inside the workspaces share."""
    if not binds:
        return {}
    if workspaces is None:
        raise PermissionError("this VM has no workspaces share")
    paths = {m.path for m in mounts}
    base = os.path.realpath(workspaces)
    out: dict[str, str] = {}
    for bind in binds:
        if bind.path not in paths:
            raise PermissionError(f"{bind.path} is not a granted folder")
        source = os.path.realpath(os.path.join(base, bind.source))
        if not source.startswith(base + "/") or not os.path.isdir(source) \
                or os.path.islink(os.path.join(base, bind.source)):
            raise PermissionError("a bind source must be a workspace folder")
        out[bind.path] = source
    return out


def _setup_lane_namespace(lane: int, mounts: tuple[Mount, ...],
                          binds: Mapping[str, str] | None = None,
                          mac_socket: str | None = None, read_only_root: bool = False) -> None:
    """Inside the run's fresh mount namespace (as its PID 1): build the lane's root on the
    environment overlay, then pivot into it and detach agentd's root for good.

    `read_only_root` (every lane run): the shared environment is read-only in this
    namespace, so a run can leave nothing there for another run (another project's) to
    find; it writes only its own /tmp (its HOME), /dev/shm, /run and the folders it was
    given. Only installs (privileged, which see no owner folder) change the environment."""
    import stat

    root = ENV_ROOT
    _mount(None, "/", None, MS_REC | MS_PRIVATE)
    _mount("proc", root + "/proc", "proc", MS_NOSUID | MS_NODEV | MS_NOEXEC)
    # Kernel knobs read-only: a privileged run must not set core_pattern, the modprobe
    # path or a uevent helper (each runs a program as full root outside the lane).
    for path in ("/proc/sys", "/proc/sysrq-trigger"):
        _read_only_bind(root + path)
    _mount("sysfs", root + "/sys", "sysfs", MS_NOSUID | MS_NODEV | MS_NOEXEC | MS_RDONLY)
    _mount("lanetmp", root + "/tmp", "tmpfs", MS_NOSUID | MS_NODEV, "mode=1777,size=512m")
    # A fresh /dev by allowlist: no consoles, no disks, no kernel memory.
    dev = root + "/dev"
    _mount("lanedev", dev, "tmpfs", MS_NOSUID | MS_NOEXEC, "mode=0755,size=64k")
    for name, major, minor in DEV_NODES:
        os.mknod(f"{dev}/{name}", stat.S_IFCHR | 0o666, os.makedev(major, minor))
        os.chmod(f"{dev}/{name}", 0o666)
    for sub, mode in (("pts", 0o755), ("shm", 0o1777)):
        os.mkdir(f"{dev}/{sub}", mode)
    os.chmod(f"{dev}/shm", 0o1777)
    _mount("devpts", f"{dev}/pts", "devpts", MS_NOSUID | MS_NOEXEC,
           "newinstance,ptmxmode=0666,mode=0620")
    _mount("laneshm", f"{dev}/shm", "tmpfs", MS_NOSUID | MS_NODEV, "mode=1777,size=64m")
    for link, target in (("ptmx", "pts/ptmx"), ("fd", "/proc/self/fd"),
                         ("stdin", "/proc/self/fd/0"), ("stdout", "/proc/self/fd/1"),
                         ("stderr", "/proc/self/fd/2")):
        os.symlink(target, f"{dev}/{link}")
    for mount in mounts:  # the owner's folders, at their own paths (an edit run: its clone)
        target = root + mount.path
        clone = (binds or {}).get(mount.path)
        _mount(clone or f"{SHARES_DIR}/{mount.tag}", target, None, MS_BIND | MS_REC)
        if mount.read_only and clone is None:
            _mount(None, target, None, MS_BIND | MS_REMOUNT | MS_RDONLY | MS_NOSUID | MS_NODEV)
    # A private /run per run; a ticketed run finds its own `mac` socket there.
    _mount("lanerun", root + "/run", "tmpfs", MS_NOSUID | MS_NODEV | MS_NOEXEC, "mode=0755,size=1m")
    if mac_socket is not None:
        with open(root + "/run/mac.sock", "w", encoding="ascii"):
            pass
        _mount(mac_socket, root + "/run/mac.sock", None, MS_BIND)
    if read_only_root:  # this namespace's copy of the mount only; agentd's stays writable
        _mount(None, root, None, MS_BIND | MS_REMOUNT | MS_RDONLY | MS_NOSUID | MS_NODEV)
    libc = _libc()
    _check(libc.syscall(SYS_PIVOT_ROOT, root.encode(), (root + OLD_ROOT).encode()),
           "pivot_root")
    os.chdir("/")
    _check(libc.umount2(OLD_ROOT.encode(), MNT_DETACH), "umount old root")
    host = f"lane-{lane}".encode()
    _check(libc.sethostname(host, len(host)), "sethostname")


def _child_command(run: proto.RunRequest, env: dict[str, str], uid: int, out_w: int,
                   err_w: int) -> NoReturn:
    """The run's command: its own session and process group, privileges dropped."""
    try:
        os.setsid()
        for sig in (signal.SIGINT, signal.SIGTERM, signal.SIGHUP, signal.SIGQUIT,
                    signal.SIGPIPE, signal.SIGXFSZ, signal.SIGCHLD):
            signal.signal(sig, signal.SIG_DFL)
        signal.pthread_sigmask(signal.SIG_SETMASK, [])
        devnull = os.open("/dev/null", os.O_RDONLY)
        os.dup2(devnull, 0)
        os.dup2(out_w, 1)
        os.dup2(err_w, 2)
        if run.user == "lane":
            os.setgroups([])
            os.setgid(uid)
            os.setuid(uid)
            _check(_libc().prctl(PR_SET_NO_NEW_PRIVS, 1, 0, 0, 0), "no_new_privs")
        else:
            import ctypes

            for cap in DROPPED_CAPS:
                if _libc().prctl(PR_CAPBSET_DROP, cap, 0, 0, 0) != 0 \
                        and ctypes.get_errno() != EINVAL:  # EINVAL: cap unknown to this kernel
                    raise OSError(ctypes.get_errno(), f"could not drop capability {cap}")
        os.chdir(run.cwd)
        os.execve("/bin/sh", ["sh", "-c", run.command], env)
    except BaseException as exc:  # noqa: BLE001 - the child must never return
        _report(2, f"agentd: {exc}\n")
    os._exit(126)


def _child_init(run: proto.RunRequest, lane: int, env: dict[str, str], uid: int,
                mounts: tuple[Mount, ...], binds: Mapping[str, str], out_w: int, err_w: int,
                status_w: int, mac_socket: str | None = None) -> NoReturn:
    """PID 1 of the run's namespaces: sets them up, starts the command, forwards INT/TERM
    to its process group and reports its status. Its exit ends the whole namespace."""
    line = b"x 126\n"
    try:
        _setup_lane_namespace(lane, mounts, binds, mac_socket,
                              read_only_root=run.user == "lane")
        child = os.fork()
        if child == 0:
            os.close(status_w)
            _child_command(run, env, uid, out_w, err_w)
        os.close(out_w)
        os.close(err_w)

        def forward(signum: int, _frame: object) -> None:
            with contextlib.suppress(ProcessLookupError):
                os.killpg(child, signum)

        for sig in (signal.SIGINT, signal.SIGTERM, signal.SIGHUP, signal.SIGQUIT):
            signal.signal(sig, forward)
        while True:
            pid, status = os.waitpid(-1, 0)
            if pid == child:
                break
        if os.WIFSIGNALED(status):
            line = f"s {os.WTERMSIG(status)}\n".encode()
        else:
            line = f"x {os.WEXITSTATUS(status)}\n".encode()
    except BaseException as exc:  # noqa: BLE001
        _report(err_w, f"agentd: lane setup failed: {exc}\n")
    _report(status_w, line.decode())
    os._exit(0)


def _child_holder(run: proto.RunRequest, lane: int, env: dict[str, str], uid: int,
                  mounts: tuple[Mount, ...], binds: Mapping[str, str], cgroup: str | None,
                  out_w: int, err_w: int, status_w: int, pid_w: int,
                  mac_socket: str | None = None, netns: int | None = None) -> NoReturn:
    """Forked from agentd: joins the run's cgroup and its own network namespace, unshares
    the other namespaces and forks their PID 1, whose pid it reports to agentd before
    waiting for it."""
    code = 127
    try:
        signal.set_wakeup_fd(-1)
        for sig in (signal.SIGCHLD, signal.SIGINT, signal.SIGTERM):
            signal.signal(sig, signal.SIG_DFL)
        os.setsid()
        _close_except({out_w, err_w, status_w, pid_w} | ({netns} if netns is not None else set()))
        if netns is not None:  # before anything else: the run never sees agentd's loopback
            os.setns(netns, os.CLONE_NEWNET)
            os.close(netns)
        if cgroup is not None:
            with contextlib.suppress(OSError):
                _write(cgroup + "/cgroup.procs", str(os.getpid()))
        os.unshare(os.CLONE_NEWNS | os.CLONE_NEWUTS | os.CLONE_NEWIPC | os.CLONE_NEWPID)
        init = os.fork()
        if init == 0:
            os.close(pid_w)
            _child_init(run, lane, env, uid, mounts, binds, out_w, err_w, status_w, mac_socket)
        os.write(pid_w, struct.pack(">i", init))
        for fd in (pid_w, out_w, err_w, status_w):
            os.close(fd)
        _, status = os.waitpid(init, 0)
        code = os.waitstatus_to_exitcode(status)
        code = 128 - code if code < 0 else code
    except BaseException as exc:  # noqa: BLE001
        _report(err_w, f"agentd: lane setup failed: {exc}\n")
    os._exit(code & 0xFF)


class LinuxProcess:
    def __init__(self, loop: asyncio.AbstractEventLoop, holder: int, init: int | None,
                 holder_status: asyncio.Future[int], out_fd: int, err_fd: int, status_fd: int,
                 cgroup: str | None) -> None:
        self._loop, self._holder, self._init = loop, holder, init
        self._holder_status = holder_status
        self._status_fd, self._cgroup = status_fd, cgroup
        self._queue: asyncio.Queue[tuple[str, bytes] | None] = asyncio.Queue()
        self._fds = {out_fd: "o", err_fd: "e"}
        self._paused: set[int] = set()
        self._result: tuple[int | None, int | None] | None = None
        for fd in self._fds:
            os.set_blocking(fd, False)
            loop.add_reader(fd, self._readable, fd)

    def _readable(self, fd: int) -> None:
        try:
            data = os.read(fd, proto.MAX_OUT_CHUNK)
        except BlockingIOError:
            return
        except OSError:
            data = b""
        if data:
            self._queue.put_nowait((self._fds[fd], data))
            if self._queue.qsize() >= QUEUE_HIGH_WATER:  # backpressure: the host is slower
                self._loop.remove_reader(fd)
                self._paused.add(fd)
            return
        self._loop.remove_reader(fd)
        os.close(fd)
        del self._fds[fd]
        self._paused.discard(fd)
        if not self._fds:
            self._queue.put_nowait(None)

    async def output(self) -> AsyncIterator[tuple[str, bytes]]:
        while True:
            item = await self._queue.get()
            if item is None:
                return
            if self._paused and self._queue.qsize() < QUEUE_HIGH_WATER // 2:
                for fd in list(self._paused):
                    self._paused.discard(fd)
                    self._loop.add_reader(fd, self._readable, fd)
            yield item

    async def wait(self) -> tuple[int | None, int | None]:
        if self._result is None:
            status = await asyncio.shield(self._holder_status)
            line = b""
            with contextlib.suppress(OSError):
                line = os.read(self._status_fd, 64)
            with contextlib.suppress(OSError):
                os.close(self._status_fd)
            parts = line.decode("ascii", "replace").split()
            if len(parts) == 2 and parts[0] in ("x", "s") and parts[1].isdigit():
                value = int(parts[1])
                self._result = (value, None) if parts[0] == "x" else (None, value)
            else:
                code = os.waitstatus_to_exitcode(status)
                # No status line: the namespace was killed (KILL) or setup failed.
                self._result = (None, code - 128) if code > 128 else (code or 127, None)
            if self._cgroup is not None:
                self._loop.create_task(_remove_cgroup(self._cgroup))
        return self._result

    def signal(self, sig: str) -> None:
        if self._result is not None or self._holder_status.done():
            return
        target = self._init if self._init and sig != "KILL" else (self._init or self._holder)
        with contextlib.suppress(ProcessLookupError, PermissionError):
            os.kill(target, SIGNAL_NUMBERS[sig])


async def _remove_cgroup(path: str) -> None:
    for _ in range(50):
        try:
            os.rmdir(path)
            return
        except FileNotFoundError:
            return
        except OSError:
            await asyncio.sleep(0.02)


class LinuxSpawner:
    def __init__(self, *, lane_uid: int, reaper: ChildReaper, cgroup_root: str | None,
                 mounts: tuple[Mount, ...], workspaces: str | None = None) -> None:
        self.lane_uid, self.reaper, self.cgroup_root = lane_uid, reaper, cgroup_root
        self.mounts = mounts
        self.workspaces = workspaces
        self._serial = 0

    def _cgroup_for(self, lane: int, run: proto.RunRequest) -> str | None:
        if self.cgroup_root is None:
            return None
        self._serial += 1
        path = f"{self.cgroup_root}/lane-{lane}/run-{self._serial}"
        try:
            os.makedirs(path)
            if run.memory_max is not None:
                _write(path + "/memory.max", str(run.memory_max))
            if run.cpu_weight is not None:
                _write(path + "/cpu.weight", str(run.cpu_weight))
            _write(path + "/pids.max", str(DEFAULT_PIDS_MAX))
        except OSError as exc:
            print(f"agentd: cgroup {path}: {exc}", file=sys.stderr)
            return None
        return path

    async def start(self, run: proto.RunRequest, lane: int, env: dict[str, str], *,
                    mac_socket: str | None = None, netns: int | None = None) -> LinuxProcess:
        loop = asyncio.get_running_loop()
        # Both refuse before forking: only this run's folders, and binds only over them.
        mounts = visible_mounts(run.visible, self.mounts, run.binds)
        binds = resolve_binds(run.binds, mounts, self.workspaces)
        cgroup = self._cgroup_for(lane, run)
        out_r, out_w = os.pipe()
        err_r, err_w = os.pipe()
        status_r, status_w = os.pipe()
        pid_r, pid_w = os.pipe()
        holder = os.fork()
        if holder == 0:
            for fd in (out_r, err_r, status_r, pid_r):
                os.close(fd)
            _child_holder(run, lane, env, self.lane_uid, mounts, binds, cgroup, out_w, err_w,
                          status_w, pid_w, mac_socket, netns)
        holder_status = self.reaper.register(holder)
        for fd in (out_w, err_w, status_w, pid_w):
            os.close(fd)
        init = await _read_pid(loop, pid_r)
        return LinuxProcess(loop, holder, init, holder_status, out_r, err_r, status_r, cgroup)


async def _read_pid(loop: asyncio.AbstractEventLoop, fd: int) -> int | None:
    os.set_blocking(fd, False)
    ready: asyncio.Future[None] = loop.create_future()
    data = b""

    def readable() -> None:
        nonlocal data
        try:
            chunk = os.read(fd, 4 - len(data))
        except BlockingIOError:
            return
        data += chunk
        if (not chunk or len(data) == 4) and not ready.done():
            ready.set_result(None)

    loop.add_reader(fd, readable)
    try:
        await asyncio.wait_for(ready, 10)
    finally:
        loop.remove_reader(fd)
        os.close(fd)
    return struct.unpack(">i", data)[0] if len(data) == 4 else None


async def _open_bridge_host() -> tuple[asyncio.StreamReader, asyncio.StreamWriter]:
    sock = socket.socket(socket.AF_VSOCK, socket.SOCK_STREAM)
    sock.setblocking(False)
    await asyncio.get_running_loop().sock_connect(
        sock, (socket.VMADDR_CID_HOST, proto.BRIDGE_VSOCK_PORT))
    return await asyncio.open_connection(sock=sock)


MAX_BRIDGE_STDIN = 1 << 20


async def _open_service_host() -> tuple[asyncio.StreamReader, asyncio.StreamWriter]:
    sock = socket.socket(socket.AF_VSOCK, socket.SOCK_STREAM)
    sock.setblocking(False)
    await asyncio.get_running_loop().sock_connect(
        sock, (socket.VMADDR_CID_HOST, proto.SERVICE_VSOCK_PORT))
    return await asyncio.open_connection(sock=sock)


#: At most this many Mac ports per run.
MAX_MAC_PORTS = 8

SIOCGIFFLAGS = 0x8913
SIOCSIFFLAGS = 0x8914
IFF_UP = 0x1
_IFREQ = "16sH14x"


def _loopback_up() -> None:
    import fcntl  # Linux only (the guest)

    with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as sock:
        current = fcntl.ioctl(sock, SIOCGIFFLAGS, struct.pack(_IFREQ, b"lo", 0))
        flags = struct.unpack(_IFREQ, current)[1]
        fcntl.ioctl(sock, SIOCSIFFLAGS, struct.pack(_IFREQ, b"lo", flags | IFF_UP))


def _new_netns() -> int:
    """A fresh network namespace holding only `lo`, brought up; returns a descriptor for it.
    Runs on a thread of its own that ends right after, so agentd's other threads never
    change namespace."""
    os.unshare(os.CLONE_NEWNET)
    _loopback_up()
    return os.open("/proc/thread-self/ns/net", os.O_RDONLY | os.O_CLOEXEC)


def _listen_in(netns: int | None, port: int) -> socket.socket:
    """A listening socket on 127.0.0.1:`port` inside `netns` (a socket keeps the namespace
    it was made in). Also on a thread of its own."""
    if netns is not None:
        os.setns(netns, os.CLONE_NEWNET)
    sock = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
    try:
        sock.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
        sock.bind(("127.0.0.1", port))
        sock.listen(64)
        sock.setblocking(False)
    except BaseException:
        sock.close()
        raise
    return sock


async def _on_fresh_thread(fn: Callable[..., Any], *args: Any,
                           discard: Callable[[Any], None]) -> Any:
    """`fn(*args)` on a new thread that exits afterwards (namespace changes die with it).
    A result nobody waits for any more (cancelled) is discarded, never leaked."""
    loop = asyncio.get_running_loop()
    done: asyncio.Future[Any] = loop.create_future()

    def settle(result: Any, error: BaseException | None) -> None:
        if done.cancelled():
            if error is None:
                discard(result)
        elif error is not None:
            done.set_exception(error)
        else:
            done.set_result(result)

    def body() -> None:
        try:
            result = fn(*args)
        except BaseException as exc:  # noqa: BLE001 - handed to the waiting coroutine
            loop.call_soon_threadsafe(settle, None, exc)
        else:
            loop.call_soon_threadsafe(settle, result, None)

    threading.Thread(target=body, name="agentd-netns", daemon=True).start()
    return await done


class RunNetwork:
    """A run's own network namespace: only loopback, up. The run's proxy port and its Mac
    ports listen inside it, so no other run can reach them; the namespace goes away when
    the run's processes, these listeners and this descriptor are gone."""

    def __init__(self, fd: int | None) -> None:
        self.fd = fd

    @classmethod
    async def create(cls) -> RunNetwork:
        return cls(await _on_fresh_thread(_new_netns, discard=os.close))

    async def listen(self, port: int) -> socket.socket:
        return await _on_fresh_thread(_listen_in, self.fd, port, discard=lambda s: s.close())

    async def serve(self, port: int, handler: Callable[..., Any]) -> asyncio.base_events.Server:
        return await asyncio.start_server(handler, sock=await self.listen(port))

    def close(self) -> None:
        if self.fd is not None:
            with contextlib.suppress(OSError):
                os.close(self.fd)
            self.fd = None


class SharedNetwork(RunNetwork):
    """The current namespace (tests and hosts without namespaces)."""

    @classmethod
    async def create(cls) -> RunNetwork:
        return cls(None)

    async def listen(self, port: int) -> socket.socket:
        return _listen_in(None, port)


class MacPorts:
    """The Mac ports one run opened (`mac port N`, allowed by the host): a listener on the
    run's own 127.0.0.1:N (in its network namespace, so only this run reaches it) whose
    connections are tunnelled to the host (vsock 9200) with agentd's stamp; the host
    connects them to the Mac's 127.0.0.1:N only while the run lasts."""

    def __init__(self, run_id: str, secret: bytes, open_service: Callable[[], Any],
                 network: RunNetwork | None = None) -> None:
        self.run_id = run_id
        self._secret = secret
        self._network = network or SharedNetwork(None)
        self._open_service = open_service
        self._servers: dict[int, asyncio.base_events.Server] = {}
        self._closed = False

    @property
    def ports(self) -> list[int]:
        return sorted(self._servers)

    async def open(self, port: int) -> str | None:
        """Listens on the guest's 127.0.0.1:`port`; the error text if it can't."""
        if self._closed:  # the host answered after the run ended: nothing opens
            return "mac: the command this call belongs to has ended"
        if port in self._servers:
            return None
        if len(self._servers) >= MAX_MAC_PORTS:
            return f"mac: a command can open at most {MAX_MAC_PORTS} Mac ports"

        async def accept(reader: asyncio.StreamReader, writer: asyncio.StreamWriter) -> None:
            await service_tunnel(self.run_id, port, reader, writer, self._open_service,
                                 self._secret)

        try:
            server = await self._network.serve(port, accept)
        except OSError:
            return f"mac: port {port} is already in use in the agent's environment"
        if self._closed:  # the run ended while the listener was being made
            server.close()
            return "mac: the command this call belongs to has ended"
        self._servers[port] = server
        return None

    def close(self) -> None:
        self._closed = True
        for server in self._servers.values():
            server.close()
        self._servers.clear()


async def service_tunnel(run_id: str, port: int, client_reader: asyncio.StreamReader,
                         client_writer: asyncio.StreamWriter, open_service: Any,
                         secret: bytes) -> None:
    """One connection to an opened Mac port: a vsock stream to the host whose first frame
    names the run and the port, signed with the boot secret (a lane dialing the port itself
    can't sign), then bytes both ways until either side ends."""
    try:
        host_reader, host_writer = await open_service()
        host_writer.write(proto.encode({"type": "svc", "run_id": run_id, "port": port,
                                        "mac": proto.service_stamp(secret, run_id, port)}))
        await host_writer.drain()
    except OSError:
        client_writer.close()
        return
    await asyncio.gather(_pipe(client_reader, host_writer), _pipe(host_reader, client_writer))


async def bridge_call(run_id: str, secret: bytes, reader: asyncio.StreamReader,
                      writer: asyncio.StreamWriter, open_host: Any,
                      forward: Callable[[int], Awaitable[str | None]] | None = None) -> None:
    """One `mac` call: read the request, stamp it with the run (signed), forward it to the
    host and pipe the host's answer back. A malformed request gets a refusal frame."""
    frames = proto.FrameReader(max_frame=MAX_BRIDGE_STDIN * 2)
    try:
        request: dict[str, Any] | None = None
        while request is None:
            data = await asyncio.wait_for(reader.read(65536), 10)
            if not data:
                return
            got = frames.feed(data)
            request = got[0] if got else None
        argv, ticket = request.get("argv"), request.get("ticket")
        stdin = request.get("stdin", "")
        if not isinstance(argv, list) or not argv or len(argv) > 256 \
                or not all(isinstance(w, str) and len(w) <= 4096 for w in argv) \
                or not isinstance(ticket, dict) or not isinstance(stdin, str):
            writer.write(proto.encode({"type": "exit", "code": 126,
                                       "error": "mac: malformed request"}))
            await writer.drain()
            return
        digest = proto.argv_digest(argv)
        cwd = request.get("cwd")
        stamped = {"type": "mac", "run_id": run_id, "argv": argv, "ticket": ticket,
                   "stdin": stdin,
                   **({"cwd": cwd} if isinstance(cwd, str) and cwd.startswith("/")
                      and len(cwd) <= 4096 else {}),
                   "mac": proto.bridge_stamp(secret, run_id, digest, str(ticket.get("ticket_id", "")))}
        host_reader, host_writer = await open_host()
        host_writer.write(proto.encode(stamped))
        await host_writer.drain()
        await _relay_reply(host_reader, writer, forward)
        host_writer.close()
    except (OSError, TimeoutError, proto.ProtocolError):
        with contextlib.suppress(Exception):
            writer.write(proto.encode({"type": "exit", "code": 127,
                                       "error": "mac: the bridge to the Mac is unavailable"}))
            await writer.drain()
    finally:
        with contextlib.suppress(Exception):
            writer.close()


async def _relay_reply(host_reader: asyncio.StreamReader, writer: asyncio.StreamWriter,
                       forward: Callable[[int], Awaitable[str | None]] | None) -> None:
    """The host's answer, frame by frame, to the `mac` command. A `forward` frame is for
    agentd (only the host sends one, on the connection agentd opened): it opens the run's
    guest port before the host's exit code reaches the caller, or ends the call with why."""
    frames = proto.FrameReader()
    while data := await host_reader.read(65536):
        for message in frames.feed(data):
            if message["type"] == "forward":
                port = message.get("port")
                if forward is None or not proto.is_int(port) or not 1 <= port <= 65535:
                    error: str | None = "mac: this command can't open Mac ports"
                else:
                    error = await forward(port)
                if error is not None:
                    writer.write(proto.encode({"type": "exit", "code": 1, "error": error}))
                    await writer.drain()
                    return
                continue
            writer.write(proto.encode(message))
            await writer.drain()


async def _pipe(reader: asyncio.StreamReader, writer: asyncio.StreamWriter) -> None:
    try:
        while data := await reader.read(65536):
            writer.write(data)
            await writer.drain()
    except (ConnectionError, OSError):
        pass
    finally:
        with contextlib.suppress(Exception):
            writer.close()


async def tunnel(lane: int, client_reader: asyncio.StreamReader,
                 client_writer: asyncio.StreamWriter, *, open_host: Any = None) -> None:
    """One lane proxy connection: a vsock stream to the host (port 9000) whose first frame
    names the lane (routing only; the host's proxy authenticates the run by its token),
    then bytes both ways until either side ends."""
    try:
        if open_host is None:
            sock = socket.socket(socket.AF_VSOCK, socket.SOCK_STREAM)
            sock.setblocking(False)
            await asyncio.get_running_loop().sock_connect(
                sock, (socket.VMADDR_CID_HOST, proto.EGRESS_VSOCK_PORT))
            host_reader, host_writer = await asyncio.open_connection(sock=sock)
        else:
            host_reader, host_writer = await open_host()
        host_writer.write(proto.encode({"type": "tunnel", "lane": lane}))
        await host_writer.drain()
    except OSError:
        client_writer.close()
        return
    await asyncio.gather(_pipe(client_reader, host_writer), _pipe(host_reader, client_writer))


async def serve_vsock(server: AgentServer, lanes: int) -> None:
    servers = []
    for lane in range(lanes):
        sock = socket.socket(socket.AF_VSOCK, socket.SOCK_STREAM)
        sock.bind((socket.VMADDR_CID_ANY, proto.LANE_PORT_BASE + lane))
        sock.listen(8)

        async def accept(reader: asyncio.StreamReader, writer: asyncio.StreamWriter,
                         lane: int = lane) -> None:
            peer = writer.get_extra_info("peername")
            if not peer or peer[0] != socket.VMADDR_CID_HOST:  # only the host, never a lane
                writer.close()
                return
            await server.serve(reader, writer, lane)

        servers.append(await asyncio.start_server(accept, sock=sock))
    # Each run's proxy port is made inside its own network namespace (see RunNetwork).
    print(f"agentd: ready on {lanes} lanes", file=sys.stderr, flush=True)
    await asyncio.gather(*(s.serve_forever() for s in servers))


def main() -> None:
    os.umask(0o022)  # agent-init ran with 077 for the secret; lanes must traverse what we create
    with open(CONFIG_PATH, encoding="utf-8") as handle:
        cfg = parse_config(handle.read())
    if os.path.exists(PREPARED_PATH):
        cgroup_root = CGROUP_ROOT if os.path.isdir(CGROUP_ROOT) else None
    else:
        cgroup_root = prepare_guest(cfg)
        _write(PREPARED_PATH, "1\n")
    with open(SECRET_PATH, encoding="ascii") as handle:
        secret = bytes.fromhex(handle.read().strip())
    reaper = ChildReaper()
    workspaces = f"{SHARES_DIR}/{cfg.workspaces_tag}" if cfg.workspaces_tag else None
    spawner = LinuxSpawner(lane_uid=cfg.lane_uid, reaper=reaper, cgroup_root=cgroup_root,
                           mounts=cfg.mounts, workspaces=workspaces)
    server = AgentServer(secret, spawner)

    async def run() -> None:
        reaper.install(asyncio.get_running_loop())
        await serve_vsock(server, cfg.lanes)

    asyncio.run(run())


if __name__ == "__main__":
    # PID 1 must never exit (the kernel would panic): after a crash, start over cleanly.
    try:
        main()
    except BaseException:  # noqa: BLE001
        traceback.print_exc()
        time.sleep(1)
    os.execv(sys.executable, [sys.executable, *PYTHON_FLAGS, os.path.realpath(__file__)])
