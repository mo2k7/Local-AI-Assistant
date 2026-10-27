"""Projects (Session 4): a project is a workspace with its own chats, runs and private memory.

Ring 0, no dependencies. A project's id is a workspace id (the same rule as
``contracts/ports/access.is_workspace_id``); "general" (and the runs default "default") are the
built-in workspace of normal chats and never a project. ``MemoryScope`` names a memory
namespace: a project's own (``project:<id>``) or the owner's general one (``general``). The
read set lives here so every store filters the same way: a project reads itself and general,
general reads only general, and nothing ever reads another project.
"""

from __future__ import annotations

import re
from dataclasses import dataclass
from typing import Final

ProjectId = str

_PROJECT_ID: Final = re.compile(r"[A-Za-z0-9._-]{1,64}")
RESERVED_WORKSPACE_IDS: Final = frozenset({"general", "default"})
_PROJECT_PREFIX: Final = "project:"
_GENERAL_WIRE: Final = "general"


def is_project_id(value: object) -> bool:
    return (isinstance(value, str) and _PROJECT_ID.fullmatch(value) is not None
            and value not in (".", "..") and value not in RESERVED_WORKSPACE_IDS)


@dataclass(frozen=True)
class MemoryScope:
    """A memory namespace: ``MemoryScope()`` is general, ``MemoryScope("ledger-app")`` a project."""

    project_id: ProjectId | None = None

    def __post_init__(self) -> None:
        if self.project_id is not None and not is_project_id(self.project_id):
            raise ValueError(f"not a project id: {self.project_id!r}")

    @property
    def is_general(self) -> bool:
        return self.project_id is None

    @property
    def wire(self) -> str:
        return _GENERAL_WIRE if self.project_id is None else _PROJECT_PREFIX + self.project_id

    @classmethod
    def parse(cls, text: str) -> MemoryScope:
        if text == _GENERAL_WIRE:
            return cls()
        if text.startswith(_PROJECT_PREFIX) and is_project_id(text[len(_PROJECT_PREFIX):]):
            return cls(text[len(_PROJECT_PREFIX):])
        raise ValueError(f"not a memory scope: {text!r}")

    def readable(self) -> tuple[MemoryScope, ...]:
        """What a chat or run in this scope may read: itself, plus general for a project."""
        return (self,) if self.project_id is None else (self, GENERAL_SCOPE)


GENERAL_SCOPE: Final = MemoryScope()


def scope_for_workspace(workspace_id: str | None) -> MemoryScope:
    """A chat's or run's memory scope from its workspace id (RunSpec.workspace_id)."""
    if workspace_id is None or workspace_id in RESERVED_WORKSPACE_IDS:
        return GENERAL_SCOPE
    return MemoryScope(workspace_id)


MAX_PROJECT_NAME_CHARS: Final = 120
MAX_INSTRUCTIONS_CHARS: Final = 20_000
MAX_INSTRUCTION_VERSIONS: Final = 50


@dataclass(frozen=True)
class ProjectInstructions:
    """One saved version of a project's instructions (owner-written; never permissions)."""

    text: str
    version: int
    saved_ms: int


@dataclass(frozen=True)
class Project:
    """A project: a workspace with its own chats, runs, instructions and private memory.

    Its folders and access mode live where they're enforced (granted folders and Session 5's
    access store, keyed by the same id); this record never widens either.
    """

    project_id: ProjectId
    name: str
    created_ms: int
    updated_ms: int
    instructions: ProjectInstructions | None = None
    trashed_ms: int | None = None

    def __post_init__(self) -> None:
        if not is_project_id(self.project_id):
            raise ValueError(f"not a project id: {self.project_id!r}")
        if not self.name.strip() or len(self.name) > MAX_PROJECT_NAME_CHARS:
            raise ValueError(f"a project name is 1-{MAX_PROJECT_NAME_CHARS} characters")
