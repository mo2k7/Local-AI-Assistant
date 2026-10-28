"""Internal reliability primitives for agent host runtime paths."""

from __future__ import annotations

import asyncio
import contextlib
import contextvars
import json
import threading
import time
import uuid
from collections.abc import Awaitable, Iterator
from dataclasses import asdict, dataclass, field
from enum import Enum
from pathlib import Path
from typing import Any, Callable, Mapping, TypeVar

from agent_host.contracts.types.task_context import current_task as current_receipt_task

_T = TypeVar("_T")


class BoundedBlockingWorkers:
    """Bound submitted work for its real lifetime, even after caller cancellation.

    Admission is cancellable; once started, the worker owns its slot until the
    synchronous function returns. No executor queue grows behind timed-out calls.
    """

    def __init__(self, *, capacity: int = 8) -> None:
        if capacity < 1:
            raise ValueError("Worker capacity must be positive")
        self._slots = asyncio.Semaphore(capacity)
        self._running: set[asyncio.Task[Any]] = set()

    async def run(self, func: Callable[..., _T], *args: Any, **kwargs: Any) -> _T:
        await self._slots.acquire()
        try:
            worker = asyncio.create_task(asyncio.to_thread(func, *args, **kwargs))
        except BaseException:
            self._slots.release()
            raise
        self._running.add(worker)

        def completed(task: asyncio.Task[Any]) -> None:
            self._running.discard(task)
            self._slots.release()
            if not task.cancelled():
                task.exception()  # Consume failures after an abandoned caller.

        worker.add_done_callback(completed)
        return await asyncio.shield(worker)


class ReliabilityError(RuntimeError):
    """Base class for internal reliability failures."""


class TransportError(ReliabilityError):
    """Raised when IPC transport delivery fails."""


class RequestLifecycleError(ReliabilityError):
    """Raised when a request lifecycle transition is invalid."""


class ToolValidationFailure(ReliabilityError):
    """Raised when tool arguments fail validation."""


class RequestState(str, Enum):
    ACCEPTED = "accepted"
    RUNNING = "running"
    AWAITING_TOOL = "awaiting_tool"
    STREAMING = "streaming"
    COMPLETED = "completed"
    ERROR = "error"
    CANCELLED = "cancelled"


_TERMINAL_STATES = {
    RequestState.COMPLETED,
    RequestState.ERROR,
    RequestState.CANCELLED,
}

_ALLOWED_TRANSITIONS: dict[RequestState, set[RequestState]] = {
    RequestState.ACCEPTED: {
        RequestState.RUNNING,
        RequestState.STREAMING,
        RequestState.AWAITING_TOOL,
        RequestState.COMPLETED,
        RequestState.ERROR,
        RequestState.CANCELLED,
    },
    RequestState.RUNNING: {
        RequestState.STREAMING,
        RequestState.AWAITING_TOOL,
        RequestState.COMPLETED,
        RequestState.ERROR,
        RequestState.CANCELLED,
    },
    RequestState.STREAMING: {
        RequestState.RUNNING,
        RequestState.AWAITING_TOOL,
        RequestState.COMPLETED,
        RequestState.ERROR,
        RequestState.CANCELLED,
    },
    RequestState.AWAITING_TOOL: {
        RequestState.RUNNING,
        RequestState.STREAMING,
        RequestState.COMPLETED,
        RequestState.ERROR,
        RequestState.CANCELLED,
    },
    RequestState.COMPLETED: set(),
    RequestState.ERROR: set(),
    RequestState.CANCELLED: set(),
}


class PromptClock:
    """Ruling 112: how much of a prompt's time is exempt from its prompt timeout.

    A computer-use session runs inside a prompt but is governed by its own limits (agent
    time only, owner time excluded), so the time spent inside it never counts toward the
    prompt timeout or the remaining prompt budget.
    """

    def __init__(self) -> None:
        self._exempt_total = 0.0
        self._exempt_since: float | None = None
        self._depth = 0

    @property
    def exempt(self) -> bool:
        return self._depth > 0

    def exempt_seconds(self) -> float:
        running = 0.0 if self._exempt_since is None else time.monotonic() - self._exempt_since
        return self._exempt_total + running

    @contextlib.contextmanager
    def exemption(self) -> Iterator[None]:
        if self._depth == 0:
            self._exempt_since = time.monotonic()
        self._depth += 1
        try:
            yield
        finally:
            self._depth -= 1
            if self._depth == 0 and self._exempt_since is not None:
                self._exempt_total += time.monotonic() - self._exempt_since
                self._exempt_since = None


