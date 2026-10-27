"""IPC messaging bridge for request-scoped communication.

Encapsulates the send/broadcast helpers that were previously closure
functions inside ``run_server()``.  The IPCBridge is created once per
server lifecycle and passed to handlers and the prompt orchestrator.
"""
from __future__ import annotations

import asyncio
import itertools
import json
import logging
import re
import uuid
import weakref
from collections.abc import Awaitable, Callable, Mapping
from typing import Any

from agent_host.contracts.types.ipc_messages import (
    BROADCAST_DOMAINS,
    SystemMessage,
    validate_event_action,
)
from agent_host.contracts.types.json_values import copy_json_object
from agent_host.core.reliability import (
    OutboundMessageQueue,
    RequestLifecycleError,
    RequestLifecycleTracker,
    RequestState,
)

from agent_host.core.services.blocking_workers import BlockingWorkers

# The envelope's own "type" comes before any content (jsonrpc, id, type, ...).
_TERMINAL_FRAME = re.compile(rb'"type":\s*"(?:result|error)"')
_TERMINAL_SCAN_BYTES = 512
_TERMINAL_KEPT = 4096

logger = logging.getLogger(__name__)


class IPCBridge:
    """Encapsulates IPC message sending, broadcasting, and request tracking."""

    _TASK_SEQ_SOFT_CAP = 512

    def __init__(
        self,
        *,
        server: Any,  # IPCServer — avoids circular import
        active_tasks: dict[str, asyncio.Task],
        cancelled_requests: set[str],
        outbox: OutboundMessageQueue | None = None,
        lifecycle: RequestLifecycleTracker | None = None,
    ) -> None:
        self._server = server
        self._active_tasks = active_tasks
        self._cancelled = cancelled_requests
        self._lifecycle_seq = itertools.count(1)
        self._broadcast_lock = asyncio.Lock()
        self._task_seq: dict[str, int] = {}
        self._task_locks: dict[str, asyncio.Lock] = {}
        self._task_users: dict[str, int] = {}
        self._task_idle: dict[str, asyncio.Event] = {}
        # Requests whose answer (result or error) went out, newest kept (parallel chats:
        # a follow-up waits for such a prompt's saving tail instead of being refused).
        self._terminal_sent: dict[str, None] = {}
        self._delivery_locks: weakref.WeakValueDictionary[str, asyncio.Lock] = (
            weakref.WeakValueDictionary()
        )
        self._delivery_users: dict[str, int] = {}
        self._delivery_idle: dict[str, asyncio.Event] = {}
        self._task_releases: set[str] = set()
        self._outbox = outbox
        self._storage_workers = BlockingWorkers(capacity=2, max_waiters=32, name="agent-outbox")
        self._lifecycle = lifecycle
        self._ephemeral_requests: weakref.WeakKeyDictionary[asyncio.Task, set[str]] = (
            weakref.WeakKeyDictionary()
        )
        self._request_sessions: weakref.WeakKeyDictionary[asyncio.Task, dict[str, str]] = (
            weakref.WeakKeyDictionary()
        )

    # ------------------------------------------------------------------
    # Connection & request tracking
    # ------------------------------------------------------------------

    @staticmethod
    def client_is_connected(client: Any) -> bool:
        connected = getattr(client, "is_connected", None)
        if connected is not None:
            return connected is True
        writer = getattr(client, "writer", None)
        if writer is None:
            # Test doubles and alternate transport adapters may omit `writer`.
            return True
        is_closing = getattr(writer, "is_closing", None)
        if not callable(is_closing):
            return True
        try:
            return not bool(is_closing())
        except Exception:
            return False

    def is_request_in_flight(self, request_id: str) -> bool:
        return self._request_owned_by(request_id, asyncio.current_task())

    def is_request_cancelled(self, request_id: str) -> bool:
        return request_id in self._cancelled

    def _request_owned_by(self, request_id: str, owner: asyncio.Task | None) -> bool:
        return (
            owner is not None
            and self._active_tasks.get(request_id) is owner
            and not owner.done()
            and not owner.cancelling()
            and request_id not in self._cancelled
        )

    def mark_request_ephemeral(self, request_id: str) -> bool:
        """Tighten delivery retention for this exact registered request task.

        A reused request id does not inherit this choice, and unrelated tasks
        cannot disable persistence for another owner's delivery. Bound senders
        consult the choice at delivery time, so later privacy tightening applies.
        """
        owner = asyncio.current_task()
        if owner is None or not self._request_owned_by(request_id, owner):
            return False
        self._ephemeral_requests.setdefault(owner, set()).add(request_id)
        return True

    def bind_request_session(self, request_id: str, session_id: str) -> bool:
        """Bind a registered owner to its immutable session before any awaits."""
        owner = asyncio.current_task()
        if owner is None or not session_id or not self._request_owned_by(request_id, owner):
            return False
        sessions = self._request_sessions.setdefault(owner, {})
        if request_id in sessions and sessions[request_id] != session_id:
            return False
        sessions[request_id] = session_id
        return True

    def session_for_request(self, request_id: str) -> str | None:
        """The chat a live request belongs to (Projects: a tool's scope is its chat's). Only the
        request's current, live owner counts: never a finished task's or another task's binding."""
        owner = self._active_tasks.get(request_id)
        if not self._request_owned_by(request_id, owner):
            return None
        return self._request_sessions.get(owner, {}).get(request_id) if owner is not None else None

    def tighten_session_retention(self, session_id: str) -> int:
        """Latch active turns private after the owner's validated OFF request.

        Session RPCs call this on the event loop. Existing bound senders consult
        the latch dynamically; ON never clears it, and a new task with a reused
        request id receives no retention policy from the old owner.
        """
        tightened = 0
        for owner, sessions in list(self._request_sessions.items()):
            for request_id, bound_session in sessions.items():
                if bound_session == session_id and self._request_owned_by(request_id, owner):
                    self._ephemeral_requests.setdefault(owner, set()).add(request_id)
                    tightened += 1
        return tightened

    # ------------------------------------------------------------------
    # Sending messages to a single client
    # ------------------------------------------------------------------

    async def send_task_event(
        self, *, client: Any, request_id: str, domain: str, action: str,
        payload: Mapping[str, Any], require_in_flight: bool = True,
        task_seq: int | None = None,
    ) -> bool:
        """D-10 delivery, serialized per request. P2 may own the sequence.

        Validate and snapshot before any await or allocation. Default delivery
        preserves the existing exact-task ownership check, including after a
        queued send acquires its lock. Failed writes may leave sequence gaps.
        """
        message = SystemMessage.task_event(
            request_id, domain=domain, action=action,
            task_seq=1 if task_seq is None else task_seq, payload=copy_json_object(payload),
        )
        if require_in_flight and not self.is_request_in_flight(request_id):
            return False
        if not self.client_is_connected(client):
            return False
        lock = self._task_locks.setdefault(request_id, asyncio.Lock())
        self._task_users[request_id] = self._task_users.get(request_id, 0) + 1
        self._task_idle.setdefault(request_id, asyncio.Event()).clear()
        try:
            async with lock:
                if require_in_flight and not self.is_request_in_flight(request_id):
                    return False
                if not self.client_is_connected(client):
                    return False
                if task_seq is None:
                    task_seq = self._task_seq.get(request_id, 0) + 1
                    self._task_seq[request_id] = task_seq
                message.system["payload"]["task_seq"] = task_seq
                return await self.send_request_message(
                    client=client, request_id=request_id, payload=message.to_bytes(),
                    require_in_flight=require_in_flight,
                )
        finally:
            self._task_users[request_id] -= 1
            if not self._task_users[request_id]:
                self._task_users.pop(request_id)
                self._task_idle.pop(request_id).set()
                if request_id in self._task_releases:
                    self._forget_task_events(request_id)
            self._evict_task_counters()

    def release_task_events(self, request_id: str) -> None:
        """Forget finished state, after already queued sends drain if needed."""
        if self._task_users.get(request_id, 0):
            self._task_releases.add(request_id)
        else:
            self._forget_task_events(request_id)

    async def release_request_state(self, request_id: str) -> None:
        """Call after the last terminal send; outstanding critical ACKs retain sequence."""
        idle_events = [
            event for event in (self._task_idle.get(request_id),
                                self._delivery_idle.get(request_id)) if event is not None
        ]
        self.release_task_events(request_id)
        # These sends carry the transport deadline. Wait on their exact lifetime,
        # rather than polling or retiring sequence state while they can deliver.
        for event in idle_events:
            await event.wait()
        if self._outbox is not None:
            await self._storage_workers.run(self._outbox.release_request, request_id)

    def _forget_task_events(self, request_id: str) -> None:
        self._task_seq.pop(request_id, None)
        self._task_locks.pop(request_id, None)
        self._task_releases.discard(request_id)

    def _evict_task_counters(self) -> None:
        # Caller-allocated events create locks without counters. Bound both and
        # never replace a lock while its holder or any queued sender uses it.
        if len(self._task_locks) <= self._TASK_SEQ_SOFT_CAP:
            return
        for request_id in tuple(self._task_locks):
            if request_id not in self._active_tasks and not self._task_users.get(request_id, 0):
                self._forget_task_events(request_id)
            if len(self._task_locks) <= self._TASK_SEQ_SOFT_CAP:
                break

    def bind_request_sender(
        self,
        *,
        client: Any,
        request_id: str,
        require_in_flight: bool,
        delivery_valid: Callable[[], bool] | None = None,
    ) -> Callable[[bytes], Awaitable[bool]]:
        """Let this request's owner delegate delivery to its queue worker.

        Bind in the owning task, before starting the worker. The returned sender
        is tied to this client and this exact task, not just a reusable request id.
        Every delivery rechecks ownership, cancellation and the connection. An
        unrelated task cannot mint a sender for an in-flight request.
        """
        owner = asyncio.current_task()
        authorized = not require_in_flight or self._request_owned_by(request_id, owner)

        async def send(payload: bytes) -> bool:
            if not authorized or not self._delivery_is_valid(delivery_valid):
                return False
            if require_in_flight and not self._request_owned_by(request_id, owner):
                return False
            return await self._deliver_request_message(
                client=client, request_id=request_id, payload=payload, owner=owner,
                require_in_flight=require_in_flight, delivery_valid=delivery_valid,
            )

        return send

    async def send_request_message(
        self,
        *,
        client: Any,
        request_id: str,
        payload: bytes,
        require_in_flight: bool,
    ) -> bool:
        if require_in_flight and not self.is_request_in_flight(request_id):
            return False
        return await self._deliver_request_message(
            client=client, request_id=request_id, payload=payload, owner=asyncio.current_task(),
            require_in_flight=require_in_flight,
        )

    async def _deliver_request_message(
        self, *, client: Any, request_id: str, payload: bytes, owner: asyncio.Task | None = None,
        require_in_flight: bool = False,
        delivery_valid: Callable[[], bool] | None = None,
    ) -> bool:
        lock = self._delivery_locks.setdefault(request_id, asyncio.Lock())
        self._delivery_users[request_id] = self._delivery_users.get(request_id, 0) + 1
        idle = self._delivery_idle.setdefault(request_id, asyncio.Event())
        idle.clear()
        try:
            async with lock:
                return await self._deliver_request_message_unlocked(
                    client=client, request_id=request_id, payload=payload, owner=owner,
                    require_in_flight=require_in_flight, delivery_valid=delivery_valid,
                )
        finally:
            self._delivery_users[request_id] -= 1
            if not self._delivery_users[request_id]:
                self._delivery_users.pop(request_id)
                self._delivery_idle.pop(request_id).set()

    async def _deliver_request_message_unlocked(
        self, *, client: Any, request_id: str, payload: bytes, owner: asyncio.Task | None = None,
        require_in_flight: bool = False,
        delivery_valid: Callable[[], bool] | None = None,
    ) -> bool:
        if not self.client_is_connected(client) or not self._delivery_is_valid(delivery_valid):
            return False
        prepared_payload = payload
        message_id = ""
        ephemeral = owner is not None and request_id in self._ephemeral_requests.get(owner, ())
        if self._outbox is not None:
            prepared, cancelled = await self._settle_storage(
                self._outbox.prepare_payload,
                request_id=request_id,
                client_address=str(getattr(client, "address", "")),
                payload_bytes=payload,
                durable=not ephemeral,
            )
            prepared_payload, record = prepared
            message_id = record.message_id
            if cancelled:
                # Preparation was never handed to transport. Remove its ACK
                # obligation durably while retaining the delivery lock, then
                # propagate cancellation. Retirement cannot overtake this save.
                await self._settle_storage(self._outbox.ack, message_id)
                raise asyncio.CancelledError
            _, transition_cancelled = await self._settle_storage(
                self._transition_from_payload, request_id, record.payload,
            )
            if transition_cancelled:
                await self._settle_storage(self._outbox.ack, message_id)
                raise asyncio.CancelledError
        elif ephemeral:
            # Alternate transports can still have a protocol trace hook even
            # without a durable queue. Carry retention through to that boundary.
            envelope = json.loads(payload.decode("utf-8"))
            metadata = dict(envelope.get("meta") or {})
            metadata["ephemeral"] = True
            envelope["meta"] = metadata
            prepared_payload = json.dumps(envelope).encode("utf-8") + b"\n"
        if (not self.client_is_connected(client) or not self._delivery_is_valid(delivery_valid)
                or (require_in_flight and not self._request_owned_by(request_id, owner))):
            if self._outbox is not None and message_id:
                await self._settle_storage(self._outbox.ack, message_id)
            return False
        try:
            await client.send(prepared_payload)
            if _TERMINAL_FRAME.search(payload[:_TERMINAL_SCAN_BYTES]):
                self._terminal_sent[request_id] = None
                while len(self._terminal_sent) > _TERMINAL_KEPT:
                    del self._terminal_sent[next(iter(self._terminal_sent))]
            if self._outbox is not None and message_id:
                await self._storage_workers.run(self._outbox.mark_sent, message_id)
            return True
        except (BrokenPipeError, ConnectionError, OSError) as exc:
            if self._outbox is not None and message_id:
                await self._storage_workers.run(self._outbox.mark_failed, message_id, str(exc))
            return False
        except RuntimeError as exc:
            if self._outbox is not None and message_id:
                await self._storage_workers.run(self._outbox.mark_failed, message_id, str(exc))
            logger.warning(
                "RuntimeError while sending to client (transport likely closed)",
                extra={"request_id": request_id},
            )
            return False

    def terminal_sent(self, request_id: str) -> bool:
        """The request's answer (its result or error frame) reached the client."""
        return request_id in self._terminal_sent

    @staticmethod
    def _delivery_is_valid(check: Callable[[], bool] | None) -> bool:
        if check is None:
            return True
        try:
            return check() is True
        except Exception:
            return False

    async def _settle_storage(self, func: Callable[..., Any], *args: Any,
                              **kwargs: Any) -> tuple[Any, bool]:
        """Own an admitted durability operation through repeated cancellation.

        Stop remains free to revoke the request on the loop while its bounded
        disk operation completes. The per-request lock remains held, preventing
        retirement or later delivery from overtaking a partially committed save.
        """
        operation = asyncio.create_task(self._storage_workers.run(func, *args, **kwargs))
        cancelled = False
        while True:
            try:
                return await asyncio.shield(operation), cancelled
            except asyncio.CancelledError:
                cancelled = True
                if operation.cancelled():
                    raise

    def ack_message(self, message_id: str) -> bool:
        if self._outbox is None:
            return False
        return self._outbox.ack(message_id)

    async def ack_message_async(self, message_id: str) -> bool:
        """Await durable ACK removal without blocking the IPC event loop."""
        if self._outbox is None:
            return False
        return await self._storage_workers.run(self._outbox.ack, message_id)

    def pending_critical_acks(self) -> list[dict[str, Any]]:
        if self._outbox is None:
            return []
        return self._outbox.pending_critical()

    def _transition_from_payload(self, request_id: str, payload: dict[str, Any]) -> None:
        if self._lifecycle is None:
            return
        message_type = str(payload.get("type", ""))
        next_state: RequestState | None = None
        phase = message_type or "ipc"
        active_tool = ""
        if message_type == "stream":
            next_state = RequestState.STREAMING
        elif message_type == "tool_call":
            next_state = RequestState.AWAITING_TOOL
            tool_data = payload.get("tool")
            if isinstance(tool_data, dict):
                active_tool = str(tool_data.get("name", ""))
        elif message_type == "result":
            next_state = RequestState.COMPLETED
        elif message_type == "error":
            next_state = RequestState.ERROR
        elif message_type == "status":
            status = str(payload.get("status", ""))
            if status == "complete":
                current_state = self._lifecycle.state(request_id)
                if current_state == RequestState.ERROR:
                    return
                next_state = RequestState.COMPLETED
            elif status == "error":
                next_state = RequestState.ERROR
            elif status == "calling_tool":
                next_state = RequestState.AWAITING_TOOL
                active_tool = str(payload.get("detail", ""))
            elif status == "streaming":
                next_state = RequestState.STREAMING
            elif status in {"thinking", "planning", "executing_plan", "capturing_screen"}:
                next_state = RequestState.RUNNING
        if next_state is None:
            return
        try:
            self._lifecycle.transition(
                request_id,
                next_state,
                phase=phase,
                active_tool=active_tool,
            )
        except RequestLifecycleError:
            logger.warning(
                "Invalid lifecycle transition from IPC payload",
                extra={"request_id": request_id, "payload_type": message_type},
                exc_info=True,
            )

    async def send_request_error(
        self,
        client: Any,
        request_id: str,
        code: int,
        message: str,
        *,
        data: dict[str, Any] | None = None,
        require_in_flight: bool = False,
    ) -> None:
        """Send a structured error and terminal status updates for a request."""
        from agent_host.contracts.types.ipc_messages import ErrorMessage, StatusUpdate

        await self.send_request_message(
            client=client,
            request_id=request_id,
            payload=ErrorMessage.create(request_id, code, message, data=data).to_bytes(),
            require_in_flight=require_in_flight,
        )
        await self.send_request_message(
            client=client,
            request_id=request_id,
            payload=StatusUpdate.error(request_id, message).to_bytes(),
            require_in_flight=require_in_flight,
        )
        await self.send_request_message(
            client=client,
            request_id=request_id,
            payload=StatusUpdate.complete(request_id).to_bytes(),
            require_in_flight=require_in_flight,
        )

    # ------------------------------------------------------------------
    # Session payload serialisation
    # ------------------------------------------------------------------

    @staticmethod
    def session_payload(session: object) -> dict[str, object]:
        """Serialize a session record into the canonical IPC payload shape."""
        return {
            "session_id": getattr(session, "session_id"),
            "title": getattr(session, "title"),
            "memory_mode": getattr(getattr(session, "memory_mode"), "value"),
            "created_at": getattr(session, "created_at"),
            "updated_at": getattr(session, "updated_at"),
            "last_activity": getattr(session, "last_activity"),
            "status": getattr(session, "status"),
            "store_version": getattr(session, "store_version", 0),
            # Projects (Session 4): the project this chat belongs to (None = a normal chat).
            "project_id": getattr(session, "project_id", None),
        }

    # ------------------------------------------------------------------
    # Broadcasting to all connected clients
    # ------------------------------------------------------------------

    async def broadcast_lifecycle(
        self, domain: str, action: str, payload: Mapping[str, Any],
    ) -> int:
        """D-10 broadcast. Returns the global sequence it carried."""
        if not isinstance(domain, str) or domain not in BROADCAST_DOMAINS:
            raise ValueError("Invalid broadcast domain")
        validate_event_action(action)
        message = SystemMessage.lifecycle_event(
            str(uuid.uuid4()), domain=domain, action=action, payload=copy_json_object(payload),
        )
        return await self._broadcast_ordered(message)

    async def _broadcast_ordered(self, message: SystemMessage) -> int:
        async with self._broadcast_lock:
            sequence = next(self._lifecycle_seq)
            message.system["seq"] = sequence
            enqueue = getattr(self._server, "enqueue_broadcast", None)
            if callable(enqueue):
                # Only admission is serialized globally. Individual bounded
                # writers retain order and own slow-peer failure independently.
                enqueue(message.to_bytes())
            else:
                await self.broadcast_system_message(message)
            return sequence

    async def broadcast_system_message(self, message: Any) -> None:
        """Broadcast a system message to all connected IPC clients."""
        try:
            await self._server.broadcast(message.to_bytes())
        except Exception as exc:  # pragma: no cover - defensive transport guard
            logger.warning("Failed to broadcast system event: %s", exc)

    async def broadcast_session_event(self, *, action: str, session: dict[str, object]) -> None:
        from agent_host.contracts.types.ipc_messages import SystemMessage

        msg = SystemMessage.session_event(
            str(uuid.uuid4()),
            action=action,
            session=session,
        )
        await self._broadcast_ordered(msg)

    async def broadcast_notes_event(
        self,
        *,
        action: str,
        session_id: str,
        note: dict[str, object] | None = None,
        note_id: str | None = None,
    ) -> None:
        from agent_host.contracts.types.ipc_messages import SystemMessage

        msg = SystemMessage.notes_event(
            str(uuid.uuid4()),
            action=action,
            session_id=session_id,
            note=note,
            note_id=note_id,
        )
        await self._broadcast_ordered(msg)

    async def broadcast_memory_event(
        self,
        *,
        action: str,
        session_id: str,
        memory_id: str | None = None,
    ) -> None:
        from agent_host.contracts.types.ipc_messages import SystemMessage

        msg = SystemMessage.memory_event(
            str(uuid.uuid4()),
            action=action,
            session_id=session_id,
            memory_id=memory_id,
        )
        await self._broadcast_ordered(msg)
