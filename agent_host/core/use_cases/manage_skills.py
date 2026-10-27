"""``skill.*`` IPC handlers (Session 2). Wire: ``docs/skills-inbox-protocol.md`` §1.

Thin: parse params strictly, call the ``SkillService`` off the event loop (it scans folders),
reply with a JSON string in ``result.content``, and broadcast ``skill``/``changed`` after any
change so every window refreshes its library.
"""

from __future__ import annotations

import base64
import binascii
import json
import logging
import re
from collections.abc import Awaitable, Callable, Mapping
from typing import Any

from agent_host.contracts.ports.client_connection import ClientConnectionPort as ClientConnection
from agent_host.contracts.ports.skills import (
    SkillChangedError, SkillFileError, SkillImportError, SkillNotFoundError,
)
from agent_host.contracts.types.ipc_errors import ErrorReason, reason_error
from agent_host.contracts.types.ipc_messages import IncomingRequest, ResultMessage
from agent_host.core.skills.service import SkillService

logger = logging.getLogger(__name__)

_WORKSPACE_ID = re.compile(r"^[A-Za-z0-9][A-Za-z0-9._-]{0,63}$")
_KEY = re.compile(r"^(global|project:[0-9a-f]{16}):[a-z0-9][a-z0-9-]{0,63}$")
MAX_ZIP_BASE64_CHARS = 11 * 1024 * 1024  # an 8 MB zip, base64-encoded
Broadcast = Callable[[str, str, dict[str, Any]], Awaitable[int]]


class _BadParams(ValueError):
    pass


class _NotOwner(PermissionError):
    pass


def _key(params: Mapping[str, Any]) -> str:
    key = params.get("key")
    if not isinstance(key, str) or not _KEY.fullmatch(key):
        raise _BadParams("Missing or invalid key")
    return key


def _workspace(params: Mapping[str, Any]) -> str | None:
    if "workspace_id" not in params or params["workspace_id"] is None:
        return None
    value = params["workspace_id"]
    if not isinstance(value, str) or not _WORKSPACE_ID.fullmatch(value):
        raise _BadParams("Invalid workspace_id")
    return value