_PROMPT_CLOCK: contextvars.ContextVar[PromptClock | None] = contextvars.ContextVar(
    "prompt_clock", default=None
)


def current_prompt_clock() -> PromptClock | None:
    """The clock of the prompt this code runs in (``None`` outside a timed prompt)."""
    return _PROMPT_CLOCK.get()


@contextlib.contextmanager
def exempt_from_prompt_timeout() -> Iterator[None]:
    """Time spent inside this block does not count toward the enclosing prompt's timeout
    (Ruling 112: a computer-use session has its own agent-time limits)."""
    clock = _PROMPT_CLOCK.get()
    if clock is None:
        yield
        return
    with clock.exemption():
        yield


_PROMPT_TIMEOUT_POLL_S = 0.05


async def run_with_prompt_timeout(awaitable: Awaitable[_T], timeout_seconds: float) -> _T:
    """``asyncio.wait_for`` for a whole prompt, except that exempt time (a computer-use
    session, Ruling 112) is not counted. Raises ``asyncio.TimeoutError`` like wait_for.

    The awaitable runs in the CURRENT task (as ``wait_for`` does on Python 3.12+), so code
    that relies on ``asyncio.current_task()`` (request registration, cancellation) is
    unaffected; a small watcher task expires the timeout when the non-exempt time is up.
    """
    clock = PromptClock()
    token = _PROMPT_CLOCK.set(clock)
    loop = asyncio.get_running_loop()
    started = time.monotonic()
    try:
        async with asyncio.timeout(None) as deadline:

            async def watch() -> None:
                while True:
                    used = time.monotonic() - started - clock.exempt_seconds()
                    remaining = float(timeout_seconds) - used
                    if remaining <= 0 and not clock.exempt:
                        deadline.reschedule(loop.time())  # expire now
                        return
                    await asyncio.sleep(
                        _PROMPT_TIMEOUT_POLL_S if clock.exempt else max(remaining, 0.001)
                    )

            watcher = asyncio.ensure_future(watch())
            try:
                return await awaitable
            finally:
                watcher.cancel()
    finally:
        _PROMPT_CLOCK.reset(token)


@dataclass(frozen=True)
class TimeoutBudget:
    """Centralized timeout budget for a request."""

    request_id: str
    prompt_timeout_seconds: float
    model_timeout_seconds: float
    tool_timeout_seconds: float
    db_timeout_seconds: float
    confirmation_timeout_seconds: float
    started_at: float = field(default_factory=time.monotonic)

    def elapsed_seconds(self) -> float:
        # Ruling 112: time inside a computer-use session is not prompt time.
        clock = _PROMPT_CLOCK.get()
        exempt = clock.exempt_seconds() if clock is not None else 0.0
        return max(0.0, time.monotonic() - self.started_at - exempt)

    def remaining_prompt_seconds(self) -> float:
        return max(0.0, float(self.prompt_timeout_seconds) - self.elapsed_seconds())

    def phase_timeout(self, phase: str) -> float:
        if phase == "model":
            return min(float(self.model_timeout_seconds), self.remaining_prompt_seconds())
        if phase == "tool":
            return min(float(self.tool_timeout_seconds), self.remaining_prompt_seconds())
        if phase == "db":
            return min(float(self.db_timeout_seconds), self.remaining_prompt_seconds())
        if phase == "confirmation":
            return min(float(self.confirmation_timeout_seconds), self.remaining_prompt_seconds())
        return self.remaining_prompt_seconds()


@dataclass
class ActiveRequestRecord:
    request_id: str
    session_id: str
    method: str
    prompt_hash: str
    phase: str
    state: str
    started_at: float
    updated_at: float
    active_tool: str = ""
    correlation_id: str = ""


