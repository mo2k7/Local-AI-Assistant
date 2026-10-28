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
from dataclasses import dataclass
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


#: At most this many folders per workspace.
MAX_WORKSPACE_FOLDERS: Final = 16


@dataclass(frozen=True)
class WorkspaceFolder:
    """One of a workspace's folders. `read_only` (the owner's, per folder) only ever
    tightens the workspace's mode: a reference folder kept read-only in an editable project."""

    path: str
    read_only: bool = False


def folder_mode(workspace_mode: AccessMode, *, read_only: bool) -> AccessMode:
    """A folder's effective mode: the workspace's, or Read Only when the folder is."""
    return AccessMode.READ_ONLY if read_only else workspace_mode


def unbound_mode(general: AccessMode | None) -> AccessMode | None:
    """The mode of a workspace the owner never set up (any but general): General's chosen
    mode, never looser than a project's default (Edit), so an unbound project's run is never
    looser than General's chat; None (today's cards) when General has none either."""
    if general is None:
        return None
    return general if MODE_RANK[general] <= MODE_RANK[AccessMode.EDIT] else AccessMode.EDIT


class AccessModes(Protocol):
    def mode_for(self, workspace_id: str) -> AccessMode | None:
        """The mode enforced for this workspace: the owner's choice for it; for one never set
        up (any but general), `unbound_mode` of General's; None when there is neither."""
        ...

    def configured(self, workspace_id: str) -> bool:
        """The owner set this workspace up (it has its own entry). Only then are its runs
        narrowed to its own folders; an unbound one keeps General's view of every folder."""
        ...

    def folders_for(self, workspace_id: str) -> list[WorkspaceFolder]:
        """The workspace's folders (set by the UI), in the owner's order; none for general."""
        ...

    def folder_for(self, workspace_id: str) -> str | None:
        """The workspace's first folder, if any (callers that predate several folders)."""
        ...

    def read_only_folders(self) -> list[str]:
        """Every folder whose effective mode is Read Only: all folders of a Read Only
        workspace, and each folder marked Read Only. No run, bound or not and whatever its
        mode, changes anything inside them (fail closed by path)."""
        ...

    def holder_of(self, path: str, *, besides: str | None = None) -> str | None:
        """The workspace (other than `besides`) whose folder is `path`, holds it or is
        inside it; None when no other workspace's folder overlaps it."""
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


# Session 3, best-of-N with real edits: a held variant changes files only in its own clone
# (its edits are recorded, and land only if the owner chooses it). Bound to the variant's
# prompt by the host, from its run spec; tools that could change the real folder refuse.
_HELD_EDITS: ContextVar[bool] = ContextVar("agent_host_held_edits", default=False)


def held_edits() -> bool:
    return _HELD_EDITS.get()


def bind_held_edits() -> Token[bool]:
    return _HELD_EDITS.set(True)


def reset_held_edits(token: Token[bool]) -> None:
    _HELD_EDITS.reset(token)
