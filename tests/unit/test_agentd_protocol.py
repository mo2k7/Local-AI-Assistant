"""agentd wire protocol (runtime/AgentVM/guest/agentd_protocol.py): frames, auth MACs, run
validation, and the fixtures the Swift host codec is checked against byte for byte."""

from __future__ import annotations

import hashlib
import hmac
import json
import struct
import sys
from pathlib import Path

import pytest

GUEST = Path(__file__).resolve().parents[2] / "runtime" / "AgentVM" / "guest"
sys.path.insert(0, str(GUEST))

import agentd_protocol as proto  # noqa: E402

SAMPLES = [
    {"type": "hello", "lane": 2, "client_nonce": "00" * 16},
    {"type": "challenge", "server_nonce": "ab" * 16},
    {"type": "auth", "mac": "cd" * 32},
    {"type": "ready", "lane": 2, "mac": "ef" * 32},
    {"type": "run", "run_id": "r-1", "command": "echo hi", "cwd": "/tmp", "env": {"A": "1"},
     "user": "lane", "timeout_s": 2.5, "tickets": [{"t": "x"}],
     "cgroup": {"memory_max": 1 << 30, "cpu_weight": None}},
    {"type": "signal", "run_id": "r-1", "sig": "INT"},
    {"type": "out", "run_id": "r-1", "stream": "o", "data": "aGk="},
    {"type": "exit", "run_id": "r-1", "code": 0, "signal": None, "timed_out": False},
    {"type": "error", "code": "busy", "message": "a command is already running in this lane"},
]


def test_round_trip_every_message_type() -> None:
    reader = proto.FrameReader()
    stream = b"".join(proto.encode(m) for m in SAMPLES)
    assert reader.feed(stream) == SAMPLES


def test_frame_size_limit() -> None:
    with pytest.raises(proto.FrameTooLarge):
        proto.FrameReader().feed(struct.pack(">I", proto.MAX_FRAME + 1))
    with pytest.raises(proto.FrameTooLarge):
        proto.encode({"type": "out", "data": "x" * (proto.MAX_FRAME + 1)})


def test_truncated_frame_waits() -> None:
    frame = proto.encode(SAMPLES[0])
    reader = proto.FrameReader()
    assert reader.feed(frame[:3]) == []
    assert reader.feed(frame[3:10]) == []
    assert reader.feed(frame[10:]) == [SAMPLES[0]]


def test_auth_mac_matches_spec() -> None:
    secret, server, client = bytes(range(32)), bytes([1] * 16), bytes([2] * 16)
    expected = hmac.new(secret, b"agentd-v1|" + server + client + (3).to_bytes(4, "big"),
                        hashlib.sha256).hexdigest()
    assert proto.auth_mac(secret, server, client, 3) == expected
    proof = hmac.new(secret, b"agentd-v1-server|" + client + server + (3).to_bytes(4, "big"),
                     hashlib.sha256).hexdigest()
    assert proto.server_proof(secret, server, client, 3) == proof
    assert proof != expected


@pytest.mark.parametrize("body", [b"not json", b"[1,2]", b'{"lane":1}', b'{"type":5}',
                                  b'{"type":"x","n":NaN}'])
def test_malformed_frames_are_protocol_errors(body: bytes) -> None:
    with pytest.raises(proto.ProtocolError):
        proto.FrameReader().feed(struct.pack(">I", len(body)) + body)


def test_integral_floats_encode_like_swift() -> None:
    # Swift's JSONSerialization writes 30.0 as 30; the codecs must agree byte for byte.
    assert proto.encode({"type": "x", "t": 30.0}) == proto.encode({"type": "x", "t": 30})


def _run(**over: object) -> dict:
    msg: dict = {"type": "run", "run_id": "r1", "command": "ls", "cwd": "/w", "env": {},
                 "user": "lane", "timeout_s": 5, "tickets": [], "cgroup": {}}
    msg.update(over)
    return msg


