"""``access.get`` / ``access.list`` / ``access.set`` / ``access.add_folder`` /
``access.remove_folder`` / ``access.set_folder`` and the ``access.changed`` event.

UI-only (D-21): these are app RPCs on the authenticated connection; no tool exposes them,
so the model can never change a mode or a folder. Tightening is instant: a stricter mode,
removing a folder, marking one Read Only. Loosening needs the owner's authentication for
exactly this request (the same claim ``tool.confirm`` carries: ``owner_authenticated``
today, the signed ``owner_auth`` envelope in Phase 8): a looser mode, adding a folder,
clearing a folder's Read Only. Every change is audited before it happens. A folder must
exist, sit inside a granted folder, never be (or hold) an always-blocked location, and
belong to no other workspace (the same, inside, or holding one of its folders).
"""

from __future__ import annotations

import json
import os
from collections.abc import Awaitable, Callable, Sequence
from pathlib import Path
from typing import Any

from agent_host.adapters.access.store import AccessStateStore, FolderInUse
from agent_host.contracts.ports.access import GENERAL_WORKSPACE_ID, MAX_WORKSPACE_FOLDERS, is_workspace_id
from agent_host.contracts.ports.owner_auth import (
    OwnerAuthClaim, OwnerAuthVerifier, owner_auth_error_reason,
)
from agent_host.contracts.ports.roots import BlockedSet
from agent_host.contracts.types.agent_environment import AccessMode
from agent_host.contracts.types.ipc_errors import ErrorReason, reason_error
from agent_host.contracts.types.ipc_messages import ResultMessage, SystemMessage


def _params(request: Any) -> dict[str, Any]:
    params = getattr(request, "params", None)
    return params if isinstance(params, dict) else {}


class _Refusal(Exception):
    def __init__(self, reason: ErrorReason, message: str, **extra: Any) -> None:
        super().__init__(message)
        self.reason, self.message, self.extra = reason, message, extra


