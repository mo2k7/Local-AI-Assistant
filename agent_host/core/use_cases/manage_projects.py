"""`project.*` IPC (Projects, Session 4; docs/projects-protocol.md).

Owner-only, like `skill.*`: a paired device can't change what the agent is told in a project.
Every change broadcasts `project.changed {project_id}` (ids only) so every window refreshes.
"""

from __future__ import annotations

import json
import logging
from collections.abc import Awaitable, Callable, Mapping
from typing import Any

from agent_host.contracts.ports.client_connection import ClientConnectionPort as ClientConnection
from agent_host.contracts.ports.projects import ProjectNotFoundError, ProjectStorePort
from agent_host.contracts.types.ipc_errors import reason_error
from agent_host.contracts.types.ipc_messages import IncomingRequest, ResultMessage
from agent_host.contracts.types.projects import Project, ProjectInstructions

logger = logging.getLogger(__name__)

PROJECT_METHODS: tuple[str, ...] = (
    "project.list", "project.create", "project.rename", "project.set_instructions",
    "project.instructions_history", "project.trash", "project.restore",
)


def project_view(project: Project) -> dict[str, Any]:
    return {
        "project_id": project.project_id, "name": project.name, "created_ms": project.created_ms,
        "updated_ms": project.updated_ms, "trashed_ms": project.trashed_ms,
        "instructions": _instructions_view(project.instructions) if project.instructions else None,
    }


def _instructions_view(instructions: ProjectInstructions) -> dict[str, Any]:
    return {"text": instructions.text, "version": instructions.version, "saved_ms": instructions.saved_ms}


class _BadParams(ValueError):
    pass


class ProjectUseCases:
    def __init__(self, *, store: ProjectStorePort, run_blocking: Callable[..., Awaitable[Any]],
                 timeout_seconds: float,
                 broadcast: Callable[[str, str, Mapping[str, Any]], Awaitable[Any]] | None = None) -> None:
        self._store, self._run_blocking, self._timeout = store, run_blocking, timeout_seconds
        self._broadcast = broadcast

    async def _reply(self, request: IncomingRequest, client: ClientConnection,
                     work: Callable[[], Any], *, changed: bool = True) -> None:
        if not getattr(client, "is_local_owner", False):
            await client.send(reason_error(request.id, "owner_auth_required",
                                           "Projects are managed in the Mac app.").to_bytes())
            return
        try:
            result = await self._run_blocking(label="projects.ipc", timeout_seconds=self._timeout, func=work,
                                              args=(), kwargs={}, request_id=request.id, method=request.method)
        except (_BadParams, ValueError) as exc:
            await client.send(reason_error(request.id, "invalid_params", str(exc)).to_bytes())
            return
        except ProjectNotFoundError as exc:
            await client.send(reason_error(request.id, "not_found", f"No project {exc}").to_bytes())
            return
        except OSError:
            await client.send(reason_error(request.id, "store_unavailable", "The projects couldn't be saved").to_bytes())
            return
        await client.send(ResultMessage.create(request.id, json.dumps(result)).to_bytes())
        project_id = result.get("project", {}).get("project_id") if isinstance(result, dict) else None
        if changed and self._broadcast is not None and project_id:
            try:
                await self._broadcast("project", "changed", {"project_id": project_id})
            except Exception as exc:  # pragma: no cover - a refresh hint only
                logger.warning("project broadcast failed (%s)", type(exc).__name__)

    @staticmethod
    def _id(params: Mapping[str, Any]) -> str:
        value = params.get("project_id")
        if not isinstance(value, str):
            raise _BadParams("project_id is required")
        return value

    @staticmethod
    def _text(params: Mapping[str, Any], key: str) -> str:
        value = params.get(key)
        if not isinstance(value, str):
            raise _BadParams(f"{key} must be a string")
        return value

    async def handle_list(self, request: IncomingRequest, client: ClientConnection) -> None:
        include = request.params.get("include_trashed") is True
        await self._reply(request, client, lambda: {
            "projects": [project_view(p) for p in self._store.list_projects(include_trashed=include)]},
            changed=False)

    async def handle_create(self, request: IncomingRequest, client: ClientConnection) -> None:
        params = request.params
        await self._reply(request, client, lambda: {"project": project_view(
            self._store.create(project_id=self._id(params), name=self._text(params, "name")))})

    async def handle_rename(self, request: IncomingRequest, client: ClientConnection) -> None:
        params = request.params
        await self._reply(request, client, lambda: {"project": project_view(
            self._store.rename(self._id(params), self._text(params, "name")))})

    async def handle_set_instructions(self, request: IncomingRequest, client: ClientConnection) -> None:
        params = request.params
        await self._reply(request, client, lambda: {"project": project_view(
            self._store.set_instructions(self._id(params), self._text(params, "text")))})

    async def handle_instructions_history(self, request: IncomingRequest, client: ClientConnection) -> None:
        params = request.params
        await self._reply(request, client, lambda: {"versions": [
            _instructions_view(v) for v in self._store.instructions_history(self._id(params))]}, changed=False)

    async def handle_trash(self, request: IncomingRequest, client: ClientConnection) -> None:
        params = request.params
        await self._reply(request, client, lambda: {"project": project_view(self._store.trash(self._id(params)))})

    async def handle_restore(self, request: IncomingRequest, client: ClientConnection) -> None:
        params = request.params
        await self._reply(request, client, lambda: {"project": project_view(self._store.restore(self._id(params)))})
