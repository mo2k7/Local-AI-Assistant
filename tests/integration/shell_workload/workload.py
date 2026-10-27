"""Drivers for the shell workload suite: the real backend server and the Swift harness.

* :class:`Backend` runs ``agent_host.main.run_server`` (the real composition root: the
  real ``IPCServer`` over WebSocket, orchestrator, approval port, ``shell`` plugin,
  classifier, allow store and audit log) on its own thread and event loop. Only the model
  is scripted (:class:`ScriptedModel`).
* :class:`HarnessApp` drives the headless Swift harness (``harness/``): the real
  ``ShellIPCHandler`` → ``ShellSession`` engine under ``sandbox-exec``, connected to that
  server like the app. The scripted owner (:class:`Owner`) answers approval cards from it
  with ``tool.confirm``, as the app's card does.
"""

from __future__ import annotations

import asyncio
import json
import os
import signal
import socket
import statistics
import subprocess
import threading
import time
import uuid
from collections.abc import Callable
from contextlib import ExitStack
from dataclasses import dataclass, field
from pathlib import Path
from types import SimpleNamespace
from typing import Any

from agent_host.contracts.types.ipc_messages import PROTOCOL_VERSION

Reply = dict[str, Any]
ScriptItem = Reply | Callable[[dict[str, Any] | None], Reply]


def call(**args: Any) -> Reply:
    """A scripted model turn that calls the shell tool."""
    return {"function_call": {"name": "shell", "args": args}}


# --------------------------------------------------------------------------- model


@dataclass
class ToolCallRecord:
    args: dict[str, Any]
    t_call: float  # when the model's function call left the model (perf_counter)
    tool_name: str = "shell"
    t_response: float | None = None  # when its function response reached the model
    response: dict[str, Any] | None = None

    @property
    def round_trip_ms(self) -> float:
        assert self.t_response is not None
        return (self.t_response - self.t_call) * 1000.0


class ScriptedModel:
    """Stands in for GeminiClient: each turn pops the next scripted reply. A script item
    may be a callable receiving the previous shell response (e.g. to read a job id)."""

    lock = threading.Lock()
    script: list[ScriptItem] = []
    records: list[ToolCallRecord] = []
    _open: list[ToolCallRecord] = []

    def __init__(self, **kwargs: object) -> None:
        self.model_name = kwargs.get("model_name") or "gemini-test"
        self._client = SimpleNamespace(models=SimpleNamespace(
            embed_content=lambda **_k: SimpleNamespace(
                embeddings=[SimpleNamespace(values=[0.1] * 8)])))

    @classmethod
    def load(cls, items: list[ScriptItem]) -> None:
        with cls.lock:
            cls.script = list(items)
            cls._open = []

    def resolve_text_model(self, requested_model: str | None = None) -> str:
        return requested_model or self.model_name

    def resolve_image_model(self, requested_model: str | None = None) -> str:
        return requested_model or self.model_name

    @staticmethod
    def _supports_native_deep_think(model_name: str) -> bool:
        return False

    def _next(self) -> Reply:
        cls = type(self)
        with cls.lock:
            item = cls.script.pop(0) if cls.script else {"text": "Done."}
            last = cls.records[-1].response if cls.records else None
        reply = item(last) if callable(item) else item
        if "function_call" in reply:
            record = ToolCallRecord(args=dict(reply["function_call"]["args"]),
                                    t_call=time.perf_counter(), tool_name=reply["function_call"]["name"])
            with cls.lock:
                cls.records.append(record)
                cls._open.append(record)
        return reply

    def send_prompt_with_tools(self, **_kwargs: object) -> Reply:
        return self._next()

    def send_continuation(self, **kwargs: object) -> Reply:
        now = time.perf_counter()
        contents = list(kwargs.get("contents") or [])  # type: ignore[call-overload]
        fresh = []
        for part in (contents[-1].parts or []) if contents else []:
            fr = getattr(part, "function_response", None)
            if fr is not None:
                fresh.append((fr.name, dict(fr.response or {})))
        cls = type(self)
        with cls.lock:
            for name, response in fresh:
                index = next((i for i, record in enumerate(cls._open) if record.tool_name == name), None)
                if index is not None:
                    record = cls._open.pop(index)
                    record.response, record.t_response = response, now
        return self._next()


# --------------------------------------------------------------------------- backend


