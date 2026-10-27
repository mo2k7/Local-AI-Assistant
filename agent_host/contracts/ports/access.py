"""Access modes per workspace (agent environment, Phase E). Stdlib only.

The owner picks, per workspace, how far the agent reaches: Read Only, Edit Approved Files
(the workspace's granted folder, no cards inside it, undo for every change) or Full Access
(unrestricted except the Touch ID harm guards; reset on every relaunch). Only the app's UI
sets a mode (``access.set``); no tool or model argument can. A workspace whose owner never
chose a mode keeps today's card-based behaviour (``mode_for`` returns None).

The run executor binds the current workspace (``bind_workspace``) for the task, the way
``task_context.bind_task`` binds the task. Code that runs without a binding has no
workspace (``current_workspace()`` is None): it never borrows a workspace's looser mode
(Edit's or Full's card-free runs), but it may not change anything inside a Read Only
workspace's folder (``read_only_folders``); elsewhere today's cards stay.
"""

from __future__ import annotations

import re
import unicodedata
from contextvars import ContextVar, Token
from typing import Final, Protocol

from agent_host.contracts.types.agent_environment import AccessMode

GENERAL_WORKSPACE_ID: Final = "general"
_WORKSPACE_ID: Final = re.compile(r"[A-Za-z0-9._-]{1,64}")
MODE_RANK: Final = {AccessMode.READ_ONLY: 0, AccessMode.EDIT: 1, AccessMode.FULL: 2}


def is_workspace_id(value: object) -> bool:
    return isinstance(value, str) and _WORKSPACE_ID.fullmatch(value) is not None \
        and value not in (".", "..")


def default_mode(workspace_id: str) -> AccessMode:
    """What a workspace shows before the owner chooses: general reads, a project edits."""
    return AccessMode.READ_ONLY if workspace_id == GENERAL_WORKSPACE_ID else AccessMode.EDIT


class AccessModes(Protocol):
    def mode_for(self, workspace_id: str) -> AccessMode | None:
        """The owner's chosen mode, or None when they never chose one."""
        ...

    def folder_for(self, workspace_id: str) -> str | None:
        """The workspace's project folder (set by the UI with its mode), if any."""
        ...

    def read_only_folders(self) -> list[str]:
        """The folders of every workspace the owner made Read Only. A run without a bound
        workspace still may not change anything inside them (fail closed by path)."""
        ...


def _canonical(path: str) -> str:
    # APFS compares names case- and normalization-insensitively.
    return unicodedata.normalize("NFC", path).casefold().rstrip("/") or "/"


def inside_any(path: str, folders: list[str]) -> bool:
    """``path`` (resolved) is one of ``folders`` or inside one, compared as APFS does."""
    candidate = _canonical(path)
    return any(candidate == f or candidate.startswith(f if f.endswith("/") else f + "/")
               for f in (_canonical(folder) for folder in folders))


_CURRENT_WORKSPACE: ContextVar[str | None] = ContextVar("agent_host_current_workspace",
                                                        default=None)


def current_workspace() -> str | None:
    return _CURRENT_WORKSPACE.get()


def bind_workspace(workspace_id: str) -> Token[str | None]:
    if not is_workspace_id(workspace_id):
        raise ValueError("invalid workspace id")
    return _CURRENT_WORKSPACE.set(workspace_id)


def reset_workspace(token: Token[str | None]) -> None:
    _CURRENT_WORKSPACE.reset(token)
