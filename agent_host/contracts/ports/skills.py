"""Skill ports (Session 2): the library on disk, the owner's skill state, and the prompt source.

Core (``agent_host/core/skills/``) depends only on these; ``agent_host/adapters/skills/``
implements them. Wire: ``docs/skills-inbox-protocol.md``.
"""

from __future__ import annotations

from collections.abc import Mapping
from typing import Protocol

from agent_host.contracts.types.skills import (
    SkillContext, SkillMeta, SkillRecord, SkillSnapshot, SkillState, StagedSkill,
)


class SkillNotFoundError(LookupError):
    """No enabled, visible skill has this name or key."""


class SkillChangedError(RuntimeError):
    """The skill's files changed since the owner approved (or reviewed) them."""


class SkillFileError(ValueError):
    """The path isn't a regular file inside the skill folder. Safe to show the model."""


class SkillImportError(ValueError):
    """An import was refused. The message is safe to show the owner."""


class SkillLibraryPort(Protocol):
    def records(self) -> list[SkillRecord]:
        """Every skill folder found: global ones first, then each granted folder's."""
        ...

    def rescan(self, meta: SkillMeta) -> SkillRecord | None:
        """A fresh scan of one skill folder; ``None`` when it is gone."""
        ...

    def snapshot(self, meta: SkillMeta) -> SkillSnapshot | None:
        """A fresh anchored scan of this skill plus the exact bytes it hashed."""
        ...

    def read_file(self, meta: SkillMeta, rel: str) -> bytes:
        """One file of the skill (≤ 256 KB), never through a link. Raises ``SkillFileError``."""
        ...

    def install(self, staged: StagedSkill, *, replace: bool) -> SkillMeta:
        """Write an imported skill into the global folder atomically."""
        ...

    def trash(self, meta: SkillMeta) -> None:
        """Move a global skill folder to the Trash (never a hard delete)."""
        ...

    def export_zip(self, meta: SkillMeta) -> bytes: ...

    def stage_zip(self, data: bytes) -> StagedSkill:
        """Check a zip in memory (nothing written). Raises ``SkillImportError``."""
        ...


class SkillFetcherPort(Protocol):
    async def fetch(self, url: str) -> StagedSkill:
        """Download a skill from a GitHub link (nothing written). Raises ``SkillImportError``."""
        ...


class SkillStatePort(Protocol):
    def load(self) -> dict[str, SkillState]: ...

    def save(self, states: Mapping[str, SkillState]) -> None: ...


class SkillPromptSource(Protocol):
    def prompt_block(self, context: SkillContext, attached: tuple[str, ...] = ()) -> str:
        """The SKILLS block for this request's system prompt ("" when nothing is visible)."""
        ...
