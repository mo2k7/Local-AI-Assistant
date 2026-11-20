"""``run.background`` and ``inbox.*`` IPC handlers (Session 2). Wire:
``docs/skills-inbox-protocol.md`` §2.

Only the Mac app's own local connection may call them (like ``pairing.*``). Inbox changes go
to every window as ordered ``inbox`` lifecycle broadcasts. Approvals are answered with the
existing ``tool.confirm`` (``request_id`` = the card's ``approval_id``), never here.
"""

from __future__ import annotations

import json
import logging
from collections.abc import Awaitable, Callable
from typing import Any

from agent_host.contracts.ports.client_connection import ClientConnectionPort as ClientConnection
from agent_host.contracts.ports.runs import RunEndedError, RunNotFoundError
from agent_host.contracts.types.inbox import InboxChange
from agent_host.contracts.types.ipc_errors import ErrorReason, reason_error
from agent_host.contracts.types.ipc_messages import IncomingRequest, ResultMessage
from agent_host.contracts.types.runs import RunId, is_run_id
from agent_host.core.background.inbox import running_entry
from agent_host.core.background.service import BackgroundService, InboxItemGone

logger = logging.getLogger(__name__)

Broadcast = Callable[[str, str, dict[str, Any]], Awaitable[int]]
Handler = Callable[[IncomingRequest, ClientConnection], Awaitable[None]]
BACKGROUND_METHODS: tuple[str, ...] = ("run.background", "inbox.list", "inbox.act",
                                       "inbox.quit")
_ACTIONS = frozenset({"answer", "dismiss", "run_again", "resume"})


class _BadParams(ValueError):
    pass


class BackgroundUseCases:
    def __init__(self, *, service: BackgroundService | None,
                 broadcast: Broadcast | None = None) -> None:
        self._service = service
        self._broadcast = broadcast

    def handlers(self) -> dict[str, Handler]:
        return {"run.background": self.handle_run_background,
                "inbox.list": self.handle_inbox_list, "inbox.act": self.handle_inbox_act,
                "inbox.quit": self.handle_inbox_quit}

    # ---- publishing -------------------------------------------------------------------

    def _counts(self) -> dict[str, int]:
        service = self._service
        if service is None:
            return {"open_count": 0, "running_background": 0}
        return {"open_count": service.open_count(),
                "running_background": service.running_background()}

    async def publish_running(self) -> None:
        """The running background tasks changed (one moved to or from the background, or a
        run resumed): no item did, so a counts-only hint tells every window to reload."""
        if self._broadcast is None:
            return
        try:
            await self._broadcast("inbox", "running", self._counts())
        except Exception as exc:  # pragma: no cover - a refresh hint only
            logger.warning("inbox broadcast failed (%s)", type(exc).__name__)

    async def publish(self, changes: list[InboxChange]) -> None:
        if self._broadcast is None:
            return
        for change in changes:
            # Broadcasts reach every connection (paired devices too): a refresh hint without
            # card content; the app reloads with the owner-only inbox.list.
            payload: dict[str, Any] = (
                {"id": change.item.id, "kind": change.item.kind.value}
                if change.action == "upsert" else {"id": change.item.id})
            try:
                await self._broadcast("inbox", change.action, {**payload, **self._counts()})
            except Exception as exc:  # pragma: no cover - a refresh hint only
                logger.warning("inbox broadcast failed (%s)", type(exc).__name__)

    # ---- requests ---------------------------------------------------------------------

    async def _reply(self, request: IncomingRequest, client: ClientConnection,
                     work: Callable[[BackgroundService], Awaitable[dict[str, Any]]]) -> None:
        reason: ErrorReason
        if not getattr(client, "is_local_owner", False):
            await client.send(reason_error(request.id, "owner_auth_required",
                                           "Background tasks are managed in the Mac app.")
                              .to_bytes())
            return
        service = self._service
        if service is None:
            await client.send(reason_error(request.id, "capability_missing",
                                           "Background tasks need the run engine.").to_bytes())
            return
        service.remember_client(client)
        await service.ready()  # the Inbox answers once it restored the saved state
        try:
            payload = await work(service)
        except _BadParams as exc:
            reason, message = "invalid_params", str(exc)
        except RunNotFoundError:
            reason, message = "not_found", "No task has that id."
        except (RunEndedError, InboxItemGone) as exc:
            reason = "expired"
            message = str(exc) if isinstance(exc, InboxItemGone) else "That task already ended."
        except ValueError as exc:
            reason, message = "invalid_params", str(exc)
        except Exception as exc:  # pragma: no cover - defensive transport guard
            logger.warning("background IPC failed (%s)", type(exc).__name__)
            reason, message = "store_unavailable", "The Inbox couldn't be updated."
        else:
            await client.send(ResultMessage.create(request.id, json.dumps(payload)).to_bytes())
            return
        await client.send(reason_error(request.id, reason, message).to_bytes())

    async def handle_run_background(self, request: IncomingRequest,
                                    client: ClientConnection) -> None:
        async def work(service: BackgroundService) -> dict[str, Any]:
            run_id, on = request.params.get("id"), request.params.get("on", True)
            if not is_run_id(run_id):
                raise _BadParams("id must be a run id")
            if not isinstance(on, bool):
                raise _BadParams("on must be true or false")
            snapshot = await service.set_background(RunId(str(run_id)), on, client)
            return {"run": snapshot.to_wire()}
        await self._reply(request, client, work)

    async def handle_inbox_list(self, request: IncomingRequest,
                                client: ClientConnection) -> None:
        async def work(service: BackgroundService) -> dict[str, Any]:
            return {"items": [item.to_wire() for item in service.items()],
                    "running": [{**running_entry(run), "note": service.note_for(run.id)}
                                for run in service.running_tasks()],
                    **self._counts()}
        await self._reply(request, client, work)

    async def handle_inbox_act(self, request: IncomingRequest, client: ClientConnection) -> None:
        async def work(service: BackgroundService) -> dict[str, Any]:
            item_id, action = request.params.get("id"), request.params.get("action")
            choice = request.params.get("choice")
            if not isinstance(item_id, str) or action not in _ACTIONS:
                raise _BadParams('id is required; action must be "answer", "dismiss", '
                                 '"run_again" or "resume"')
            if choice is not None and not isinstance(choice, str):
                raise _BadParams("choice must be a string")
            return await service.act(item_id, str(action), choice, client)
        await self._reply(request, client, work)

    async def handle_inbox_quit(self, request: IncomingRequest,
                                client: ClientConnection) -> None:
        """The owner chose Quit while background tasks ran: they never resume on their own
        (protocol §2.1). Answers once the mark is saved; the app quits after it."""
        async def work(service: BackgroundService) -> dict[str, Any]:
            return {"ok": True, "marked": await service.owner_quit()}
        await self._reply(request, client, work)
