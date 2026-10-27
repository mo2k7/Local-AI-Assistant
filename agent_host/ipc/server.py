"""
IPC Server for WebSocket communication with SwiftUI frontend.

Provides an async server that:
- Listens on a WebSocket endpoint
- Handles multiple client connections
- Routes incoming requests to appropriate handlers
- Sends streaming responses back to clients
"""

import asyncio
import hashlib
import inspect
import ipaddress
import hmac
import json
import logging
import os
import re
import secrets
import ssl
import time
from collections import deque
from datetime import datetime, timezone
from pathlib import Path
from typing import Any, Callable, Optional, Awaitable, ClassVar
from dataclasses import dataclass, field
from websockets.asyncio.server import Server, ServerConnection, serve
from websockets.exceptions import ConnectionClosed
from websockets.protocol import State

from agent_host.ipc.protocol import (
    IncomingRequest,
    ErrorMessage,
    ResultMessage,
    PROTOCOL_VERSION,
)
from agent_host.ipc.streaming import StreamingHandler
from agent_host.ipc.flow_control import BoundedWriter, control_delivery
from agent_host.contracts.types.ipc_errors import reason_error
from agent_host.observability import (
    generate_correlation_id,
    reset_request_context,
    set_request_context,
)
logger = logging.getLogger(__name__)

# Independent of the WebSocket's larger transport limit. Diagnostics must not
# parse arbitrarily large attacker-controlled frames on the event-loop thread.
_TRACE_PARSE_MAX_BYTES = 64 * 1024
_TRACE_METHODS = frozenset({
    "auth.hello", "ping", "prompt", "cancel", "ipc.ack", "tool.confirm",
    "screen.capture_response", "computer.screen_state", "computer.act_result",
    "computer.control", "computer.steer", "computer.feedback", "computer.start",
    "computer.stop", "device.register", "tool.execute_response", "system.diagnostics",
    "session.create", "session.list", "session.list_since", "session.history",
    "session.history_page", "models.list", "session.set_mode", "session.rename",
    "session.delete", "session.delete_many", "memory.list", "memory.delete",
    "notes.list", "notes.create", "notes.update", "notes.delete", "notes.list_versions",
    "skill.list", "skill.get", "skill.set_enabled", "skill.decide", "skill.import_preview",
    "skill.import_confirm", "skill.export", "skill.remove",
    "run.background", "inbox.list", "inbox.act", "inbox.quit",
    "reload", "version",
    # Agent runs (docs/runs-protocol.md)
    "run.start", "run.stop", "run.list", "run.subscribe", "run.unsubscribe", "run.steer",
    "run.pin", "run.unpin", "run.rewind", "run.resume", "run.budget", "run.answer", "prompt.steer",
    "run.pause", "run.continue", "prompt.pause", "prompt.continue",
})
_TRACE_TYPES = frozenset({"stream", "thought", "tool_call", "result", "error", "status"})


def _trace_identifier(value: Any) -> str | None:
    """Correlate opaque IDs without retaining their potentially private contents."""
    if not isinstance(value, str):
        return None
    return hashlib.sha256(value.encode("utf-8", errors="surrogatepass")).hexdigest()


def _trace_category(value: Any, known: frozenset[str]) -> str | None:
    if not isinstance(value, str):
        return None
    return value if value in known else "other"


def _safe_env_int(name: str, default: int) -> int:
    """Parse an integer environment variable, returning *default* on invalid input."""
    raw = os.environ.get(name, "")
    if not raw.strip():
        return default
    try:
        return int(raw)
    except (ValueError, TypeError):
        return default


def _format_exception_message(exc: BaseException, *, fallback: str = "Internal server error") -> str:
    """Return a non-empty exception message for client-facing IPC errors."""
    detail = str(exc).strip()
    if detail:
        return detail
    return f"{fallback} ({exc.__class__.__name__})"


class _SlidingWindowRateLimiter:
    """Per-client sliding-window rate limiter with separate buckets (Rulings 76h/76i).

    - Run replies (the app's answers to runs the BACKEND started: shell output/done/
      stop/jobs and computer-use screen_state/act_result) share a high-capacity bucket
      of ``RUN_REPLY_MAX`` per ``RUN_REPLY_WINDOW_S``. A model running quick commands,
      or a computer-use observe polling fast perceives, sends far more than 30 in 10 s;
      a dropped shell.done or act_result left a finished run looking timed out or
      wedged the task. Their handlers still check run, connection and seq and drop a
      mismatch cheaply; the bucket bounds a flood from a buggy or compromised app.
    - The owner's own answers and controls (tool.confirm, computer.control,
      computer.stop) have their own bucket, so no burst of other traffic starves them.
    - Every other RPC (settings included) keeps ``max_requests`` per ``window_seconds``.
    """

    _EXEMPT_METHODS = frozenset({"auth.hello", "ping"})
    RUN_REPLY_METHODS = frozenset({
        "shell.output", "shell.done", "shell.stop", "shell.jobs",
        "computer.screen_state", "computer.act_result",
        "run.subscribe",  # a board subscribes to every live run at once
    })
    RUN_REPLY_MAX = 2000
    RUN_REPLY_WINDOW_S = 10.0
    OWNER_CONTROL_METHODS = frozenset({"tool.confirm", "computer.control", "computer.stop",
                                       "run.stop", "run.steer", "run.answer", "prompt.steer"})
    OWNER_CONTROL_METHODS |= {"inbox.act", "run.background"}  # Session 2
    OWNER_CONTROL_METHODS |= {"run.pause", "run.continue", "prompt.pause", "prompt.continue"}
    OWNER_CONTROL_MAX = 300
    OWNER_CONTROL_WINDOW_S = 10.0

    def __init__(self, max_requests: int, window_seconds: float):
        if max_requests <= 0 or window_seconds <= 0:
            raise ValueError("max_requests and window_seconds must be positive")
        self._max_requests = max_requests
        self._window_seconds = window_seconds
        self._windows: dict[tuple[str, str], deque[float]] = {}

    def limits(self, method: str) -> tuple[str, int, float]:
        """The bucket ``method`` counts in: (name, max requests, window seconds)."""
        if method in self.RUN_REPLY_METHODS:
            return "run", self.RUN_REPLY_MAX, self.RUN_REPLY_WINDOW_S
        if method in self.OWNER_CONTROL_METHODS:
            return "owner", self.OWNER_CONTROL_MAX, self.OWNER_CONTROL_WINDOW_S
        return "general", self._max_requests, self._window_seconds

    def check(self, client_id: str, method: str) -> bool:
        """Return True if the request is allowed, False if rate-limited."""
        if method in self._EXEMPT_METHODS:
            return True
        bucket, max_requests, window_seconds = self.limits(method)
        now = time.monotonic()
        key = (client_id, bucket)
        window = self._windows.get(key)
        if window is None:
            window = deque()
            self._windows[key] = window
        cutoff = now - window_seconds
        # Prune expired entries
        while window and window[0] < cutoff:
            window.popleft()
        if len(window) >= max_requests:
            return False
        window.append(now)
        return True

    def remove_client(self, client_id: str) -> None:
        """Remove tracking state for a disconnected client."""
        for key in [key for key in self._windows if key[0] == client_id]:
            del self._windows[key]


