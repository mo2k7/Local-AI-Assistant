"""Projects (Session 4): the project store's port."""

from __future__ import annotations

from typing import Protocol

from agent_host.contracts.types.projects import Project, ProjectId, ProjectInstructions


class ProjectNotFoundError(LookupError):
    pass


class ProjectStorePort(Protocol):
    def list_projects(self, *, include_trashed: bool = False) -> list[Project]: ...

    def get(self, project_id: ProjectId) -> Project | None: ...

    def create(self, *, project_id: ProjectId, name: str) -> Project: ...

    def rename(self, project_id: ProjectId, name: str) -> Project: ...

    def set_instructions(self, project_id: ProjectId, text: str) -> Project:
        """Save a new version (the newest MAX_INSTRUCTION_VERSIONS are kept)."""
        ...

    def instructions_history(self, project_id: ProjectId) -> list[ProjectInstructions]:
        """Newest first."""
        ...

    def trash(self, project_id: ProjectId) -> Project: ...

    def restore(self, project_id: ProjectId) -> Project: ...
