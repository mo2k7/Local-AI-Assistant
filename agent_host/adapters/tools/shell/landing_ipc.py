"""UI-only RPCs for VM edits (clone-and-land): undo a landed change, answer a conflict.

D-21: the app calls these from the owner's own controls (the landed-changes row, the
conflict card); no tool exposes them, so the model can't undo the owner's or resolve a
conflict for them.
"""

from __future__ import annotations

import asyncio
import json
from typing import Any

from agent_host.contracts.types.ipc_errors import reason_error
from agent_host.contracts.types.ipc_messages import ResultMessage


def _params(request: Any) -> dict[str, Any]:
    params = getattr(request, "params", None)
    return params if isinstance(params, dict) else {}


class LandingIPCHandlers:
    def __init__(self, plugin: Any) -> None:
        self._plugin = plugin  # the shell plugin owns the workspace registry and its lander

    async def handle_undo(self, request: Any, client: Any) -> None:
        token = _params(request).get("token")
        if not isinstance(token, str) or not token.startswith("land-") or len(token) > 80:
            await client.send(reason_error(request.id, "invalid_params", "token is invalid").to_bytes())
            return
        try:
            registry = self._plugin._registry()
            paths = await asyncio.to_thread(registry.lander.undo.reverse, token)
        except ValueError as exc:
            await client.send(reason_error(request.id, "not_found", str(exc)).to_bytes())
            return
        await client.send(ResultMessage.create(request.id, json.dumps({"undone": paths})).to_bytes())

    async def handle_resolve(self, request: Any, client: Any) -> None:
        params = _params(request)
        fields = {key: params.get(key) for key in ("workspace_id", "root", "relative", "keep", "clone")}
        if not all(isinstance(value, str) and value for value in fields.values()) \
                or fields["keep"] not in ("yours", "agent"):
            await client.send(reason_error(
                request.id, "invalid_params",
                "workspace_id, root, relative, clone and keep (yours|agent) are required").to_bytes())
            return
        try:
            registry = self._plugin._registry()
            report = await asyncio.to_thread(
                registry.resolve_conflict, fields["workspace_id"], fields["root"],
                fields["relative"], fields["keep"], fields["clone"], fields["workspace_id"])
        except ValueError as exc:
            await client.send(reason_error(request.id, "not_found", str(exc)).to_bytes())
            return
        except Exception as exc:  # noqa: BLE001 - a lander refusal (clone outside the base, ...)
            await client.send(reason_error(request.id, "invalid_params", str(exc)).to_bytes())
            return
        body = {"landed": [item.relative for item in report.landed],
                "undo_tokens": [item.undo_token for item in report.landed if item.undo_token],
                "refused": [item.reason for item in report.refused],
                "conflicts": [item.relative for item in report.conflicts]}
        await client.send(ResultMessage.create(request.id, json.dumps(body)).to_bytes())