@dataclass
class ClientConnection:
    """Represents a connected client."""

    SEND_TIMEOUT_SECONDS: ClassVar[float] = 5.0
    MAX_OUTBOUND_MESSAGES: ClassVar[int] = 64
    MAX_OUTBOUND_BYTES: ClassVar[int] = 4 * 1024 * 1024
    RESERVED_CONTROL_MESSAGES: ClassVar[int] = 16
    RESERVED_CONTROL_BYTES: ClassVar[int] = 256 * 1024

    websocket: ServerConnection
    address: str
    connected_at: float
    trace_outbound: Optional[Callable[[bytes], None]] = None
    authenticated: bool = False
    auth_realm: str = "local"
    peer_is_loopback: bool = False
    pairing_generation: int | None = None
    revoked: bool = False
    _writer: BoundedWriter | None = field(default=None, init=False, repr=False)

    @property
    def is_local_owner(self) -> bool:
        return self.authenticated and self.auth_realm == "local" and self.peer_is_loopback

    @property
    def is_connected(self) -> bool:
        return not self.revoked and self.websocket.state is State.OPEN

    async def send(self, data: bytes) -> None:
        """Await actual transport completion, including capacity failure cleanup."""
        if self._writer is None:
            self._initialize_writer()
        self._trace(data)
        try:
            assert self._writer is not None
            await self._writer.send(data)
        except ConnectionClosed as exc:
            raise ConnectionError("IPC connection closed") from exc

    def _trace(self, data: bytes) -> None:
        if self.revoked:
            raise ConnectionError("IPC connection revoked")
        if self.trace_outbound is not None:
            try:
                self.trace_outbound(data)
            except Exception:
                logger.exception("Outbound trace hook failed for client %s", self.address)

    def _initialize_writer(self) -> None:
        self._writer = BoundedWriter(
            self.websocket.send, self.websocket.close, self._revoke_transport,
            max_messages=self.MAX_OUTBOUND_MESSAGES, max_bytes=self.MAX_OUTBOUND_BYTES,
            reserved_messages=self.RESERVED_CONTROL_MESSAGES,
            reserved_bytes=self.RESERVED_CONTROL_BYTES, timeout=self.SEND_TIMEOUT_SECONDS,
        )

    def enqueue(self, data: bytes) -> asyncio.Future[None]:
        """FIFO admission for best-effort fanout; future still means delivery."""
        self._trace(data)
        if self._writer is None:
            self._initialize_writer()
        assert self._writer is not None
        return self._writer.enqueue(data)

    def _revoke_transport(self) -> None:
        self.revoked = True

    async def close(self) -> None:
        """Revoke authority and settle every queued transport waiter."""
        self.revoked = True
        try:
            if self._writer is not None:
                await self._writer.aclose()
            else:
                await asyncio.wait_for(self.websocket.close(), timeout=1.0)
        except (ConnectionClosed, OSError, TimeoutError):
            pass


# Type alias for request handlers
RequestHandler = Callable[[IncomingRequest, ClientConnection], Awaitable[None]]
DisconnectHandler = Callable[[ClientConnection], Awaitable[None] | None]