class _NoSignalLoop(asyncio.SelectorEventLoop):
    """run_server installs SIGTERM/SIGINT handlers, which only the main thread may do.
    The backend runs on a worker thread here; pytest owns the signals."""

    def add_signal_handler(self, sig: int, callback: Any, *args: Any) -> None:
        return None


def free_port() -> int:
    with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as sock:
        sock.bind(("127.0.0.1", 0))
        return int(sock.getsockname()[1])


class Backend:
    """``main.run_server`` on a background thread (started/stopped by the fixture)."""

    def __init__(self, run_server: Callable[..., Any], config: Any, port: int,
                 server_holder: Any) -> None:
        self._run_server = run_server
        self.config = config
        self.port = port
        self._holder = server_holder
        self.loop: asyncio.AbstractEventLoop | None = None
        self.exit_code: int | None = None
        self.error: BaseException | None = None
        self._thread = threading.Thread(target=self._main, name="shell-workload-backend",
                                        daemon=True)

    def _main(self) -> None:
        loop = _NoSignalLoop()
        self.loop = loop
        asyncio.set_event_loop(loop)
        try:
            self.exit_code = loop.run_until_complete(
                self._run_server(config=self.config, host="127.0.0.1", port=self.port,
                                 verbose=False))
        except BaseException as exc:  # surfaced by start()/stop()
            self.error = exc
        finally:
            loop.run_until_complete(loop.shutdown_asyncgens())
            loop.close()

    @property
    def server(self) -> Any:
        return self._holder.latest

    def start(self, timeout: float = 30.0) -> None:
        self._thread.start()
        deadline = time.monotonic() + timeout
        while time.monotonic() < deadline:
            if self.error is not None or self.exit_code is not None:
                raise RuntimeError(f"backend exited early: {self.exit_code} {self.error!r}")
            server = self.server
            if server is not None and server.is_running and "shell.done" in server._handlers:
                return
            time.sleep(0.02)
        raise TimeoutError("backend did not start")

    def call(self, coro: Any, timeout: float = 10.0) -> Any:
        assert self.loop is not None
        return asyncio.run_coroutine_threadsafe(coro, self.loop).result(timeout)

    def stop(self) -> None:
        server = self.server
        if server is not None and self.loop is not None and not self.loop.is_closed():
            try:
                self.call(server.stop(), timeout=10.0)
            except Exception:
                pass
        self._thread.join(timeout=20.0)

    def restart(self) -> None:
        """Stop the real server, then rebuild its composition on the same persisted state."""
        self.stop()
        assert not self._thread.is_alive(), "old backend did not stop"
        assert self.error is None, f"old backend failed: {self.error!r}"
        assert self.exit_code == 0, f"old backend exited with {self.exit_code}"
        self.loop = None
        self.exit_code = None
        self._holder.latest = None
        self._thread = threading.Thread(target=self._main, name="shell-workload-backend",
                                        daemon=True)
        self.start()

    # Internals the assertions read (never mutated by the suite).
    @property
    def orchestrator(self) -> Any:
        return self.server._handlers["prompt"].__self__._orchestrator

    @property
    def shell_plugin(self) -> Any:
        return self.orchestrator._async_plugins["shell"]

    def audit_events(self, event: str | None = "shell") -> list[dict[str, Any]]:
        # Read through the actual live logger, with its fixture key and lock;
        # encrypted envelopes are not event objects. Never open a second writer
        # just to inspect evidence (its startup maintenance could rotate it).
        audit = self.orchestrator._audit_logger
        assert audit.verify_integrity_chain() == (True, "ok")
        return audit.read_events(event_type=event)


# --------------------------------------------------------------------------- app


class Owner:
    """Answers approval cards in order: each answer is ``(decision, owner_authenticated)``.
    A card with no scripted answer is denied (and recorded) so nothing waits 60 s."""

    def __init__(self) -> None:
        self.lock = threading.Lock()
        self.answers: list[tuple[str, bool]] = []
        self.cards: list[dict[str, Any]] = []
        self.unexpected: list[dict[str, Any]] = []

    def script(self, answers: list[tuple[str, bool]]) -> None:
        with self.lock:
            self.answers = list(answers)
            self.cards = []
            self.unexpected = []

    def next_answer(self, card: dict[str, Any]) -> tuple[str, bool]:
        with self.lock:
            self.cards.append(card)
            if self.answers:
                return self.answers.pop(0)
            self.unexpected.append(card)
            return ("deny", False)