class ActiveRequestStore:
    """Persist lightweight active-request metadata for diagnostics."""

    def __init__(self, path: Path) -> None:
        self._path = path
        self._lock = threading.RLock()
        self._records: dict[str, ActiveRequestRecord] = {}
        self._path.parent.mkdir(parents=True, exist_ok=True)
        self._load()

    def _load(self) -> None:
        if not self._path.exists():
            return
        try:
            raw = json.loads(self._path.read_text(encoding="utf-8") or "{}")
        except (OSError, json.JSONDecodeError):
            return
        if not isinstance(raw, dict):
            return
        for request_id, data in raw.items():
            if isinstance(request_id, str) and isinstance(data, dict):
                try:
                    self._records[request_id] = ActiveRequestRecord(**data)
                except TypeError:
                    continue

    def _flush(self) -> None:
        payload = {rid: asdict(record) for rid, record in self._records.items()}
        tmp_path = self._path.with_suffix(self._path.suffix + ".tmp")
        tmp_path.write_text(json.dumps(payload, sort_keys=True), encoding="utf-8")
        tmp_path.replace(self._path)

    def upsert(
        self,
        *,
        request_id: str,
        session_id: str = "",
        method: str = "",
        prompt_hash: str = "",
        phase: str,
        state: str,
        active_tool: str = "",
        correlation_id: str = "",
    ) -> None:
        now = time.time()
        with self._lock:
            existing = self._records.get(request_id)
            self._records[request_id] = ActiveRequestRecord(
                request_id=request_id,
                session_id=session_id or (existing.session_id if existing else ""),
                method=method or (existing.method if existing else ""),
                prompt_hash=prompt_hash or (existing.prompt_hash if existing else ""),
                phase=phase,
                state=state,
                started_at=existing.started_at if existing else now,
                updated_at=now,
                active_tool=active_tool,
                correlation_id=correlation_id or (existing.correlation_id if existing else ""),
            )
            self._flush()

    def remove(self, request_id: str) -> None:
        with self._lock:
            self._records.pop(request_id, None)
            self._flush()

    def list_active(self) -> list[dict[str, Any]]:
        with self._lock:
            return [asdict(record) for record in self._records.values()]


class RequestLifecycleTracker:
    """Strict request lifecycle state machine."""

    def __init__(self, active_store: ActiveRequestStore | None = None) -> None:
        self._states: dict[str, RequestState] = {}
        self._lock = threading.RLock()
        self._active_store = active_store

    def start(
        self,
        request_id: str,
        *,
        session_id: str = "",
        method: str = "",
        prompt_hash: str = "",
        correlation_id: str = "",
    ) -> None:
        with self._lock:
            if request_id in self._states and self._states[request_id] not in _TERMINAL_STATES:
                raise RequestLifecycleError(f"Request already active: {request_id}")
            self._states[request_id] = RequestState.ACCEPTED
            if self._active_store is not None:
                self._active_store.upsert(
                    request_id=request_id,
                    session_id=session_id,
                    method=method,
                    prompt_hash=prompt_hash,
                    phase="accepted",
                    state=RequestState.ACCEPTED.value,
                    correlation_id=correlation_id,
                )

    def transition(
        self,
        request_id: str,
        new_state: RequestState,
        *,
        phase: str = "",
        active_tool: str = "",
    ) -> bool:
        with self._lock:
            current = self._states.get(request_id)
            if current is None:
                return False
            if current == new_state:
                return True
            if new_state not in _ALLOWED_TRANSITIONS[current]:
                raise RequestLifecycleError(
                    f"Invalid request lifecycle transition for {request_id}: "
                    f"{current.value} -> {new_state.value}"
                )
            self._states[request_id] = new_state
            if self._active_store is not None:
                self._active_store.upsert(
                    request_id=request_id,
                    phase=phase or new_state.value,
                    state=new_state.value,
                    active_tool=active_tool,
                )
            if new_state in _TERMINAL_STATES and self._active_store is not None:
                self._active_store.remove(request_id)
            return True

    def state(self, request_id: str) -> RequestState | None:
        with self._lock:
            return self._states.get(request_id)

    def finish(self, request_id: str, state: RequestState = RequestState.COMPLETED) -> None:
        if state not in _TERMINAL_STATES:
            raise RequestLifecycleError(f"finish() requires terminal state, got {state.value}")
        try:
            self.transition(request_id, state)
        finally:
            with self._lock:
                self._states.pop(request_id, None)


@dataclass
class OutboundMessageRecord:
    message_id: str
    request_id: str
    client_address: str
    sequence: int
    payload: dict[str, Any]
    created_at: float
    durable: bool = True