def test_parse_run_accepts_a_valid_request() -> None:
    run = proto.parse_run(_run(env={"LANG": "C"}, tickets=[{"k": 1}],
                               cgroup={"memory_max": 4096, "cpu_weight": 50}))
    assert (run.run_id, run.command, run.cwd, run.user) == ("r1", "ls", "/w", "lane")
    assert run.env == {"LANG": "C"} and run.tickets == ({"k": 1},)
    assert (run.memory_max, run.cpu_weight) == (4096, 50)


@pytest.mark.parametrize("field,value", [
    ("run_id", ""), ("run_id", "a b"), ("run_id", "x" * 200),
    ("command", ""), ("command", "a\x00b"), ("cwd", "relative"), ("cwd", "/a\x00"),
    ("user", "root"), ("timeout_s", 0), ("timeout_s", -1), ("timeout_s", 10**9),
    ("timeout_s", True), ("env", {"1BAD": "x"}), ("env", {"OK": "a\x00"}), ("env", ["A"]),
    ("tickets", "x"), ("tickets", [1]), ("cgroup", {"memory_max": -1}),
    ("cgroup", {"cpu_weight": 0}), ("cgroup", {"cpu_weight": 10001}),
    ("binds", "x"), ("binds", [{"source": "../x", "path": "/w"}]),
    ("binds", [{"source": "/abs", "path": "/w"}]), ("binds", [{"source": "a", "path": "rel"}]),
    ("binds", [{"source": "a", "path": "/w"}, {"source": "b", "path": "/w"}]),
    ("visible", "/Users/o/p"), ("visible", ["relative"]), ("visible", ["/a", "/a"]),
    ("visible", ["/a\x00"]), ("visible", [1]), ("visible", [f"/f{i}" for i in range(65)]),
])
def test_parse_run_refuses_bad_fields(field: str, value: object) -> None:
    with pytest.raises(proto.ProtocolError):
        proto.parse_run(_run(**{field: value}))


def test_frames_match_shared_fixtures() -> None:
    fixtures = json.loads((GUEST / "fixtures" / "frames.json").read_text(encoding="utf-8"))
    assert fixtures["frames"], "fixture file has frames"
    for case in fixtures["frames"]:
        assert proto.encode(case["message"]).hex() == case["frame_hex"], case["message"]
        assert proto.FrameReader().feed(bytes.fromhex(case["frame_hex"])) == [case["message"]]
    for vector in fixtures["auth"]:
        args = (bytes.fromhex(vector["secret"]), bytes.fromhex(vector["server_nonce"]),
                bytes.fromhex(vector["client_nonce"]), vector["lane"])
        assert proto.auth_mac(*args) == vector["mac"]
        assert proto.server_proof(*args) == vector["proof"]
    for vector in fixtures["bridge"]:
        assert proto.argv_digest(vector["argv"]) == vector["digest"]
        assert proto.bridge_stamp(bytes.fromhex(vector["secret"]), vector["run_id"],
                                  vector["digest"], vector["ticket_id"]) == vector["stamp"]
    assert len(fixtures["service"]) == 2
    for vector in fixtures["service"]:
        assert proto.service_stamp(bytes.fromhex(vector["secret"]), vector["run_id"],
                                   vector["port"]) == vector["stamp"]


def test_parse_run_accepts_binds() -> None:
    run = proto.parse_run(_run(binds=[{"source": "task-1/0", "path": "/Users/o/p"}]))
    assert run.binds == (proto.Bind("task-1/0", "/Users/o/p"),)


def test_parse_run_carries_the_runs_visible_folders() -> None:
    # Workspaces with several folders, slice C: absent = every configured folder.
    assert proto.parse_run(_run()).visible is None
    assert proto.parse_run(_run(visible=[])).visible == ()
    assert proto.parse_run(_run(visible=["/Users/o/a", "/Users/o/b"])).visible == (
        "/Users/o/a", "/Users/o/b")