@dataclass
class Turn:
    """One prompt: the shell responses the model got, the cards, the runs sent."""

    request_id: str
    records: list[ToolCallRecord]
    cards: list[dict[str, Any]]
    runs: list[dict[str, Any]]
    dones: list[dict[str, Any]]
    messages: list[dict[str, Any]]
    wall_s: float
    unexpected_cards: list[dict[str, Any]] = field(default_factory=list)

    @property
    def responses(self) -> list[dict[str, Any]]:
        return [r.response or {} for r in self.records]

    @property
    def response(self) -> dict[str, Any]:
        assert self.records, "the model made no shell call"
        return self.records[-1].response or {}


class HarnessApp:
    """The Swift harness process: one app connection to the backend."""

    def __init__(self, binary: Path, *, port: int, token: str, env: dict[str, str],
                 owner: Owner, log_path: Path) -> None:
        native_home = env.get("HOME")
        if not native_home or not Path(native_home).is_absolute():
            raise ValueError("The shell workload harness requires an explicit absolute HOME")
        # Foundation does not use HOME alone for its native directories/preferences.
        native_env = dict(env, CFFIXED_USER_HOME=native_home, __CFPREFERENCES_AVOID_DAEMON="1")
        self.owner = owner
        self.events: list[dict[str, Any]] = []
        self.cond = threading.Condition()
        self._write_lock = threading.Lock()
        self._stderr = open(log_path, "wb")  # noqa: SIM115 - closed in close()
        try:
            self.proc = subprocess.Popen(
                [str(binary), "--url", f"ws://127.0.0.1:{port}", "--token", token,
                 "--protocol", PROTOCOL_VERSION],
                stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=self._stderr, env=native_env,
                start_new_session=True,
            )
        except BaseException:
            self._stderr.close()
            raise
        self._reader = threading.Thread(target=self._read, name="harness-reader", daemon=True)
        self._reader.start()

    # -- plumbing

    def _read(self) -> None:
        assert self.proc.stdout is not None
        for raw in self.proc.stdout:
            try:
                event = json.loads(raw)
            except ValueError:
                continue
            if not isinstance(event, dict):
                continue
            self._on_event(event)
            with self.cond:
                self.events.append(event)
                self.cond.notify_all()
        with self.cond:
            self.events.append({"ev": "exited"})
            self.cond.notify_all()

    def _on_event(self, event: dict[str, Any]) -> None:
        msg = event.get("msg") if event.get("ev") == "msg" else None
        if not isinstance(msg, dict) or msg.get("type") != "tool_call":
            return
        tool = msg.get("tool") or {}
        args = tool.get("arguments") or {}
        approval_id = str(args.get("approval_id", ""))
        if tool.get("status") == "pending" and approval_id.startswith("approval-"):
            decision, authed = self.owner.next_answer(dict(args, _tool=tool.get("name")))
            self.request("tool.confirm", {
                "request_id": approval_id, "approved": decision != "deny",
                "decision": decision, "owner_authenticated": authed,
                "correlation_id": str(uuid.uuid4())}, wait=False)

    def op(self, payload: dict[str, Any]) -> None:
        assert self.proc.stdin is not None
        data = (json.dumps(payload) + "\n").encode()
        with self._write_lock:
            self.proc.stdin.write(data)
            self.proc.stdin.flush()

    def mark(self) -> int:
        with self.cond:
            return len(self.events)

    def wait(self, predicate: Callable[[dict[str, Any]], bool], *, since: int = 0,
             timeout: float = 30.0, what: str = "event") -> dict[str, Any]:
        deadline = time.monotonic() + timeout
        with self.cond:
            index = since
            while True:
                while index < len(self.events):
                    event = self.events[index]
                    index += 1
                    if predicate(event):
                        return event
                remaining = deadline - time.monotonic()
                if remaining <= 0:
                    raise TimeoutError(f"timed out waiting for {what}")
                self.cond.wait(remaining)

    def since(self, index: int) -> list[dict[str, Any]]:
        with self.cond:
            return list(self.events[index:])

    def messages(self, since: int = 0) -> list[dict[str, Any]]:
        return [e["msg"] for e in self.since(since) if e.get("ev") == "msg"]

    def request(self, method: str, params: dict[str, Any], *, wait: bool = True,
                timeout: float = 15.0, request_id: str | None = None) -> dict[str, Any] | None:
        rid = request_id or f"t-{uuid.uuid4()}"
        start = self.mark()
        self.op({"op": "send", "raw": json.dumps(
            {"jsonrpc": "2.0", "id": rid, "method": method, "params": params})})
        if not wait:
            return None
        event = self.wait(lambda e: e.get("ev") == "msg" and e["msg"].get("id") == rid
                          and e["msg"].get("type") in ("result", "error"),
                          since=start, timeout=timeout, what=f"reply to {method}")
        return event["msg"]

    def result(self, method: str, params: dict[str, Any]) -> Any:
        reply = self.request(method, params)
        assert reply is not None and reply["type"] == "result", reply
        content = reply["result"]["content"]
        try:
            return json.loads(content)
        except (TypeError, ValueError):
            return content

    # -- app lifecycle

    def wait_ready(self, since: int = 0, timeout: float = 15.0) -> None:
        self.wait(lambda e: e.get("ev") in ("ready", "auth_failed", "exited"), since=since,
                  timeout=timeout, what="harness ready")
        last = [e for e in self.since(since) if e.get("ev") in ("ready", "auth_failed", "exited")]
        assert last and last[-1]["ev"] == "ready", last

    def register(self, capabilities: list[str]) -> None:
        self.result("device.register", {
            "device_id": "workload-mac", "platform": "macOS", "device_name": "Workload Mac",
            "app_version": "1.0", "capabilities": capabilities, "supported_tools": []})

    def reconnect(self, capabilities: list[str]) -> None:
        start = self.mark()
        self.op({"op": "connect"})
        self.wait_ready(since=start)
        self.register(capabilities)

    def disconnect(self) -> None:
        start = self.mark()
        self.op({"op": "disconnect"})
        self.wait(lambda e: e.get("ev") == "disconnected", since=start, what="disconnect")

    def status(self) -> dict[str, Any]:
        tag = str(uuid.uuid4())
        start = self.mark()
        self.op({"op": "status", "tag": tag})
        return self.wait(lambda e: e.get("ev") == "status" and e.get("tag") == tag,
                         since=start, what="status")

    def wait_idle(self, timeout: float = 20.0) -> dict[str, Any]:
        deadline = time.monotonic() + timeout
        while True:
            status = self.status()
            if status["idle"]:
                return status
            if time.monotonic() > deadline:
                raise TimeoutError(f"harness not idle: {status}")
            time.sleep(0.05)

    def cpu_seconds(self) -> float:
        """CPU time the harness app (the shell engine: PTY, caps, redaction) has used so far."""
        out = subprocess.run(["ps", "-o", "time=", "-p", str(self.proc.pid)],
                             capture_output=True, text=True, check=True).stdout.strip()
        seconds = 0.0
        for part in out.split(":"):        # [[hh:]mm:]ss.ss
            seconds = seconds * 60 + float(part)
        return seconds

    def drawer(self, run_id: str) -> dict[str, Any]:
        tag = str(uuid.uuid4())
        start = self.mark()
        self.op({"op": "drawer", "run_id": run_id, "tag": tag})
        return self.wait(lambda e: e.get("ev") == "drawer" and e.get("tag") == tag,
                         since=start, what="drawer")

    def new_chat(self) -> str:
        created = self.result("session.create", {"memory_mode": "off"})
        return str(created["session_id"])

    def delete_chat(self, session_id: str) -> None:
        self.result("session.delete", {"session_id": session_id})

    def turn(self, session_id: str, script: list[ScriptItem], *,
             owner: list[tuple[str, bool]] | None = None, timeout: float = 60.0,
             execution_mode: str | None = None) -> Turn:
        """One prompt in ``session_id``: the model follows ``script``; the owner answers
        cards with ``owner`` in order. Returns when the request completes."""
        ScriptedModel.load(script)
        with ScriptedModel.lock:
            first_record = len(ScriptedModel.records)
        self.owner.script(owner or [])
        rid = f"prompt-{uuid.uuid4()}"
        start = self.mark()
        params: dict[str, Any] = {"prompt": "run it", "session_id": session_id,
                                  "correlation_id": str(uuid.uuid4())}
        if execution_mode:
            params["execution_mode"] = execution_mode
        t0 = time.perf_counter()
        self.request("prompt", params, wait=False, request_id=rid)
        self.wait(lambda e: e.get("ev") == "msg" and e["msg"].get("id") == rid and (
            (e["msg"].get("type") == "status" and e["msg"].get("status") == "complete")
            or e["msg"].get("type") == "error"), since=start, timeout=timeout,
            what=f"prompt {rid} to complete")
        wall = time.perf_counter() - t0
        events = self.since(start)
        msgs = [e["msg"] for e in events if e.get("ev") == "msg"]
        with ScriptedModel.lock:
            records = ScriptedModel.records[first_record:]
        with self.owner.lock:
            cards, unexpected = list(self.owner.cards), list(self.owner.unexpected)
        return Turn(
            request_id=rid, records=records, cards=cards, unexpected_cards=unexpected,
            runs=[m["system"]["payload"] for m in msgs if _shell_event(m, "run")],
            dones=[e["params"] for e in events if e.get("ev") == "done_sent"],
            messages=msgs, wall_s=wall,
        )

    def close(self, timeout: float = 25.0) -> int | None:
        with ExitStack() as resources:
            resources.callback(self._stderr.close)
            for pipe in (self.proc.stdin, self.proc.stdout):
                if pipe is not None:
                    resources.callback(pipe.close)
            if self.proc.poll() is None:
                try:
                    self.op({"op": "quit"})
                except (BrokenPipeError, OSError):
                    pass
                try:
                    self.proc.wait(timeout)
                except subprocess.TimeoutExpired:
                    os.killpg(self.proc.pid, signal.SIGKILL)
                    self.proc.wait(5)
            self._reader.join(timeout=5)
        return self.proc.returncode


