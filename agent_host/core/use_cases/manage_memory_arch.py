"""UI-only IPC of the memory and execution architecture (Session 7).

``context.manifest {request_id}``: what a prompt's context held, by reason, what was left out
and why, and whether coverage was complete (counts and labels only; never the context text).
Replies are ``{"content": <JSON string>}``; errors carry ``data.reason``.
Wire: ``docs/memory-architecture/protocol.md``.
"""

from __future__ import annotations

import json
from collections.abc import Awaitable, Callable, Mapping
from typing import Any, Final

from agent_host.contracts.types.ipc_errors import RequestRefused, reason_error, refusal_error
from agent_host.contracts.types.ipc_messages import ResultMessage
from agent_host.core.knowledge.manifests import ManifestLog, manifest_wire

Handler = Callable[[Any, Any], Awaitable[None]]
_MAX_REQUEST_ID: Final = 160


class MemoryArchUseCases:
    def __init__(self, *, manifests: ManifestLog | None, flags: Any = None,
                 on_flag: Callable[[str, bool], None] | None = None) -> None:
        self._manifests = manifests
        self._flags, self._on_flag = flags, on_flag

    def handlers(self) -> dict[str, Handler]:
        table: dict[str, Callable[[Mapping[str, Any]], Awaitable[Any]]] = {
            "context.manifest": self._context_manifest}
        if self._flags is not None:
            table.update({"arch.flags": self._arch_flags, "arch.flags_set": self._arch_flags_set})
        return {name: self._wrap(method) for name, method in table.items()}

    async def _arch_flags(self, params: Mapping[str, Any]) -> dict[str, Any]:
        return {"flags": self._flags.snapshot()}

    async def _arch_flags_set(self, params: Mapping[str, Any]) -> dict[str, Any]:
        """Turning an optimization on or off never changes a permission, so it needs no owner
        authentication; the env can still force any of them off."""
        import asyncio

        name, value = params.get("name"), params.get("enabled")
        if not isinstance(name, str) or not isinstance(value, bool):
            raise ValueError("name (string) and enabled (bool) are required")
        await asyncio.to_thread(self._flags.set, name, value)
        if self._on_flag is not None:
            self._on_flag(name, value)
        return {"flags": self._flags.snapshot()}

    def _wrap(self, method: Callable[[Mapping[str, Any]], Awaitable[Any]]) -> Handler:
        async def handle(request: Any, client: Any) -> None:
            if not getattr(client, "is_local_owner", False):
                # UI-only: a paired device never reads what the agent's context held.
                await client.send(reason_error(request.id, "owner_auth_required",
                                               "Memory is managed in the Mac app.").to_bytes())
                return
            params: Mapping[str, Any] = request.params if isinstance(request.params, Mapping) \
                else {}
            try:
                body = await method(params)
            except RequestRefused as refused:
                await client.send(refusal_error(request.id, refused).to_bytes())
                return
            except ValueError as exc:
                await client.send(reason_error(request.id, "invalid_params",
                                               str(exc)[:200]).to_bytes())
                return
            await client.send(ResultMessage.create(request.id, json.dumps(body)).to_bytes())
        return handle

    async def _context_manifest(self, params: Mapping[str, Any]) -> dict[str, Any]:
        import asyncio

        request_id = params.get("request_id")
        if not isinstance(request_id, str) or not 0 < len(request_id) <= _MAX_REQUEST_ID:
            raise ValueError(f"request_id must be 1-{_MAX_REQUEST_ID} characters")
        if self._manifests is None:
            raise RequestRefused("store_unavailable", "Context records are unavailable.")
        manifest = await asyncio.to_thread(self._manifests.get_any_scope, request_id)
        if manifest is None:
            raise RequestRefused("not_found", "No context record for that request.")
        return {"request_id": request_id, "manifest": manifest_wire(manifest)}
