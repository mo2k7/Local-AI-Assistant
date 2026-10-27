"""Skills: folders of instructions the agent loads only when a task needs them (Session 2).

A skill is a folder holding a ``SKILL.md`` (frontmatter ``name``, ``description`` and optional
``modes``, then the instructions) plus optional files and ``scripts/``. Global skills live in
``~/.aiagent/skills/<name>/``; project skills in ``<granted folder>/.aiagent/skills/<name>/``,
which the owner approves once per content hash. Only the name and description of the enabled
skills reach the system prompt; the ``skill`` tool returns the body or one file on demand.

Skill text is untrusted instructions: it never grants a permission or approves a card, and the
audit log records only a skill's name and content hash. Stdlib only. Wire contract:
``docs/skills-inbox-protocol.md``.
"""

from __future__ import annotations

import re
from collections.abc import Mapping
from contextvars import ContextVar, Token
from dataclasses import dataclass, field
from enum import StrEnum
from typing import Any, Final

# Same rule as ``RunSpec.skills`` (runs.py): lowercase letters, digits and hyphens.
SKILL_NAME_PATTERN: Final = re.compile(r"^[a-z0-9][a-z0-9-]{0,63}$")
MAX_DESCRIPTION_CHARS: Final = 1024
MAX_SKILL_MD_BYTES: Final = 64 * 1024
MAX_FILE_BYTES: Final = 256 * 1024
MAX_FILES: Final = 64
MAX_SKILL_BYTES: Final = 4 * 1024 * 1024
MAX_DEPTH: Final = 4
MAX_PROMPT_BLOCK_CHARS: Final = 8192
MAX_PROMPT_SKILLS: Final = 64
DEFAULT_SKILL_WORKSPACE: Final = "default"


def is_skill_name(value: object) -> bool:
    return isinstance(value, str) and SKILL_NAME_PATTERN.fullmatch(value) is not None


class SkillMode(StrEnum):
    """The per-chat skill set the owner picks with the composer pill."""

    CODE = "code"
    RESEARCH = "research"
    ASSISTANT = "assistant"


class SkillScope(StrEnum):
    GLOBAL = "global"
    PROJECT = "project"


class SkillStatus(StrEnum):
    ENABLED = "enabled"
    DISABLED = "disabled"
    NEEDS_REVIEW = "needs_review"   # a project skill whose current hash the owner hasn't approved
    DENIED = "denied"               # the owner said no to this exact hash
    INVALID = "invalid"             # bad SKILL.md, too large, duplicate name, …


@dataclass(frozen=True)
class SkillFrontmatter:
    name: str
    description: str
    modes: tuple[SkillMode, ...] = ()   # empty: every mode


@dataclass(frozen=True)
class SkillMeta:
    """What the library knows about one skill folder."""

    key: str                  # "global:<name>" or "project:<root hash16>:<name>"
    name: str
    description: str
    modes: tuple[SkillMode, ...]
    scope: SkillScope
    folder: str               # real path of the skill folder
    root_label: str           # "Global" or the granted folder's name
    content_hash: str         # sha256 over every file (relative path, size, bytes)
    files: tuple[str, ...]    # relative paths of the regular files, sorted
    has_scripts: bool
    source: str | None = None  # where an imported skill came from

    def to_wire(self) -> dict[str, Any]:
        return {"key": self.key, "name": self.name, "description": self.description,
                "modes": [mode.value for mode in self.modes], "scope": self.scope.value,
                "folder": self.folder, "root_label": self.root_label,
                "content_hash": self.content_hash, "files": list(self.files),
                "has_scripts": self.has_scripts, "source": self.source}


@dataclass(frozen=True)
class SkillRecord:
    """One scanned skill: its metadata, its instructions and any problem found."""

    meta: SkillMeta
    body: str
    problem: str | None = None
    # rel path → sha256 of the bytes this scan hashed: a later file read must match it.
    file_digests: Mapping[str, str] = field(default_factory=dict)


@dataclass(frozen=True)
class SkillSnapshot:
    """A fresh scan of one skill with the exact bytes it hashed (for the owner's review)."""

    record: SkillRecord
    blobs: Mapping[str, bytes]


@dataclass(frozen=True)
class SkillEntry:
    """A skill as the library shows it: metadata plus the owner's settings for it."""

    meta: SkillMeta
    status: SkillStatus
    problem: str | None
    enabled: bool
    workspaces: Mapping[str, bool] = field(default_factory=dict)
    uses: int = 0
    last_used_ms: int | None = None

    def to_wire(self) -> dict[str, Any]:
        return {**self.meta.to_wire(), "status": self.status.value, "problem": self.problem,
                "enabled": self.enabled, "workspaces": dict(self.workspaces),
                "uses": self.uses, "last_used_ms": self.last_used_ms}


@dataclass(frozen=True)
class SkillState:
    """The owner's settings and the usage of one skill, kept by the backend."""

    enabled: bool | None = None          # None: the scope's default
    workspaces: Mapping[str, bool] = field(default_factory=dict)
    approved_hash: str | None = None
    denied_hash: str | None = None
    uses: int = 0
    last_used_ms: int | None = None
    source: str | None = None


@dataclass(frozen=True)
class StagedSkill:
    """An import the owner hasn't confirmed yet: nothing is on disk."""

    name: str
    frontmatter: SkillFrontmatter
    files: Mapping[str, bytes]           # relative path → bytes, SKILL.md included
    source: str


@dataclass(frozen=True)
class SkillContext:
    """The chat's skill mode and workspace for the request being served."""

    mode: SkillMode = SkillMode.ASSISTANT
    workspace_id: str = DEFAULT_SKILL_WORKSPACE


_CURRENT_SKILL_CONTEXT: ContextVar[SkillContext | None] = ContextVar(
    "agent_host_skill_context", default=None
)


def current_skill_context() -> SkillContext:
    return _CURRENT_SKILL_CONTEXT.get() or SkillContext()


def bind_skill_context(context: SkillContext) -> Token[SkillContext | None]:
    return _CURRENT_SKILL_CONTEXT.set(context)


def reset_skill_context(token: Token[SkillContext | None]) -> None:
    _CURRENT_SKILL_CONTEXT.reset(token)


__all__ = [
    "DEFAULT_SKILL_WORKSPACE", "MAX_DEPTH", "MAX_DESCRIPTION_CHARS", "MAX_FILES",
    "MAX_FILE_BYTES", "MAX_PROMPT_BLOCK_CHARS", "MAX_PROMPT_SKILLS", "MAX_SKILL_BYTES",
    "MAX_SKILL_MD_BYTES", "SKILL_NAME_PATTERN", "SkillContext", "SkillEntry",
    "SkillFrontmatter", "SkillMeta", "SkillMode", "SkillRecord", "SkillScope", "SkillSnapshot",
    "SkillState",
    "SkillStatus", "StagedSkill", "bind_skill_context", "current_skill_context",
    "is_skill_name", "reset_skill_context",
]