def _shell_event(msg: dict[str, Any], action: str) -> bool:
    system = msg.get("system") or {}
    return system.get("domain") == "shell" and system.get("action") == action


def shell_events(msgs: list[dict[str, Any]], action: str) -> list[dict[str, Any]]:
    return [m["system"]["payload"] for m in msgs if _shell_event(m, action)]


# --------------------------------------------------------------------------- processes


def processes_under(*markers: str) -> list[str]:
    """Live processes the suite started and didn't clean up: those whose command line or
    environment names one of ``markers`` (the suite's temp root, every engine process's
    HOME/TMPDIR), or whose working directory is under one. Sandboxed processes hide their
    environment from ``ps``, so the working directory (``lsof``) is what finds them."""
    me = {str(os.getpid())}
    ps = subprocess.run(["/bin/ps", "-axwwE", "-o", "pid=,ppid=,pgid=,stat=,command="],
                        capture_output=True, text=True, check=True).stdout
    lines: dict[str, str] = {}
    for line in ps.splitlines():
        fields = line.split(None, 4)
        if len(fields) == 5:
            lines[fields[0]] = line.strip()
    cwds: dict[str, str] = {}
    lsof = subprocess.run(["/usr/sbin/lsof", "-nP", "-a", "-d", "cwd", "-u", str(os.getuid()),
                           "-Fpn"], capture_output=True, text=True, check=False).stdout
    pid = ""
    for entry in lsof.splitlines():
        if entry.startswith("p"):
            pid = entry[1:]
        elif entry.startswith("n") and pid:
            cwds[pid] = entry[1:]
    found = []
    for pid, line in lines.items():
        command = line.split(None, 4)[4]
        if pid in me or command.startswith(("/bin/ps ", "/usr/sbin/lsof ")):
            continue
        cwd = cwds.get(pid, "")
        if any(m in command or cwd.startswith(m) for m in markers):
            found.append(f"{line} [cwd={cwd}]")
    return found


def percentiles(values: list[float]) -> dict[str, float]:
    ordered = sorted(values)

    def pct(p: float) -> float:
        if not ordered:
            return float("nan")
        k = min(len(ordered) - 1, max(0, round(p / 100 * (len(ordered) - 1))))
        return ordered[k]

    return {"n": len(ordered), "p50": statistics.median(ordered) if ordered else float("nan"),
            "p95": pct(95), "min": ordered[0] if ordered else float("nan"),
            "max": ordered[-1] if ordered else float("nan")}


# --------------------------------------------------------------------------- helpers


def run_one(app: HarnessApp, chat: str, command: str, *, owner: list[tuple[str, bool]] | None = None,
            timeout: float = 60.0, **args: Any) -> Turn:
    """One model turn that runs one shell command."""
    return app.turn(chat, [call(action="run", command=command, **args)], owner=owner,
                    timeout=timeout)


def leaked(texts: list[str], secrets: list[str], *, window: int = 12) -> list[str]:
    """The secrets (or any ``window``-character slice of one) found in ``texts``."""
    found = []
    for secret in secrets:
        slices = {secret[i:i + window] for i in range(0, max(1, len(secret) - window + 1))}
        if any(s and s in text for text in texts for s in slices):
            found.append(secret)
    return found