class AccessIPCHandlers:
    def __init__(self, store: AccessStateStore, verifier: OwnerAuthVerifier, *,
                 audit: Callable[[str, dict[str, Any]], None],
                 broadcast: Callable[[bytes], Awaitable[None]] | None,
                 granted_roots: Callable[[], Sequence[Path]],
                 blocked: Callable[[], BlockedSet | None] = lambda: None) -> None:
        self._store = store
        self._verifier = verifier
        self._audit = audit
        self._broadcast = broadcast
        self._granted = granted_roots
        self._blocked = blocked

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
        try:
            workspace = self._workspace(params)
            try:
                mode = AccessMode(str(params.get("mode")))
            except ValueError:
                raise _Refusal("invalid_params", "mode must be read_only, edit or full") from None
            folder = params.get("folder")
            adding = False
            if folder is not None:  # the UI's older call: bind (add) the project's folder
                folder = self._checked_folder(workspace, folder)
                adding = not self._store.has_folder(workspace, folder)
                if adding:
                    self._check_free(workspace, folder)
            before = self._store.effective(workspace)
            # Binding a new folder loosens, like add_folder (security review).
            auth = await self._owner(request, client, params, "access.set",
                                     self._store.is_loosening(workspace, mode) or adding)
            if auth is None:
                return
            self._audit_first("access.changed", {"workspace_id": workspace, "from": before.value,
                                                 "to": mode.value, **auth})
            view = self._apply(lambda: self._store.set(workspace, mode, folder))
        except _Refusal as refusal:
            await self._refuse(request, client, refusal)
            return
        await self._done(request, client, view)

    async def handle_add_folder(self, request: Any, client: Any) -> None:
        params = _params(request)
        try:
            workspace = self._workspace(params)
            folder = self._checked_folder(workspace, params.get("folder"))
            read_only = self._flag(params.get("read_only", False))
            if self._store.has_folder(workspace, folder):
                raise _Refusal("invalid_params", "that folder is already in this workspace",
                               folder_problem="folder_exists")
            self._check_free(workspace, folder)
            if len(self._store.folders_for(workspace)) >= MAX_WORKSPACE_FOLDERS:
                raise _Refusal("cap", f"a workspace holds at most {MAX_WORKSPACE_FOLDERS} folders",
                               folder_problem="too_many_folders")
            auth = await self._owner(request, client, params, "access.add_folder", True)  # always loosens
            if auth is None:
                return
            self._audit_first("access.folder_added", {"workspace_id": workspace, "folder": folder,
                                                      "read_only": read_only, **auth})
            view = self._apply(lambda: self._store.add_folder(workspace, folder, read_only=read_only))
        except _Refusal as refusal:
            await self._refuse(request, client, refusal)
            return
        await self._done(request, client, view)

    async def handle_remove_folder(self, request: Any, client: Any) -> None:
        params = _params(request)
        try:
            workspace = self._workspace(params)
            folder = self._member(workspace, params.get("folder"))
            # Removing a Read Only folder lifts its protection for every run: that loosens
            # (security review). Removing an editable one only tightens.
            protected = folder in self._store.read_only_folders()
            auth = await self._owner(request, client, params, "access.remove_folder", protected)
            if auth is None:
                return
            self._audit_first("access.folder_removed", {"workspace_id": workspace, "folder": folder, **auth})
            view = self._apply(lambda: self._store.remove_folder(workspace, folder))
        except _Refusal as refusal:
            await self._refuse(request, client, refusal)
            return
        await self._done(request, client, view)

    async def handle_set_folder(self, request: Any, client: Any) -> None:
        params = _params(request)
        try:
            workspace = self._workspace(params)
            folder = self._member(workspace, params.get("folder"))
            read_only = self._flag(params.get("read_only"))
            was_read_only = next(f.read_only for f in self._store.folders_for(workspace) if f.path == folder)
            auth = await self._owner(request, client, params, "access.set_folder",
                                     was_read_only and not read_only)
            if auth is None:
                return
            self._audit_first("access.folder_changed", {"workspace_id": workspace, "folder": folder,
                                                        "read_only": read_only, **auth})
            view = self._apply(lambda: self._store.set_folder(workspace, folder, read_only=read_only))
        except _Refusal as refusal:
            await self._refuse(request, client, refusal)
            return
        await self._done(request, client, view)

    # Checks -------------------------------------------------------------------------

    @staticmethod
    def _workspace(params: dict[str, Any]) -> str:
        workspace = params.get("workspace_id")
        if not isinstance(workspace, str) or not is_workspace_id(workspace):
            raise _Refusal("invalid_params", "workspace_id is invalid")
        return workspace

    @staticmethod
    def _flag(value: Any) -> bool:
        if not isinstance(value, bool):
            raise _Refusal("invalid_params", "read_only must be true or false")
        return value

    def _checked_folder(self, workspace: str, folder: object) -> str:
        """The folder as its real path, when it may belong to `workspace` at all."""
        if workspace == GENERAL_WORKSPACE_ID:
            raise _Refusal("invalid_params", "the general workspace has no folders")
        if not isinstance(folder, str) or not folder.startswith("/") or "\x00" in folder \
                or len(folder) > 4096:
            raise _Refusal("invalid_params", "folder must be an absolute path")
        real = os.path.realpath(folder)
        if not os.path.isdir(real):
            raise _Refusal("not_found", "folder must be an existing folder", folder_problem="folder_not_found")
        blocked = self._blocked()
        if blocked is None or blocked.touches(real) or blocked.touches(folder):
            raise _Refusal("blocked_path", "that folder is, or holds, a location the agent may never use",
                           folder_problem="folder_blocked")
        for root in self._granted():
            granted = os.path.realpath(root)
            if real == granted or real.startswith(granted.rstrip("/") + "/"):
                return real
        raise _Refusal("outside_ceiling", "folder must be a granted folder (grant it first)",
                       folder_problem="folder_not_granted")

    def _check_free(self, workspace: str, folder: str) -> None:
        holder = self._store.holder_of(folder)
        if holder is not None and holder != workspace:
            raise _Refusal("locked", f"that folder is already in {holder}", folder_problem="folder_in_use",
                           workspace_id=holder)
        if holder == workspace:
            raise _Refusal("invalid_params", "that folder is, holds or is inside one of this workspace's folders",
                           folder_problem="folder_exists")

    def _member(self, workspace: str, folder: object) -> str:
        if not isinstance(folder, str) or not self._store.has_folder(workspace, folder):
            raise _Refusal("not_found", "that folder isn't in this workspace", folder_problem="folder_not_found")
        return folder

    async def _owner(self, request: Any, client: Any, params: dict[str, Any], method: str,
                     loosening: bool) -> dict[str, object] | None:
        """The audit fields for this change; None after refusing a loosening the owner
        didn't authenticate."""
        if not loosening:
            return {"owner_authenticated": False}
        claim = OwnerAuthClaim.from_params(str(getattr(client, "address", "")), params)
        try:
            result = self._verifier.verify(method, params, claim)
        except Exception:  # noqa: BLE001 - a verifier must not raise; treat as invalid
            await self._refuse(request, client, _Refusal("owner_auth_invalid", "Couldn't verify the owner"))
            return None
        if not result.verified:
            reason = owner_auth_error_reason(result) or "owner_auth_required"
            await self._refuse(request, client, _Refusal(
                reason, "Loosening access needs the owner's Touch ID or password"))
            return None
        return result.audit_fields()

    def _audit_first(self, event: str, data: dict[str, Any]) -> None:
        try:  # audit before act: nothing changes without its record
            self._audit(event, data)
        except Exception:  # noqa: BLE001
            raise _Refusal("store_unavailable", "The audit log is unavailable") from None

    @staticmethod
    def _apply(change: Callable[[], dict[str, Any]]) -> dict[str, Any]:
        try:
            return change()
        except FolderInUse as exc:
            raise _Refusal("locked", str(exc), folder_problem="folder_in_use",
                           workspace_id=exc.workspace_id) from None
        except ValueError as exc:
            raise _Refusal("invalid_params", str(exc)) from None
        except Exception:  # noqa: BLE001
            raise _Refusal("store_unavailable", "The access modes couldn't be saved") from None

    # Replies ------------------------------------------------------------------------

    async def _done(self, request: Any, client: Any, view: dict[str, Any]) -> None:
        await self._reply(request, client, view)
        if self._broadcast is not None:
            event = SystemMessage.lifecycle_event(request.id, domain="access", action="changed", payload={
                "workspace_id": view["workspace_id"], "mode": view["mode"], "folders": view["folders"]})
            await self._broadcast(event.to_bytes())

    async def _reply(self, request: Any, client: Any, body: dict[str, Any]) -> None:
        await client.send(ResultMessage.create(request.id, json.dumps(body)).to_bytes())

    async def _refuse(self, request: Any, client: Any, refusal: _Refusal) -> None:
        await client.send(reason_error(request.id, refusal.reason, refusal.message,
                                       extra=refusal.extra or None).to_bytes())
