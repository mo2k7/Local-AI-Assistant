"""``access.get`` / ``access.list`` / ``access.set`` and the ``access.changed`` event.

UI-only (D-21): these are app RPCs on the authenticated connection; no tool exposes them,
so the model can never change a mode. Tightening is instant. Loosening (toward Full)
needs the owner's authentication for exactly this request (the same claim ``tool.confirm``
carries: ``owner_authenticated`` today, the signed ``owner_auth`` envelope in Phase 8),
and it is audited before the mode changes. A project folder rides along on ``access.set``
from the UI only and must be one of the granted folders (or inside one).
"""

from __future__ import annotations

import json
import os
from collections.abc import Awaitable, Callable, Sequence
from pathlib import Path
from typing import Any

from agent_host.adapters.access.store import AccessStateStore
from agent_host.contracts.ports.access import GENERAL_WORKSPACE_ID, is_workspace_id
from agent_host.contracts.ports.owner_auth import (
    OwnerAuthClaim, OwnerAuthVerifier, owner_auth_error_reason,
)
from agent_host.contracts.types.agent_environment import AccessMode
from agent_host.contracts.types.ipc_errors import reason_error
from agent_host.contracts.types.ipc_messages import ResultMessage, SystemMessage


def _params(request: Any) -> dict[str, Any]:
    params = getattr(request, "params", None)
    return params if isinstance(params, dict) else {}


class AccessIPCHandlers:
    def __init__(self, store: AccessStateStore, verifier: OwnerAuthVerifier, *,
                 audit: Callable[[str, dict[str, Any]], None],
                 broadcast: Callable[[bytes], Awaitable[None]] | None,
                 granted_roots: Callable[[], Sequence[Path]]) -> None:
        self._store = store
        self._verifier = verifier
        self._audit = audit
        self._broadcast = broadcast
        self._granted = granted_roots

    async def handle_get(self, request: Any, client: Any) -> None:
        workspace = _params(request).get("workspace_id", GENERAL_WORKSPACE_ID)
        if not is_workspace_id(workspace):
            await client.send(reason_error(request.id, "invalid_params",
                                           "workspace_id must be 1-64 of A-Z a-z 0-9 . _ -").to_bytes())
            return
        await self._reply(request, client, self._store.view(workspace))

    async def handle_list(self, request: Any, client: Any) -> None:
        await self._reply(request, client, {"modes": self._store.views()})

    async def handle_set(self, request: Any, client: Any) -> None:
        params = _params(request)
        raw_workspace, raw_mode, folder = params.get("workspace_id"), params.get("mode"), params.get("folder")
        if not isinstance(raw_workspace, str) or not is_workspace_id(raw_workspace):
            await self._refuse(request, client, "invalid_params", "workspace_id is invalid")
            return
        workspace: str = raw_workspace
        try:
            mode = AccessMode(str(raw_mode))
        except ValueError:
            await self._refuse(request, client, "invalid_params", "mode must be read_only, edit or full")
            return
        if folder is not None:
            problem = self._folder_problem(workspace, folder)
            if problem is not None:
                await self._refuse(request, client, "outside_ceiling" if "granted" in problem
                                   else "invalid_params", problem)
                return
            folder = os.path.realpath(folder)
        before = self._store.effective(workspace)
        auth_fields: dict[str, object] = {"owner_authenticated": False}
        if self._store.is_loosening(workspace, mode):
            claim = OwnerAuthClaim.from_params(str(getattr(client, "address", "")), params)
            try:
                result = self._verifier.verify("access.set", params, claim)
            except Exception:  # noqa: BLE001 - a verifier must not raise; treat as invalid
                await self._refuse(request, client, "owner_auth_invalid", "Couldn't verify the owner")
                return
            if not result.verified:
                reason = owner_auth_error_reason(result) or "owner_auth_required"
                await self._refuse(request, client, reason,
                                   "Loosening access needs the owner's Touch ID or password")
                return
            auth_fields = result.audit_fields()
        try:  # audit before act: nothing changes without its record
            self._audit("access.changed", {"workspace_id": workspace, "from": before.value,
                                           "to": mode.value, **auth_fields})
        except Exception:  # noqa: BLE001
            await self._refuse(request, client, "store_unavailable", "The audit log is unavailable")
            return
        try:
            view = self._store.set(workspace, mode, folder)
        except Exception:  # noqa: BLE001
            await self._refuse(request, client, "store_unavailable", "The access modes couldn't be saved")
            return
        await self._reply(request, client, view)
        if self._broadcast is not None:
            event = SystemMessage.lifecycle_event(request.id, domain="access", action="changed",
                                                  payload={"workspace_id": workspace,
                                                           "mode": view["mode"]})
            await self._broadcast(event.to_bytes())

    def _folder_problem(self, workspace: str, folder: object) -> str | None:
        if workspace == GENERAL_WORKSPACE_ID:
            return "the general workspace has no folder"
        if not isinstance(folder, str) or not folder.startswith("/") or "\x00" in folder \
                or len(folder) > 4096:
            return "folder must be an absolute path"
        real = os.path.realpath(folder)
        if not os.path.isdir(real):
            return "folder must be an existing folder"
        for root in self._granted():
            granted = os.path.realpath(root)
            if real == granted or real.startswith(granted.rstrip("/") + "/"):
                return None
        return "folder must be a granted folder (grant it first)"

    async def _reply(self, request: Any, client: Any, body: dict[str, Any]) -> None:
        await client.send(ResultMessage.create(request.id, json.dumps(body)).to_bytes())

    async def _refuse(self, request: Any, client: Any, reason: Any, message: str) -> None:
        await client.send(reason_error(request.id, reason, message).to_bytes())
