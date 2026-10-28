"""agentd wire protocol: length-prefixed JSON frames, the lane authentication MACs and run
request validation.

Standard library only and no Linux-only imports: it runs on the guest's Python 3.12 and in
the host's unit tests. The Swift host mirrors it in AgentVM/AgentdProtocol.swift; both are
checked against fixtures/frames.json byte for byte.

Frame: a 4-byte big-endian length, then that many bytes of UTF-8 JSON (an object with a
string "type"). JSON is written compact with sorted keys and integral floats as integers,
which is exactly what Swift's JSONSerialization writes with .sortedKeys.

Handshake (per lane connection, host = client):
  client -> hello{lane, client_nonce}      agent -> challenge{server_nonce}
  client -> auth{mac}                      agent -> ready{lane, mac}
  mac   = HMAC-SHA256(secret, b"agentd-v1|" + server_nonce + client_nonce + lane(4, BE))
  ready.mac = HMAC-SHA256(secret, b"agentd-v1-server|" + client_nonce + server_nonce + lane)
The second proves the agent knows the secret too, so a lane process that binds a lane's
port after agentd died can't impersonate it and forge results.
"""

from __future__ import annotations

import hashlib
import hmac
import json
import re
import struct
from dataclasses import dataclass, field
from typing import Any

MAX_FRAME = 1 << 20
MAX_OUT_CHUNK = 64 * 1024
NONCE_BYTES = 16
SECRET_BYTES = 32
LANE_PORT_BASE = 10000
PROXY_PORT_BASE = 3128      # a lane's guest-side proxy: 127.0.0.1:3128 + lane
EGRESS_VSOCK_PORT = 9000    # agentd tunnels each proxy connection to the host here
AUTH_DOMAIN = b"agentd-v1|"
SERVER_DOMAIN = b"agentd-v1-server|"

USERS = ("lane", "privileged")
SIGNALS = ("INT", "TERM", "KILL")
MAX_TIMEOUT_S = 24 * 3600
MAX_COMMAND = 256 * 1024
MAX_ENV = 256
MAX_TICKETS = 64
MAX_BINDS = 64
MAX_VISIBLE = 64

_RUN_ID = re.compile(r"[A-Za-z0-9._:-]{1,128}")
_ENV_KEY = re.compile(r"[A-Za-z_][A-Za-z0-9_]{0,127}")
_HEX = re.compile(r"[0-9a-f]+")
_PROXY_USER = re.compile(r"[a-z]{1,16}")
_PROXY_PASSWORD = re.compile(r"[A-Za-z0-9-]{16,128}")


class ProtocolError(Exception):
    """A frame or message that breaks the protocol."""


class FrameTooLarge(ProtocolError):
    """A frame longer than MAX_FRAME (the connection is closed)."""


def _normalize(value: Any) -> Any:
    if isinstance(value, float) and value.is_integer():
        return int(value)
    if isinstance(value, dict):
        return {k: _normalize(v) for k, v in value.items()}
    if isinstance(value, list | tuple):
        return [_normalize(v) for v in value]
    return value


def _reject_constant(name: str) -> Any:
    raise ProtocolError(f"invalid JSON constant {name}")


def encode(msg: dict[str, Any]) -> bytes:
    body = json.dumps(_normalize(msg), separators=(",", ":"), sort_keys=True,
                      ensure_ascii=False, allow_nan=False).encode("utf-8")
    if len(body) > MAX_FRAME:
        raise FrameTooLarge(f"frame of {len(body)} bytes")
    return struct.pack(">I", len(body)) + body


class FrameReader:
    """Accumulates bytes and returns every complete frame; a partial frame waits."""

    def __init__(self, max_frame: int = MAX_FRAME) -> None:
        self._buffer = bytearray()
        self._max = max_frame

    def feed(self, data: bytes) -> list[dict[str, Any]]:
        self._buffer += data
        frames: list[dict[str, Any]] = []
        while len(self._buffer) >= 4:
            (length,) = struct.unpack_from(">I", self._buffer)
            if length > self._max:
                raise FrameTooLarge(f"frame of {length} bytes")
            if len(self._buffer) < 4 + length:
                break
            body = bytes(self._buffer[4:4 + length])
            del self._buffer[:4 + length]
            frames.append(decode_body(body))
        return frames


