"""Backend RPC handlers for the shell (docs/shell-protocol.md).

App → backend messages for a run (``shell.output``, ``shell.done``, ``shell.stop``,
``shell.jobs``) are acknowledged with ``"ok"`` whether or not they matched a waiting run:
a late, duplicate or foreign message is dropped silently, as computer use does. The
Settings RPCs (``shell.allow_list``, ``shell.allow_remove``, Rulings 3/13) read and revoke
the exact-command allow list; nothing over IPC can add to it.
"""

from __future__ import annotations

import asyncio
import json
import logging
from collections.abc import Awaitable, Callable
from typing import Any

from agent_host.adapters.tools.shell.session_client import ShellSessionClient
from agent_host.contracts.types.ipc_messages import ErrorMessage, ResultMessage

logger = logging.getLogger(__name__)

_MAX_COMMAND_CHARS = 8_000


def _params(request: Any) -> dict[str, Any]:
    params = getattr(request, "params", None)
    return params if isinstance(params, dict) else {}


class ShellIPCHandlers:
    def __init__(self, client: ShellSessionClient, allow_store: Any | None) -> None:
        self._client = client
        self._allow_store = allow_store
        self._tasks: set[asyncio.Task[None]] = set()

    # ------------------------------------------------------------------ run messages

    async def _ack(self, request: Any, client: Any) -> None:
        await client.send(ResultMessage.create(request.id, "ok").to_bytes())

    async def handle_output(self, request: Any, client: Any) -> None:
        self._client.handle_output(str(getattr(client, "address", "")), _params(request))
        await self._ack(request, client)

    async def handle_done(self, request: Any, client: Any) -> None:
        self._client.handle_done(str(getattr(client, "address", "")), _params(request))
        await self._ack(request, client)

    async def handle_app_stop(self, request: Any, client: Any) -> None:
        self._client.handle_app_stop(str(getattr(client, "address", "")), _params(request))
        await self._ack(request, client)

    async def handle_jobs(self, request: Any, client: Any) -> None:
        """Preserve connection-scoped running/exit/signal metadata; never log job text."""
        self._client.handle_jobs(str(getattr(client, "address", "")), _params(request))
        await self._ack(request, client)

    # ------------------------------------------------------------------ allow list

    async def handle_allow_list(self, request: Any, client: Any) -> None:
        commands = self._allow_store.list() if self._allow_store is not None else []
        await client.send(
            ResultMessage.create(request.id, json.dumps({"commands": commands})).to_bytes()
        )

    async def handle_allow_remove(self, request: Any, client: Any) -> None:
        command = _params(request).get("command")
        if not isinstance(command, str) or not command or len(command) > _MAX_COMMAND_CHARS:
            await client.send(
                ErrorMessage.invalid_request(request.id, "command must be a string").to_bytes()
            )
            return
        if self._allow_store is None:
            await client.send(ErrorMessage.invalid_request(
                request.id, "The shell allow list is not available").to_bytes())
            return
        try:
            self._allow_store.remove(command)
        except Exception as exc:
            logger.warning("shell allow list: remove failed: %s", exc)
            await client.send(ErrorMessage.invalid_request(
                request.id, "The shell allow list could not be saved").to_bytes())
            return
        payload = {"removed": True, "commands": self._allow_store.list()}
        await client.send(ResultMessage.create(request.id, json.dumps(payload)).to_bytes())

    # ------------------------------------------------------------------ lifecycle

    def on_session_deleted(self, event: Any) -> None:
        """Event-bus subscriber for ``session.deleted``: the chat ended (``shell.end``)."""
        payload = getattr(event, "payload", None)
        session_id = payload.get("session_id") if isinstance(payload, dict) else None
        if not isinstance(session_id, str) or not session_id:
            return
        try:
            task = asyncio.get_running_loop().create_task(self._client.end_session(session_id))
        except RuntimeError:  # no loop (sync caller): nothing is waiting on this session
            return
        self._tasks.add(task)
        task.add_done_callback(self._tasks.discard)

    def wrap_disconnect(
        self, inner: Callable[[Any], Awaitable[None] | None] | None
    ) -> Callable[[Any], Awaitable[None]]:
        """A disconnect handler that forgets the connection's shells, then runs ``inner``."""

        async def on_disconnect(client: Any) -> None:
            self._client.forget_client(str(getattr(client, "address", "")))
            if inner is not None:
                result = inner(client)
                if asyncio.iscoroutine(result) or isinstance(result, asyncio.Future):
                    await result

        return on_disconnect