class OutboundMessageQueue:
    """Stamps each outbound frame with its delivery metadata. Nothing outlives the send.

    The payload exists only for the current send (A-18). There is no acknowledgement tracking
    and no journal (owner decision, 2026-10-27): the app never sent ``ipc.ack`` and nothing
    replayed a delivery, so the old ack journal was bookkeeping that filled to its cap across
    restarts and then refused every final result. Only each live request's sequence counter is
    kept, and a finished request releases it.
    """

    _VOLATILE_TYPES = {"stream", "thought"}

    def __init__(self) -> None:
        self._lock = threading.Lock()
        self._sequences: dict[str, int] = {}

    def prepare_payload(
        self,
        *,
        request_id: str,
        client_address: str,
        payload_bytes: bytes,
        durable: bool = True,
    ) -> tuple[bytes, OutboundMessageRecord]:
        try:
            payload = json.loads(payload_bytes.decode("utf-8"))
        except (UnicodeDecodeError, json.JSONDecodeError) as exc:
            raise TransportError(f"Outbound payload is not valid JSON: {exc}") from exc
        if not isinstance(payload, dict):
            raise TransportError("Outbound payload must be a JSON object")
        # Live text and provider summaries are presentation, never retained anywhere.
        # This rule is enforced here even when a caller forgets its transport policy.
        durable = durable and str(payload.get("type", "")) not in self._VOLATILE_TYPES
        with self._lock:
            sequence = self._sequences.get(request_id, 0) + 1
            self._sequences[request_id] = sequence
        message_id = str(uuid.uuid4())
        metadata = dict(payload.get("meta") or {})
        metadata.update({
            "message_id": message_id,
            "request_id": request_id,
            "sequence": sequence,
            "queued_at": time.time(),
            "ephemeral": not durable,
        })
        payload["meta"] = metadata
        record = OutboundMessageRecord(
            message_id=message_id,
            request_id=request_id,
            client_address=client_address,
            sequence=sequence,
            payload=payload,
            created_at=float(metadata["queued_at"]),
            durable=durable,
        )
        return (json.dumps(payload, sort_keys=True).encode("utf-8") + b"\n", record)

    def release_request(self, request_id: str) -> None:
        """Retire a finished sender after its final delivery."""
        with self._lock:
            self._sequences.pop(request_id, None)


@dataclass
class ToolResultEnvelope:
    ok: bool
    output: Mapping[str, Any]
    error_code: str = ""
    retryable: bool = False
    side_effects: list[dict[str, Any]] = field(default_factory=list)
    audit_id: str = ""

    def to_dict(self) -> dict[str, Any]:
        return {
            "ok": self.ok,
            "output": dict(self.output),
            "error_code": self.error_code,
            "retryable": self.retryable,
            "side_effects": list(self.side_effects),
            "audit_id": self.audit_id,
        }


class ToolCircuitBreaker:
    """Simple per-tool circuit breaker."""

    def __init__(self, *, failure_threshold: int = 3, cooldown_seconds: float = 60.0) -> None:
        self._failure_threshold = max(1, int(failure_threshold))
        self._cooldown_seconds = max(1.0, float(cooldown_seconds))
        self._lock = threading.RLock()
        self._state: dict[str, dict[str, Any]] = {}

    def before_call(self, tool_name: str) -> None:
        with self._lock:
            state = self._state.get(tool_name)
            if not state:
                return
            opened_at = float(state.get("opened_at") or 0.0)
            if opened_at and time.monotonic() - opened_at < self._cooldown_seconds:
                raise ReliabilityError(f"Tool circuit breaker open for '{tool_name}'")
            if opened_at:
                state["opened_at"] = 0.0
                state["failures"] = 0

    def after_call(self, tool_name: str, *, success: bool) -> None:
        with self._lock:
            state = self._state.setdefault(tool_name, {"failures": 0, "opened_at": 0.0})
            if success:
                state["failures"] = 0
                state["opened_at"] = 0.0
                return
            state["failures"] = int(state.get("failures") or 0) + 1
            if state["failures"] >= self._failure_threshold:
                state["opened_at"] = time.monotonic()

    def snapshot(self) -> dict[str, dict[str, Any]]:
        with self._lock:
            return {name: dict(value) for name, value in self._state.items()}


class ToolIdempotencyStore:
    """In-memory idempotency records for tool calls."""

    def __init__(self, *, max_entries: int = 1000) -> None:
        self._max_entries = max(1, int(max_entries))
        self._lock = threading.RLock()
        self._records: dict[str, dict[str, Any]] = {}

    @staticmethod
    def key(tool_name: str, request_id: str, tool_call_id: str) -> str:
        return f"{tool_name}:{request_id}:{tool_call_id}"

    def get(self, key: str) -> dict[str, Any] | None:
        with self._lock:
            record = self._records.get(key)
            return json.loads(json.dumps(record)) if record is not None else None

    def put(self, key: str, value: Mapping[str, Any]) -> None:
        with self._lock:
            while len(self._records) >= self._max_entries and key not in self._records:
                oldest = next(iter(self._records))
                self._records.pop(oldest, None)
            self._records[key] = json.loads(json.dumps(dict(value), default=str))