def decode_body(body: bytes) -> dict[str, Any]:
    try:
        msg = json.loads(body.decode("utf-8"), parse_constant=_reject_constant)
    except (UnicodeDecodeError, ValueError) as exc:
        raise ProtocolError(f"invalid JSON: {exc}") from exc
    if not isinstance(msg, dict) or not isinstance(msg.get("type"), str):
        raise ProtocolError("a frame must be an object with a string type")
    return msg


def _lane_bytes(lane: int) -> bytes:
    return lane.to_bytes(4, "big")


def auth_mac(secret: bytes, server_nonce: bytes, client_nonce: bytes, lane: int) -> str:
    return hmac.new(secret, AUTH_DOMAIN + server_nonce + client_nonce + _lane_bytes(lane),
                    hashlib.sha256).hexdigest()


def server_proof(secret: bytes, server_nonce: bytes, client_nonce: bytes, lane: int) -> str:
    return hmac.new(secret, SERVER_DOMAIN + client_nonce + server_nonce + _lane_bytes(lane),
                    hashlib.sha256).hexdigest()


BRIDGE_VSOCK_PORT = 9100
#: Mac ports a run opened with `mac port N`: agentd tunnels each guest connection here.
SERVICE_VSOCK_PORT = 9200   # agentd forwards each run's `mac` calls to the host here
BRIDGE_DOMAIN = b"agentd-bridge|"


def argv_digest(argv: list[str] | tuple[str, ...]) -> str:
    """Same as core.mac_bridge.argv_digest: length-prefixed UTF-8 words, SHA-256."""
    h = hashlib.sha256()
    for token in argv:
        data = token.encode("utf-8", "surrogatepass")
        h.update(len(data).to_bytes(4, "big"))
        h.update(data)
    return h.hexdigest()


def bridge_stamp(secret: bytes, run_id: str, digest: str, ticket_id: str) -> str:
    """agentd's signature over the run a `mac` call came from (the host checks it)."""
    message = BRIDGE_DOMAIN + "|".join([run_id, digest, ticket_id]).encode("utf-8")
    return hmac.new(secret, message, hashlib.sha256).hexdigest()


SERVICE_DOMAIN = b"agentd-service|"


def service_stamp(secret: bytes, run_id: str, port: int) -> str:
    """agentd's signature over a `mac port` tunnel (the run and the Mac port it may reach)."""
    message = SERVICE_DOMAIN + f"{run_id}|{port}".encode("utf-8")
    return hmac.new(secret, message, hashlib.sha256).hexdigest()


def parse_nonce(value: Any) -> bytes | None:
    if not isinstance(value, str) or len(value) != NONCE_BYTES * 2 or not _HEX.fullmatch(value):
        return None
    return bytes.fromhex(value)


def is_int(value: Any) -> bool:
    return isinstance(value, int) and not isinstance(value, bool)


@dataclass(frozen=True)
class Bind:
    """An edit run's view: the workspace clone `source` (relative to the workspaces share)
    stands in, read-write, for the granted folder mounted at `path`."""

    source: str
    path: str


def is_plain_relative(path: str) -> bool:
    return bool(path) and not path.startswith("/") and "\x00" not in path and len(path) <= 1024 \
        and all(part not in ("", ".", "..") for part in path.split("/"))


@dataclass(frozen=True)
class RunRequest:
    run_id: str
    command: str
    cwd: str
    env: dict[str, str] = field(default_factory=dict)
    user: str = "lane"
    timeout_s: float = 60.0
    tickets: tuple[dict[str, Any], ...] = ()
    memory_max: int | None = None
    cpu_weight: int | None = None
    binds: tuple[Bind, ...] = ()
    proxy: tuple[str, str] | None = None  # (user, password) of the run's egress proxy
    # The granted folders this run sees (a project's own; workspaces with several folders,
    # slice C); None: every configured folder. The others stay empty mount points.
    visible: tuple[str, ...] | None = None