class SkillUseCases:
    def __init__(self, *, service: SkillService, run_blocking: Callable[..., Awaitable[Any]],
                 timeout_seconds: float, broadcast: Broadcast | None = None) -> None:
        self._service = service
        self._run_blocking = run_blocking
        self._timeout = timeout_seconds
        self._broadcast = broadcast
        # staging id → the connection that previewed it (only it may confirm)
        self._staging_owner: dict[str, str] = {}

    async def _blocking(self, request: IncomingRequest, func: Callable[..., Any],
                        *args: Any) -> Any:
        return await self._run_blocking(label="skills.ipc", timeout_seconds=self._timeout,
                                        func=func, args=args, kwargs={},
                                        request_id=request.id, method=request.method)

    async def _reply(self, request: IncomingRequest, client: ClientConnection,
                     work: Callable[[], Awaitable[dict[str, Any]]],
                     changed: Callable[[dict[str, Any]], list[str]] | None = None) -> None:
        reason: ErrorReason
        if not getattr(client, "is_local_owner", False):
            # Like pairing.*: a paired device can't change what the agent is told.
            await client.send(reason_error(request.id, "owner_auth_required",
                                           "Skills are managed in the Mac app.").to_bytes())
            return
        try:
            payload = await work()
        except _NotOwner as exc:
            reason, message = "not_owner", str(exc)
        except _BadParams as exc:
            reason, message = "invalid_params", str(exc)
        except SkillNotFoundError as exc:
            reason, message = "not_found", str(exc)
        except SkillChangedError as exc:
            reason, message = "version_conflict", str(exc)
        except (SkillImportError, SkillFileError, ValueError) as exc:
            reason, message = "invalid_params", str(exc)
        except TimeoutError:
            reason, message = "busy", "The skill library is busy; try again."
        except Exception as exc:  # pragma: no cover - defensive transport guard
            logger.warning("skill IPC failed (%s)", type(exc).__name__)
            reason, message = "store_unavailable", "The skill library couldn't be read."
        else:
            await client.send(ResultMessage.create(request.id, json.dumps(payload)).to_bytes())
            if changed is not None and self._broadcast is not None:
                keys = changed(payload)
                if keys:
                    try:
                        await self._broadcast("skill", "changed", {"keys": keys})
                    except Exception as exc:  # pragma: no cover - a refresh hint only
                        logger.warning("skill broadcast failed (%s)", type(exc).__name__)
            return
        if message.startswith("That import expired"):
            reason = "expired"
        await client.send(reason_error(request.id, reason, message).to_bytes())

    @staticmethod
    def _skill_key(payload: dict[str, Any]) -> list[str]:
        return [payload["skill"]["key"]]

    async def handle_list(self, request: IncomingRequest, client: ClientConnection) -> None:
        async def work() -> dict[str, Any]:
            _workspace(request.params)
            entries = await self._blocking(request, self._service.entries)
            return {"skills": [entry.to_wire() for entry in entries]}
        await self._reply(request, client, work)

    async def handle_get(self, request: IncomingRequest, client: ClientConnection) -> None:
        async def work() -> dict[str, Any]:
            return await self._blocking(request, self._service.review, _key(request.params))
        await self._reply(request, client, work)

    async def handle_set_enabled(self, request: IncomingRequest,
                                 client: ClientConnection) -> None:
        async def work() -> dict[str, Any]:
            enabled = request.params.get("enabled")
            if not isinstance(enabled, bool):
                raise _BadParams("enabled must be true or false")
            key, workspace = _key(request.params), _workspace(request.params)
            entry = await self._blocking(request, self._service.set_enabled, key, enabled,
                                         workspace)
            return {"skill": entry.to_wire()}
        await self._reply(request, client, work, self._skill_key)

    async def handle_decide(self, request: IncomingRequest, client: ClientConnection) -> None:
        async def work() -> dict[str, Any]:
            decision = request.params.get("decision")
            content_hash = request.params.get("content_hash")
            if decision not in ("approve", "deny") or not isinstance(content_hash, str):
                raise _BadParams('decision must be "approve" or "deny", with the content_hash')
            entry = await self._blocking(request, self._service.decide, _key(request.params),
                                         content_hash, decision == "approve")
            return {"skill": entry.to_wire()}
        await self._reply(request, client, work, self._skill_key)

    async def handle_import_preview(self, request: IncomingRequest,
                                    client: ClientConnection) -> None:
        async def work() -> dict[str, Any]:
            source = request.params.get("source")
            if not isinstance(source, Mapping):
                raise _BadParams("source must be an object")
            if source.get("kind") == "github" and isinstance(source.get("url"), str):
                return self._own(await self._service.import_preview(github_url=source["url"]),
                                 client)
            raw = source.get("data_base64")
            if source.get("kind") != "zip" or not isinstance(raw, str):
                raise _BadParams('source must be {"kind": "github", "url"} or '
                                 '{"kind": "zip", "data_base64"}')
            if len(raw) > MAX_ZIP_BASE64_CHARS:
                raise _BadParams("That zip is larger than 8 MB.")
            try:
                data = base64.b64decode(raw, validate=True)
            except (binascii.Error, ValueError):
                raise _BadParams("data_base64 isn't valid base64") from None
            return self._own(await self._service.import_preview(zip_data=data), client)
        await self._reply(request, client, work)

    def _own(self, preview: dict[str, Any], client: ClientConnection) -> dict[str, Any]:
        self._staging_owner[preview["staging_id"]] = str(getattr(client, "address", ""))
        while len(self._staging_owner) > 16:
            self._staging_owner.pop(next(iter(self._staging_owner)))
        return preview

    async def handle_import_confirm(self, request: IncomingRequest,
                                    client: ClientConnection) -> None:
        async def work() -> dict[str, Any]:
            staging_id = request.params.get("staging_id")
            replace = request.params.get("replace", False)
            if not isinstance(staging_id, str) or not isinstance(replace, bool):
                raise _BadParams("staging_id is required; replace must be true or false")
            owner = self._staging_owner.get(staging_id)
            if owner is not None and owner != str(getattr(client, "address", "")):
                raise _NotOwner("That import was started in another window.")
            entry = await self._blocking(request, self._service.import_confirm, staging_id,
                                         replace)
            self._staging_owner.pop(staging_id, None)
            return {"skill": entry.to_wire()}
        await self._reply(request, client, work, self._skill_key)

    async def handle_export(self, request: IncomingRequest, client: ClientConnection) -> None:
        async def work() -> dict[str, Any]:
            filename, data = await self._blocking(request, self._service.export,
                                                  _key(request.params))
            return {"filename": filename, "data_base64": base64.b64encode(data).decode("ascii")}
        await self._reply(request, client, work)

    async def handle_remove(self, request: IncomingRequest, client: ClientConnection) -> None:
        key_holder: list[str] = []

        async def work() -> dict[str, Any]:
            key = _key(request.params)
            key_holder.append(key)
            await self._blocking(request, self._service.remove, key)
            return {"removed": True}
        await self._reply(request, client, work, lambda _payload: key_holder)


SKILL_METHODS: tuple[str, ...] = (
    "skill.list", "skill.get", "skill.set_enabled", "skill.decide", "skill.import_preview",
    "skill.import_confirm", "skill.export", "skill.remove",
)