class OperationJournal:
    """Journal of destructive filesystem operations, newest records only.

    Appended per operation; once it holds twice ``max_records`` lines it is rewritten with the
    newest ``max_records`` (atomically), so it never grows past that (soak gate, 2026-10-27: it
    had no limit, two lines per file change for as long as the agent was used).
    """

    def __init__(self, path: Path, *, max_records: int = 5000) -> None:
        self._path = path
        self._lock = threading.RLock()
        self._max_records = max(1, int(max_records))
        self._path.parent.mkdir(parents=True, exist_ok=True)
        try:
            with self._path.open("rb") as fh:
                self._lines = sum(1 for _ in fh)
        except FileNotFoundError:
            self._lines = 0

    def record(self, event: Mapping[str, Any]) -> None:
        payload = {"event_id": str(uuid.uuid4()), "timestamp": time.time(), **dict(event)}
        task = current_receipt_task()
        if task is not None and "task_id" not in payload:  # P2: which task's receipt it belongs to
            payload["task_id"] = task.task_id
        with self._lock:
            with self._path.open("a", encoding="utf-8") as fh:
                fh.write(json.dumps(payload, sort_keys=True, default=str) + "\n")
            self._lines += 1
            if self._lines >= 2 * self._max_records:
                self._trim()

    def _trim(self) -> None:
        newest = self._path.read_text(encoding="utf-8").splitlines()[-self._max_records:]
        tmp_path = self._path.with_suffix(self._path.suffix + ".tmp")
        tmp_path.write_text("".join(line + "\n" for line in newest), encoding="utf-8")
        tmp_path.replace(self._path)
        self._lines = len(newest)

    def position(self) -> int:
        """The journal's size in bytes (where a task's events begin); 0 when missing."""
        with self._lock:
            try:
                return self._path.stat().st_size
            except FileNotFoundError:
                return 0

    def read_from(self, offset: int, max_bytes: int) -> Iterator[dict[str, Any]]:
        """Events from ``offset`` (a partial first line skipped), at most ``max_bytes`` read;
        malformed lines are ignored. For receipt crash recovery."""
        try:
            stream = self._path.open("rb")
        except FileNotFoundError:
            return
        with stream:
            if offset > 0:
                stream.seek(offset - 1)
                if stream.read(1) != b"\n":
                    stream.readline()  # inside a line: skip to the next whole one
            read = 0
            for raw in stream:
                read += len(raw)
                if read > max_bytes:
                    break
                try:
                    event = json.loads(raw)
                except ValueError:
                    continue
                if isinstance(event, dict):
                    yield event


class RuntimeSelfCheck:
    """Periodic runtime consistency checks."""

    def __init__(
        self,
        *,
        lifecycle: RequestLifecycleTracker,
        active_store: ActiveRequestStore,
        circuit_breaker: ToolCircuitBreaker,
    ) -> None:
        self._lifecycle = lifecycle
        self._active_store = active_store
        self._circuit_breaker = circuit_breaker
        self._workers = BoundedBlockingWorkers(capacity=1)

    async def run_once_async(self) -> dict[str, Any]:
        """Never acquire a persistence lock on the event loop during a check."""
        return await self._workers.run(self.run_once)

    def run_once(self) -> dict[str, Any]:
        active = self._active_store.list_active()
        circuits = self._circuit_breaker.snapshot()
        return {
            "ok": True,
            "active_requests": len(active),
            "open_tool_circuits": [
                name for name, state in circuits.items() if state.get("opened_at")
            ],
        }


def resolve_approval_timeout_s(raw: str | None, *, warn: Callable[[str], None]) -> float:
    """D-02: one bounded owner-approval window, resolved from launch environment."""
    import math
    from agent_host.contracts.types.approval import (
        APPROVAL_TIMEOUT_DEFAULT_S, APPROVAL_TIMEOUT_ENV,
        APPROVAL_TIMEOUT_MAX_S, APPROVAL_TIMEOUT_MIN_S,
    )
    if raw is None or not raw.strip():
        return APPROVAL_TIMEOUT_DEFAULT_S
    try:
        value = float(raw.strip())
    except ValueError:
        value = float("nan")
    if not math.isfinite(value):
        result = APPROVAL_TIMEOUT_DEFAULT_S
    else:
        result = max(APPROVAL_TIMEOUT_MIN_S, min(APPROVAL_TIMEOUT_MAX_S, value))
    if result != value:
        warn(f"{APPROVAL_TIMEOUT_ENV}={raw[:32]!r}; using {result:g}s")
    return result