def parse_run(msg: dict[str, Any]) -> RunRequest:
    """A validated run request, else ProtocolError (the connection stays open)."""
    run_id, command, cwd = msg.get("run_id"), msg.get("command"), msg.get("cwd")
    if not isinstance(run_id, str) or not _RUN_ID.fullmatch(run_id):
        raise ProtocolError("run_id must be 1-128 of [A-Za-z0-9._:-]")
    if not isinstance(command, str) or not command or len(command) > MAX_COMMAND \
            or "\x00" in command:
        raise ProtocolError("command must be a non-empty string without NUL")
    if not isinstance(cwd, str) or not cwd.startswith("/") or "\x00" in cwd or len(cwd) > 4096:
        raise ProtocolError("cwd must be an absolute path")
    user = msg.get("user", "lane")
    if user not in USERS:
        raise ProtocolError("user must be lane or privileged")
    timeout = msg.get("timeout_s")
    if isinstance(timeout, bool) or not isinstance(timeout, int | float) \
            or not 0 < timeout <= MAX_TIMEOUT_S:
        raise ProtocolError("timeout_s must be a number in (0, 86400]")
    env = msg.get("env", {})
    if not isinstance(env, dict) or len(env) > MAX_ENV:
        raise ProtocolError("env must be an object")
    for key, value in env.items():
        if not _ENV_KEY.fullmatch(key) or not isinstance(value, str) or "\x00" in value:
            raise ProtocolError(f"invalid env entry {key!r}")
    tickets = msg.get("tickets", [])
    if not isinstance(tickets, list) or len(tickets) > MAX_TICKETS \
            or not all(isinstance(t, dict) for t in tickets):
        raise ProtocolError("tickets must be a list of objects")
    cgroup = msg.get("cgroup", {}) or {}
    if not isinstance(cgroup, dict):
        raise ProtocolError("cgroup must be an object")
    memory_max, cpu_weight = cgroup.get("memory_max"), cgroup.get("cpu_weight")
    if memory_max is not None and (not is_int(memory_max) or memory_max <= 0):
        raise ProtocolError("cgroup.memory_max must be a positive integer")
    if cpu_weight is not None and (not is_int(cpu_weight) or not 1 <= cpu_weight <= 10000):
        raise ProtocolError("cgroup.cpu_weight must be 1-10000")
    binds_raw = msg.get("binds", []) or []
    if not isinstance(binds_raw, list) or len(binds_raw) > MAX_BINDS:
        raise ProtocolError("binds must be a list")
    binds: list[Bind] = []
    for entry in binds_raw:
        source = entry.get("source") if isinstance(entry, dict) else None
        path = entry.get("path") if isinstance(entry, dict) else None
        if not isinstance(source, str) or not is_plain_relative(source):
            raise ProtocolError("a bind source must be a plain relative path")
        if not isinstance(path, str) or not path.startswith("/") or "\x00" in path:
            raise ProtocolError("a bind path must be absolute")
        binds.append(Bind(source, path))
    if len({b.path for b in binds}) != len(binds):
        raise ProtocolError("two binds for one path")
    proxy_raw = msg.get("proxy")
    proxy: tuple[str, str] | None = None
    if proxy_raw is not None:
        if not isinstance(proxy_raw, dict) or not isinstance(proxy_raw.get("user"), str) \
                or not isinstance(proxy_raw.get("password"), str) \
                or not _PROXY_USER.fullmatch(proxy_raw["user"]) \
                or not _PROXY_PASSWORD.fullmatch(proxy_raw["password"]):
            raise ProtocolError("proxy must be {user, password}")
        proxy = (proxy_raw["user"], proxy_raw["password"])
    visible_raw = msg.get("visible")
    visible: tuple[str, ...] | None = None
    if visible_raw is not None:
        if not isinstance(visible_raw, list) or len(visible_raw) > MAX_VISIBLE \
                or not all(isinstance(v, str) and v.startswith("/") and "\x00" not in v
                           and len(v) <= 4096 for v in visible_raw) \
                or len(set(visible_raw)) != len(visible_raw):
            raise ProtocolError("visible must be a list of distinct absolute paths")
        visible = tuple(visible_raw)
    return RunRequest(run_id=run_id, command=command, cwd=cwd, env=dict(env), user=user,
                      timeout_s=float(timeout), tickets=tuple(tickets),
                      memory_max=memory_max, cpu_weight=cpu_weight, binds=tuple(binds),
                      proxy=proxy, visible=visible)