class IPCServer:
    """
    WebSocket server for SwiftUI frontend communication.
    
    Usage:
        server = IPCServer()
        server.register_handler("prompt", handle_prompt)
        await server.start()
        # ... run until shutdown
        await server.stop()
    """
    
    DEFAULT_HOST = "127.0.0.1"
    DEFAULT_PORT = 8765
    MAX_INCOMING_BUFFER = 16 * 1_048_576
    # Timeout for client handshake/first request to prevent resource exhaustion
    HANDSHAKE_TIMEOUT = 10.0
    MAX_ORDINARY_HANDLERS = 8
    MAX_CONTROL_HANDLERS = 32
    HANDLER_TIMEOUT_SECONDS = 120.0
    CONTROL_METHODS = (
        _SlidingWindowRateLimiter.RUN_REPLY_METHODS
        | _SlidingWindowRateLimiter.OWNER_CONTROL_METHODS
        | frozenset({"cancel", "ipc.ack", "ping", "screen.capture_response",
                     "tool.execute_response", "computer.steer", "computer.feedback"})
    )
    
    def __init__(
        self,
        host: Optional[str] = None,
        port: Optional[int] = None,
        max_clients: int = 5,
        *,
        require_auth: bool = False,
        auth_token: str | None = None,
        required_protocol_version: str = PROTOCOL_VERSION,
    ):
        """
        Initializes the IPC server.
        
        Args:
            host: Interface to bind the WebSocket server to.
            port: TCP port to bind the WebSocket server to.
            max_clients: Maximum number of concurrent clients.
            require_auth: Whether to enforce auth.hello before any RPC method.
            auth_token: Shared auth token expected from the frontend.
            required_protocol_version: Required frontend protocol version.
        """
        self._host = (host or self.DEFAULT_HOST).strip() or self.DEFAULT_HOST
        if self._host == "localhost":
            self._host = "127.0.0.1"
        if self._host not in {"127.0.0.1", "::1"}:
            raise ValueError("The primary IPC listener must bind loopback; enable pairing in Settings")
        resolved_port = self.DEFAULT_PORT if port is None else int(port)
        if resolved_port < 0 or resolved_port > 65535:
            raise ValueError("WebSocket port must be between 0 and 65535")
        self._port = resolved_port
        self._max_clients = max_clients
        self._require_auth = require_auth
        self._auth_token = (auth_token or "").strip()
        self._required_protocol_version = required_protocol_version
        self._server: Optional[Server] = None
        self._clients: dict[str, ClientConnection] = {}
        self._handlers: dict[str, RequestHandler] = {}
        self._handler_tasks: dict[str, set[asyncio.Task[None]]] = {}
        self._extra_features: set[str] = set()
        self._disconnect_handler: Optional[DisconnectHandler] = None
        self._running = False
        self._shutdown_event = asyncio.Event()
        self._client_counter = 0
        self._trace_enabled = os.environ.get("AI_AGENT_DEBUG_PROTOCOL_TRACE", "0").strip() == "1"
        self._trace_path: Optional[Path] = None
        artifact_dir = os.environ.get("AI_AGENT_ARTIFACT_DIR")
        if self._trace_enabled and artifact_dir:
            artifact_path = Path(artifact_dir)
            artifact_path.mkdir(parents=True, exist_ok=True)
            self._trace_path = artifact_path / "protocol_trace.jsonl"
        if self._require_auth and not self._auth_token:
            raise ValueError(
                "IPC auth is required but no auth_token was configured."
            )
        self._rate_limiter = _SlidingWindowRateLimiter(
            max_requests=max(1, _safe_env_int("AI_AGENT_IPC_RATE_LIMIT", 30)),
            window_seconds=max(1, _safe_env_int("AI_AGENT_IPC_RATE_WINDOW", 10)),
        )
        # Auth rotation: one-time tokens issued per auth.hello success.
        self._active_rotation_tokens: dict[str, dict[str, object]] = {}
        self._rotation_token_ttl_seconds = 3600.0
        self._tls_enabled = False
        self._pairing_server: Server | None = None
        self._pairing_token: str | None = None
        self._pairing_generation = 0
        self._pairing_starting = False
        self._pairing_closers: set[asyncio.Task[None]] = set()
        self._pairing_endpoint: str | None = None
    
    @property
    def port(self) -> int:
        """The bound TCP port (the requested one until ``start``)."""
        return self._port

    @property
    def endpoint_url(self) -> str:
        """Returns the bound WebSocket endpoint URL."""
        scheme = "wss" if self._tls_enabled else "ws"
        host = f"[{self._host}]" if ":" in self._host else self._host
        return f"{scheme}://{host}:{self._port}"
    
    @property
    def pairing_enabled(self) -> bool:
        return self._pairing_server is not None and self._pairing_token is not None

    @property
    def pairing_endpoint_url(self) -> str | None:
        return self._pairing_endpoint if self.pairing_enabled else None

    async def enable_pairing(
        self, *, token: str, ssl_context: ssl.SSLContext | None,
        host: str = "0.0.0.0", port: int = 8766,
    ) -> None:
        """Open the optional TLS listener after the owner controller grants access.

        A separate listener leaves the local owner connection usable during revoke.
        No startup flag or environment variable invokes this operation.
        """
        if not self._require_auth or not self._running:
            raise ValueError("Pairing requires a running authenticated local server")
        if (not isinstance(ssl_context, ssl.SSLContext)
                or ssl_context.protocol != ssl.PROTOCOL_TLS_SERVER
                or ssl_context.minimum_version < ssl.TLSVersion.TLSv1_2):
            raise ValueError("Pairing requires a server TLS context with TLS 1.2 or later")
        if (not isinstance(token, str) or not re.fullmatch(r"[A-Za-z0-9_-]{32,256}", token)
                or hmac.compare_digest(token, self._auth_token)):
            raise ValueError("Pairing requires a separate strong credential")
        if self.pairing_enabled or self._pairing_starting:
            raise RuntimeError("Pairing listener is already active or starting")
        generation = self._pairing_generation
        self._pairing_starting = True
        listener: Server | None = None
        try:
            async def accept(websocket: ServerConnection) -> None:
                await self._handle_client(websocket, pairing_generation=generation)

            listener = await serve(
                accept, host, port, ssl=ssl_context, max_size=self.MAX_INCOMING_BUFFER,
                open_timeout=self.HANDSHAKE_TIMEOUT, close_timeout=1,
                start_serving=False,
            )
            if generation != self._pairing_generation or not self._running:
                raise RuntimeError("Pairing was revoked during startup")
            bound = listener.sockets[0].getsockname()
            bound_host = str(bound[0])
            if ":" in bound_host:
                bound_host = f"[{bound_host}]"
            self._pairing_endpoint = f"wss://{bound_host}:{int(bound[1])}"
            self._pairing_server = listener
            self._pairing_token = token
            await listener.start_serving()
            if generation != self._pairing_generation or not self._running:
                raise RuntimeError("Pairing was revoked during startup")
        except BaseException:
            if listener is not None:
                listener.close()
                self._track_pairing_close(listener)
            if generation == self._pairing_generation:
                self._pairing_server = None
                self._pairing_token = None
                self._pairing_endpoint = None
            raise
        finally:
            self._pairing_starting = False

    def _track_pairing_close(self, listener: Server) -> asyncio.Task[None]:
        task = asyncio.create_task(listener.wait_closed())
        self._pairing_closers.add(task)
        task.add_done_callback(self._pairing_closers.discard)
        return task

    async def disable_pairing(self) -> None:
        # Narrow first, before any await. Existing clients, pending handshakes and
        # rotation credentials all lose authority even if later cleanup times out.
        self._pairing_generation += 1
        self._pairing_token = None
        self._pairing_endpoint = None
        listener, self._pairing_server = self._pairing_server, None
        for client in list(self._clients.values()):
            if client.auth_realm == "pairing":
                client.authenticated = False
                client.revoked = True
                self._purge_rotation_tokens_for_client(client.address)
        if listener is not None:
            listener.close()
            task = self._track_pairing_close(listener)
            await asyncio.shield(task)

    def _realm_active(self, client: ClientConnection) -> bool:
        return (client.auth_realm == "local" or
                (self.pairing_enabled and client.pairing_generation == self._pairing_generation))

    @property
    def is_running(self) -> bool:
        """Returns whether the server is running."""
        return self._running
    
    @property
    def client_count(self) -> int:
        """Returns the number of connected clients."""
        return len(self._clients)
    
    def register_handler(self, method: str, handler: RequestHandler) -> None:
        """
        Registers a handler for a specific method.
        
        Args:
            method: The method name (e.g., "prompt", "cancel").
            handler: Async function to handle the request.
        """
        self._handlers[method] = handler
        logger.debug(f"Registered handler for method: {method}")
    
    def unregister_handler(self, method: str) -> None:
        """Unregisters a handler for a method."""
        self._handlers.pop(method, None)

    def advertise_feature(self, name: str) -> None:
        """Advertise an optional capability without adding an RPC or model tool."""
        if not isinstance(name, str) or not re.fullmatch(r"[a-z_]+(\.[a-z_]+)+", name):
            raise ValueError("Invalid IPC feature name")
        self._extra_features.add(name)

    def set_disconnect_handler(self, handler: Optional[DisconnectHandler]) -> None:
        """Register an optional callback invoked when a client disconnects."""
        self._disconnect_handler = handler

    def _generate_rotation_token(
        self, client_id: str, *, realm: str = "local", generation: int | None = None,
    ) -> str:
        """Generate a one-time rotation token for a client."""
        token = secrets.token_urlsafe(32)
        self._active_rotation_tokens[token] = {
            "client_id": client_id,
            "created_at": time.monotonic(),
            "realm": realm,
            "generation": generation,
        }
        return token

    def _consume_rotation_token(
        self, token: str, *, realm: str = "local", generation: int | None = None,
    ) -> str | None:
        """Consume a rotation token if valid and not expired.

        Returns the associated client_id on success, None otherwise.
        """
        entry = self._active_rotation_tokens.get(token)
        if (entry is None or entry.get("realm") != realm
                or entry.get("generation") != generation):
            return None
        self._active_rotation_tokens.pop(token, None)
        created_at = entry["created_at"]
        if not isinstance(created_at, (int, float)):
            return None
        elapsed = time.monotonic() - created_at
        if elapsed > self._rotation_token_ttl_seconds:
            logger.debug("Rotation token expired (%.1fs old)", elapsed)
            return None
        client_id = entry["client_id"]
        return client_id if isinstance(client_id, str) else None

    def _purge_rotation_tokens_for_client(self, client_id: str) -> None:
        """Remove all rotation tokens associated with a client."""
        to_remove = [
            tok for tok, entry in self._active_rotation_tokens.items()
            if entry.get("client_id") == client_id
        ]
        for tok in to_remove:
            self._active_rotation_tokens.pop(tok, None)

    def _auth_feature_list(self, *, local_owner: bool = True) -> list[str]:
        """Return feature names exposed for version/auth negotiation."""
        base_features = {
            "auth.hello",
            "ping",
            "version",
            "system.session_events",
            "system.notes_events",
            "system.memory_events",
        }
        base_features.update(self._handlers.keys())
        base_features.update(self._extra_features)
        if "shell.done" in self._handlers:
            from agent_host.contracts.types.computer_shell import SHELL_INSTALL_PROTECTION

            base_features.add(SHELL_INSTALL_PROTECTION)
        if not local_owner:
            base_features = {name for name in base_features if not name.startswith("pairing.")}
        return sorted(base_features)

    def _build_auth_success_payload(
        self, *, rotation_token: str | None = None, local_owner: bool = True,
    ) -> str:
        payload: dict[str, object] = {
            "authenticated": True,
            "protocol_version": self._required_protocol_version,
            "features": self._auth_feature_list(local_owner=local_owner),
        }
        if rotation_token is not None:
            payload["rotation_token"] = rotation_token
        return json.dumps(payload, ensure_ascii=False)

    @staticmethod
    def _is_allowed_ip(ip: str) -> bool:
        """Check if an IP is from a trusted subnet (Tailscale, localhost, or private)."""
        import ipaddress
        try:
            addr = ipaddress.ip_address(ip)
        except ValueError:
            return False

        # Localhost
        if addr.is_loopback:
            return True

        # Tailscale CGNAT range: 100.64.0.0/10
        tailscale_net = ipaddress.ip_network("100.64.0.0/10")
        if addr in tailscale_net:
            return True

        # RFC 1918 private ranges (LAN)
        if addr.is_private:
            return True

        return False

    def _build_ssl_context(self) -> ssl.SSLContext | None:
        """Build an SSL context from env-configured cert/key files.

        Returns None (plain ws://) when certs are not configured.
        Sets ``self._tls_enabled`` when TLS is active.
        """
        require_tls = os.environ.get("AI_AGENT_REQUIRE_TLS", "").strip().lower() in {
            "1",
            "true",
            "yes",
            "on",
        }
        cert_path = os.environ.get("AI_AGENT_TLS_CERT", "").strip()
        key_path = os.environ.get("AI_AGENT_TLS_KEY", "").strip()
        if not cert_path or not key_path:
            if require_tls:
                raise RuntimeError("AI_AGENT_REQUIRE_TLS is set but TLS cert/key env vars are missing.")
            return None
        cert_file = Path(cert_path).expanduser().resolve(strict=False)
        key_file = Path(key_path).expanduser().resolve(strict=False)
        if not cert_file.is_file():
            if require_tls:
                raise RuntimeError(f"Required TLS cert file not found: {cert_file}")
            logger.warning("TLS cert file not found: %s — falling back to plain ws://", cert_file)
            return None
        if not key_file.is_file():
            if require_tls:
                raise RuntimeError(f"Required TLS key file not found: {key_file}")
            logger.warning("TLS key file not found: %s — falling back to plain ws://", key_file)
            return None
        ctx = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
        ctx.minimum_version = ssl.TLSVersion.TLSv1_2
        # ATS-compatible Forward Secrecy cipher suites
        ctx.set_ciphers(
            "ECDHE+AESGCM:ECDHE+CHACHA20:DHE+AESGCM:DHE+CHACHA20"
        )
        ctx.load_cert_chain(str(cert_file), str(key_file))
        self._tls_enabled = True
        logger.info("TLS enabled with cert=%s", cert_file)
        return ctx

    async def start(self) -> None:
        """Starts the IPC server."""
        if self._running:
            logger.warning("Server is already running")
            return

        # Optional TLS for iOS ATS compliance; plain ws:// for local connections.
        ssl_context = self._build_ssl_context()

        self._server = await serve(
            self._handle_client,
            self._host,
            self._port,
            max_size=self.MAX_INCOMING_BUFFER,
            open_timeout=self.HANDSHAKE_TIMEOUT,
            ssl=ssl_context,
        )
        bound = self._server.sockets[0].getsockname()
        self._host = str(bound[0])
        self._port = int(bound[1])
        self._running = True
        self._shutdown_event.clear()

        logger.info("IPC Server started on %s", self.endpoint_url)
    
    async def stop(self) -> None:
        """Stops the IPC server and disconnects all clients."""
        if not self._running:
            return
        
        logger.info("Stopping IPC Server...")
        self._running = False
        await self.disable_pairing()
        if self._pairing_closers:
            await asyncio.gather(*tuple(self._pairing_closers), return_exceptions=True)

        # Close all client connections
        for client_id, client in list(self._clients.items()):
            try:
                await client.close()
            except Exception as e:
                logger.error(f"Error closing client {client_id}: {e}")
        
        self._clients.clear()
        self._active_rotation_tokens.clear()

        # Close the server
        if self._server:
            self._server.close()
            await self._server.wait_closed()
            self._server = None
        
        self._shutdown_event.set()
        logger.info("IPC Server stopped")
    
    async def wait_for_shutdown(self) -> None:
        """Waits until the server is shut down."""
        await self._shutdown_event.wait()
    
    async def serve_forever(self) -> None:
        """Runs the server until stopped."""
        if not self._server:
            await self.start()
        
        # Wait on the shutdown event instead of server.serve_forever()
        # This allows stop() to unblock this method cleanly.
        try:
            await self._shutdown_event.wait()
        except asyncio.CancelledError:
            pass
        finally:
            if self._running:
                await self.stop()

    def _trace_message(self, direction: str, client_id: str, payload: bytes) -> None:
        """Record only bounded, non-content protocol metadata."""
        if not self._trace_enabled or self._trace_path is None:
            return

        parsed: dict[str, Any] | None = None
        parse_status = "over_limit" if len(payload) > _TRACE_PARSE_MAX_BYTES else "invalid"
        if parse_status != "over_limit":
            try:
                candidate = json.loads(payload.decode("utf-8"))
                if isinstance(candidate, dict):
                    parsed = candidate
                    parse_status = "object"
            except (UnicodeDecodeError, ValueError, RecursionError):
                pass

        request_id = method = message_type = correlation_id = None
        if parsed is not None:
            request_id = _trace_identifier(parsed.get("id"))
            method = _trace_category(parsed.get("method"), _TRACE_METHODS)
            message_type = _trace_category(parsed.get("type"), _TRACE_TYPES)
            params = parsed.get("params")
            if isinstance(params, dict):
                correlation_id = _trace_identifier(params.get("correlation_id"))

        entry = {
            "timestamp": datetime.now(timezone.utc).isoformat(),
            "direction": direction,
            "client_id": client_id,
            "request_id": request_id,
            "method": method,
            "type": message_type,
            "correlation_id": correlation_id,
            "truncated": parse_status == "over_limit",
            "frame_bytes": len(payload),
            "json_object": parsed is not None,
            "parse_status": parse_status,
        }
        try:
            with self._trace_path.open("a", encoding="utf-8") as handle:
                handle.write(json.dumps(entry, ensure_ascii=True) + "\n")
        except OSError as exc:
            logger.warning("Protocol trace write failed: %s", exc)

    async def _handle_client(
        self,
        websocket: ServerConnection,
        *, pairing_generation: int | None = None,
    ) -> None:
        """Handles a new client connection with listener-owned authentication realm."""
        # Generate client ID with monotonic counter for uniqueness.
        self._client_counter += 1
        client_id = f"client-{self._client_counter}-{secrets.token_hex(4)}"

        address = websocket.remote_address
        client_ip = address[0] if isinstance(address, tuple) and address else ""
        try:
            loopback = ipaddress.ip_address(client_ip).is_loopback
        except ValueError:
            loopback = False
        paired = pairing_generation is not None
        if ((paired and (not self.pairing_enabled or pairing_generation != self._pairing_generation
                         or not self._is_allowed_ip(client_ip))) or (not paired and not loopback)):
            await websocket.close(code=1008, reason="Connection not allowed")
            return

        # Check max clients
        if len(self._clients) >= self._max_clients:
            logger.warning(f"Max clients reached, rejecting {client_id}")
            await websocket.close(code=1013, reason="Max clients reached")
            return
        
        # Create client connection
        client = ClientConnection(
            websocket=websocket,
            address=client_id,
            connected_at=asyncio.get_event_loop().time(),
            trace_outbound=lambda data: self._trace_message("out", client_id, data),
            authenticated=not self._require_auth,
            auth_realm="pairing" if paired else "local", peer_is_loopback=loopback,
            pairing_generation=pairing_generation,
        )
        self._clients[client_id] = client
        
        logger.info(f"Client connected: {client_id}")
        
        try:
            # Enforce handshake timeout for first request
            await asyncio.wait_for(
                self._process_client(client_id, client),
                timeout=None  # _process_client handles its own timeouts, but we could add global session limit here
            )
        except asyncio.CancelledError:
            logger.debug(f"Client {client_id} cancelled")
        except Exception as e:
            logger.error(f"Error handling client {client_id}: {e}")
        finally:
            # Revoke before cancellation: background senders lose authority now.
            client.revoked = True
            tasks = self._handler_tasks.pop(client_id, set())
            for task in tasks:
                task.cancel()
            if tasks:
                await asyncio.gather(*tasks, return_exceptions=True)
            self._rate_limiter.remove_client(client_id)
            self._purge_rotation_tokens_for_client(client_id)
            self._clients.pop(client_id, None)
            if self._disconnect_handler is not None:
                try:
                    maybe_awaitable = self._disconnect_handler(client)
                    if inspect.isawaitable(maybe_awaitable):
                        await maybe_awaitable
                except Exception as e:
                    logger.error(f"Disconnect handler failed for {client_id}: {e}")
            try:
                await client.close()
            except Exception:
                pass
            logger.info(f"Client disconnected: {client_id}")
    
    async def _process_client(
        self,
        client_id: str,
        client: ClientConnection,
    ) -> None:
        """Processes messages from a client."""
        auth_complete = not self._require_auth
        ordinary: set[asyncio.Task[None]] = set()
        control: set[asyncio.Task[None]] = set()
        owned = self._handler_tasks.setdefault(client_id, set())

        def respond(payload: bytes) -> bool:
            # Even refusal messages must not make the reader wait for a slow
            # socket: the following frame may be Stop or an approval answer.
            control.difference_update(task for task in tuple(control) if task.done())
            if len(control) >= self.MAX_CONTROL_HANDLERS:
                return False
            task = asyncio.create_task(self._send_control_response(client, payload),
                                       name="ipc-control-response")
            control.add(task)
            owned.add(task)
            task.add_done_callback(control.discard)
            task.add_done_callback(owned.discard)
            return True

        while self._running:
            try:
                timeout = self.HANDSHAKE_TIMEOUT if not auth_complete else 300.0
                incoming = await asyncio.wait_for(client.websocket.recv(), timeout=timeout)
                if incoming is None or not self._realm_active(client):
                    break

                if isinstance(incoming, bytes):
                    payload = incoming
                    try:
                        message = incoming.decode("utf-8")
                    except UnicodeDecodeError as exc:
                        logger.error("Invalid UTF-8 from %s: %s", client_id, exc)
                        await client.send(ErrorMessage.parse_error("global", "Invalid UTF-8 in request").to_bytes())
                        continue
                else:
                    message = incoming
                    payload = incoming.encode("utf-8")

                self._trace_message("in", client_id, payload)
                request_id = self._extract_request_id(message)
                try:
                    request = IncomingRequest.from_json(message)
                except json.JSONDecodeError as exc:
                    logger.error("Invalid JSON from %s during framing/auth: %s", client_id, exc)
                    await client.send(ErrorMessage.parse_error(request_id, str(exc)).to_bytes())
                    continue
                except ValueError as exc:
                    logger.error("Invalid request payload from %s during framing/auth: %s", client_id, exc)
                    await client.send(ErrorMessage.invalid_request(request_id, str(exc)).to_bytes())
                    continue

                if self._require_auth and not auth_complete:
                    if request.method != "auth.hello":
                        logger.warning("Rejecting unauthenticated method from %s: %s", client_id, request.method)
                        await client.send(
                            ErrorMessage.auth_required(request.id, "First request must be auth.hello").to_bytes()
                        )
                        break
                    auth_complete = await self._handle_auth_hello(client_id, client, request)
                    if not auth_complete:
                        break
                    client.authenticated = True
                    continue

                if not self._rate_limiter.check(client_id, request.method):
                    logger.warning("Rate limiting client %s for method %s", client_id, request.method)
                    _bucket, limit, window = self._rate_limiter.limits(request.method)
                    if not respond(ErrorMessage.rate_limited(
                        request.id, f"Exceeded {limit} requests per {window}s window",
                    ).to_bytes()):
                        await client.close()
                        break
                    continue

                lane = control if request.method in self.CONTROL_METHODS else ordinary
                limit = self.MAX_CONTROL_HANDLERS if lane is control else self.MAX_ORDINARY_HANDLERS
                # Finished callbacks may run on the next loop turn; completed work
                # must not cause a false busy response in the meantime.
                lane.difference_update(task for task in tuple(lane) if task.done())
                if len(lane) >= limit:
                    if lane is control:
                        # Never silently drop a Stop, approval or reverse reply.
                        await client.close()
                        break
                    if not respond(reason_error(request.id, "busy",
                                                "Too many active requests; retry later.").to_bytes()):
                        await client.close()
                        break
                    continue
                task = asyncio.create_task(
                    self._dispatch_message(client_id, client, message, lane is control),
                    name=f"ipc-handler:{request.method}",
                )
                lane.add(task)
                owned.add(task)
                task.add_done_callback(lane.discard)
                task.add_done_callback(owned.discard)
            except asyncio.TimeoutError:
                if self._require_auth and not auth_complete:
                    logger.warning("Authentication timeout for %s; closing connection", client_id)
                    try:
                        await client.send(
                            ErrorMessage.auth_required(
                                "global",
                                "Authentication handshake timed out",
                            ).to_bytes()
                        )
                    except (BrokenPipeError, ConnectionError, OSError):
                        logger.debug("Failed to send auth-timeout error to %s", client_id)
                    break
                # Keepalive timeout after auth: continue and wait for next frame.
                continue
            except ConnectionClosed:
                break
            except Exception as e:
                logger.error(f"Error reading from client {client_id}: {e}")
                break

    async def _send_control_response(self, client: ClientConnection, payload: bytes) -> None:
        token = control_delivery.set(True)
        try:
            await client.send(payload)
        except (ConnectionError, OSError):
            pass
        finally:
            control_delivery.reset(token)

    async def _dispatch_message(
        self, client_id: str, client: ClientConnection, message: str, control: bool,
    ) -> None:
        token = control_delivery.set(control)
        try:
            async with asyncio.timeout(self.HANDLER_TIMEOUT_SECONDS):
                await self._handle_message(client_id, client, message)
        except TimeoutError:
            try:
                await client.send(reason_error(self._extract_request_id(message), "busy",
                                               "Request deadline exceeded; retry later.").to_bytes())
            except (ConnectionError, OSError):
                pass
        except (ConnectionError, OSError):
            pass
        finally:
            control_delivery.reset(token)

    async def _handle_auth_hello(
        self,
        client_id: str,
        client: ClientConnection,
        request: IncomingRequest,
    ) -> bool:
        """Validate auth.hello request and emit explicit auth negotiation result."""
        if not self._realm_active(client):
            return False
        params = request.params
        client_name = params.get("client_name")
        client_pid = params.get("client_pid")
        protocol_version = params.get("protocol_version")
        auth_token = params.get("auth_token")

        if not isinstance(client_name, str) or not client_name.strip():
            await client.send(
                ErrorMessage.invalid_request(
                    request.id,
                    "auth.hello requires non-empty client_name",
                ).to_bytes()
            )
            return False
        if not isinstance(client_pid, int) or client_pid <= 0:
            await client.send(
                ErrorMessage.invalid_request(
                    request.id,
                    "auth.hello requires positive integer client_pid",
                ).to_bytes()
            )
            return False
        if not isinstance(protocol_version, str) or not protocol_version.strip():
            await client.send(
                ErrorMessage.invalid_request(
                    request.id,
                    "auth.hello requires protocol_version",
                ).to_bytes()
            )
            return False
        if protocol_version != self._required_protocol_version:
            await client.send(
                ErrorMessage.protocol_mismatch(
                    request.id,
                    (
                        f"Client protocol {protocol_version!r} is not supported; "
                        f"required {self._required_protocol_version!r}"
                    ),
                ).to_bytes()
            )
            return False
        # Dual-token validation: check rotation token first, then bootstrap.
        rotation_token_param = params.get("rotation_token")
        token_valid = False
        auth_method = "bootstrap"

        if isinstance(rotation_token_param, str) and rotation_token_param:
            consumed_client = self._consume_rotation_token(
                rotation_token_param, realm=client.auth_realm, generation=client.pairing_generation,
            )
            if consumed_client is not None:
                token_valid = True
                auth_method = "rotation"

        if not token_valid:
            if not isinstance(auth_token, str) or not auth_token:
                await client.send(
                    ErrorMessage.auth_failed(
                        request.id,
                        "Missing auth token",
                    ).to_bytes()
                )
                return False
            expected = self._pairing_token if client.auth_realm == "pairing" else self._auth_token
            if expected and hmac.compare_digest(auth_token.encode("utf-8"), expected.encode("utf-8")):
                token_valid = True

        if not token_valid:
            await client.send(
                ErrorMessage.auth_failed(
                    request.id,
                    "Invalid auth token",
                ).to_bytes()
            )
            return False

        # Auth succeeded — issue a fresh rotation token for reconnect.
        new_rotation_token = self._generate_rotation_token(
            client_id, realm=client.auth_realm, generation=client.pairing_generation,
        )

        await client.send(
            ResultMessage.create(
                request.id,
                self._build_auth_success_payload(
                    rotation_token=new_rotation_token,
                    local_owner=client.auth_realm == "local" and client.peer_is_loopback,
                ),
            ).to_bytes()
        )
        logger.info(
            "Client authenticated: %s (client_name=%s, client_pid=%s, method=%s)",
            client_id,
            client_name,
            client_pid,
            auth_method,
        )
        return self._realm_active(client)

    async def _handle_message(
        self,
        client_id: str,
        client: ClientConnection,
        message: str,
    ) -> None:
        """Handles a single message from a client."""
        request_id = self._extract_request_id(message)
        started = time.perf_counter()
        context_tokens = None
        method = None
        last_error_type: str | None = None
        last_error_message: str | None = None
        try:
            # Parse the message
            request = IncomingRequest.from_json(message)
            request_id = request.id
            method = request.method
            correlation_id = generate_correlation_id()
            correlation_value = request.params.get("correlation_id")
            if isinstance(correlation_value, str):
                trimmed = correlation_value.strip()
                if trimmed:
                    correlation_id = trimmed[:128]
            context_tokens = set_request_context(
                correlation_id=correlation_id,
                request_id=request_id,
                method=request.method,
            )
            logger.debug(f"Received request from {client_id}: method={request.method}")
            
            if request.method.startswith("pairing.") and not client.is_local_owner:
                await client.send(reason_error(request.id, "owner_auth_required",
                                               "Pairing is managed in the local Mac app.").to_bytes())
                return
            # Find handler
            handler = self._handlers.get(request.method)
            
            if handler is None:
                # Method not found
                error = ErrorMessage.method_not_found(request.id, request.method)
                await client.send(error.to_bytes())
                return
            
            # Execute handler
            await handler(request, client)
            
        except json.JSONDecodeError as e:
            last_error_type = type(e).__name__
            last_error_message = str(e)
            logger.error(f"Invalid JSON from {client_id}: {e}")
            error = ErrorMessage.parse_error(request_id, str(e))
            try:
                await client.send(error.to_bytes())
            except (BrokenPipeError, ConnectionError, OSError):
                logger.debug(f"Failed to send parse error to {client_id}")
        except ValueError as e:
            last_error_type = type(e).__name__
            last_error_message = str(e)
            logger.error(f"Invalid request from {client_id}: {e}")
            error = ErrorMessage.invalid_request(request_id, str(e))
            try:
                await client.send(error.to_bytes())
            except (BrokenPipeError, ConnectionError, OSError):
                logger.debug(f"Failed to send invalid-request error to {client_id}")
        except Exception as e:
            last_error_type = type(e).__name__
            last_error_message = str(e)
            logger.error(f"Error handling message from {client_id}: {e}")
            error = ErrorMessage.internal_error(
                request_id,
                _format_exception_message(e),
            )
            try:
                await client.send(error.to_bytes())
            except (BrokenPipeError, ConnectionError, OSError):
                logger.debug(f"Failed to send error response to {client_id}")
        finally:
            duration_ms = (time.perf_counter() - started) * 1000.0
            logger.info(
                "rpc_message_complete",
                extra={
                    "component": "ipc.server",
                    "request_id": request_id,
                    "method": method,
                    "duration_ms": round(duration_ms, 3),
                    "error_type": last_error_type,
                    "error_message": last_error_message,
                    "client_id": client_id,
                },
            )
            if context_tokens is not None:
                reset_request_context(context_tokens)

    def _extract_request_id(self, message: str) -> str:
        """Best-effort extraction of request id for correlation on parse failures."""
        try:
            parsed = json.loads(message)
            request_id = parsed.get("id")
            if isinstance(request_id, str) and request_id:
                return request_id
        except Exception:
            pass
        return "global"
    
    def enqueue_broadcast(self, message: bytes) -> None:
        """Admit best-effort fanout in global order without waiting on peers.

        No per-message background tasks are spawned. Each client writer owns its
        bounded queue, send deadline and disconnect; failures are observed here.
        """
        for client in tuple(self._clients.values()):
            if not client.authenticated:
                continue
            try:
                delivery = client.enqueue(message)
            except (ConnectionError, OSError):
                continue

            def completed(future: asyncio.Future[None], address: str = client.address) -> None:
                if not future.cancelled() and future.exception() is not None:
                    logger.warning("Best-effort broadcast failed for %s", address)

            delivery.add_done_callback(completed)

    async def broadcast(self, message: bytes) -> None:
        """Await a fanout when the caller needs transport settlement."""
        clients = [client for client in self._clients.values() if client.authenticated]
        async def send_one(client: ClientConnection) -> None:
            try:
                await client.send(message)
            except Exception as e:
                logger.error(f"Error broadcasting to {client.address}: {e}")
        await asyncio.gather(*(send_one(client) for client in clients))

    def create_streaming_handler(
        self,
        client: ClientConnection,
        request_id: str,
    ) -> StreamingHandler:
        """Creates a streaming handler for a client."""
        return StreamingHandler(
            send_func=client.send,
            request_id=request_id,
        )


class IPCServerManager:
    """
    Manager for IPC server lifecycle.
    
    Provides context manager support and integration with the main application.
    """
    
    def __init__(self, server: Optional[IPCServer] = None):
        """Initializes the manager."""
        self._server = server or IPCServer()
        self._task: Optional[asyncio.Task] = None
    
    @property
    def server(self) -> IPCServer:
        """Returns the managed server."""
        return self._server
    
    async def __aenter__(self) -> "IPCServerManager":
        """Starts the server."""
        await self._server.start()
        self._task = asyncio.create_task(self._run_server())
        return self
    
    async def __aexit__(self, exc_type, exc_val, exc_tb) -> None:
        """Stops the server."""
        await self._server.stop()
        if self._task:
            self._task.cancel()
            try:
                await self._task
            except asyncio.CancelledError:
                pass
    
    async def _run_server(self) -> None:
        """Background task running the server."""
        try:
            await self._server.serve_forever()
        except asyncio.CancelledError:
            pass
