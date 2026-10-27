"""The project store: one private JSON file (0600, atomic) under the memory root (Session 4).

Names and instructions are owner text; folders and access modes are kept where they're
enforced (granted folders, Session 5's access store), never here.
"""

from __future__ import annotations

import threading
import time
from collections.abc import Callable
from pathlib import Path
from typing import Any

from agent_host.adapters.storage._json_state_file import read_json_object, write_json_object
from agent_host.contracts.ports.projects import ProjectNotFoundError
from agent_host.contracts.types.projects import (
    MAX_INSTRUCTION_VERSIONS, MAX_INSTRUCTIONS_CHARS, MAX_PROJECT_NAME_CHARS, Project,
    ProjectInstructions, is_project_id,
)

_MAX_FILE_BYTES = 8 * 1024 * 1024
_SOURCE = "projects"


class FileProjectStore:
    def __init__(self, path: Path, *, clock_ms: Callable[[], int] | None = None) -> None:
        self._path = path
        self._clock_ms = clock_ms or (lambda: int(time.time() * 1000))
        self._lock = threading.Lock()

    # ---- reading ----

    def _load(self) -> dict[str, dict[str, Any]]:
        body = read_json_object(self._path, max_bytes=_MAX_FILE_BYTES, source=_SOURCE) or {}
        projects = body.get("projects")
        return {key: value for key, value in projects.items()
                if is_project_id(key) and isinstance(value, dict)} if isinstance(projects, dict) else {}

    def _save(self, projects: dict[str, dict[str, Any]]) -> None:
        write_json_object(self._path, {"version": 1, "projects": projects}, source=_SOURCE)

    @staticmethod
    def _versions(raw: dict[str, Any]) -> list[ProjectInstructions]:
        versions = []
        for item in raw.get("instructions", []) if isinstance(raw.get("instructions"), list) else []:
            if isinstance(item, dict) and isinstance(item.get("text"), str) \
                    and type(item.get("version")) is int and type(item.get("saved_ms")) is int:
                versions.append(ProjectInstructions(item["text"], item["version"], item["saved_ms"]))
        return sorted(versions, key=lambda v: v.version, reverse=True)

    def _project(self, project_id: str, raw: dict[str, Any]) -> Project | None:
        try:
            versions = self._versions(raw)
            trashed = raw.get("trashed_ms")
            return Project(project_id=project_id, name=str(raw.get("name", "")),
                           created_ms=int(raw.get("created_ms", 0)), updated_ms=int(raw.get("updated_ms", 0)),
                           instructions=versions[0] if versions else None,
                           trashed_ms=trashed if type(trashed) is int else None)
        except (TypeError, ValueError):
            return None

    def list_projects(self, *, include_trashed: bool = False) -> list[Project]:
        with self._lock:
            loaded = self._load()
        projects = [p for key, raw in loaded.items() if (p := self._project(key, raw)) is not None]
        return sorted((p for p in projects if include_trashed or p.trashed_ms is None),
                      key=lambda p: (p.name.casefold(), p.project_id))

    def get(self, project_id: str) -> Project | None:
        with self._lock:
            raw = self._load().get(project_id)
        return self._project(project_id, raw) if raw is not None else None

    def instructions_history(self, project_id: str) -> list[ProjectInstructions]:
        with self._lock:
            raw = self._load().get(project_id)
        if raw is None:
            raise ProjectNotFoundError(project_id)
        return self._versions(raw)

    # ---- changes ----

    @staticmethod
    def _name(name: str) -> str:
        cleaned = " ".join(str(name).split())
        if not cleaned or len(cleaned) > MAX_PROJECT_NAME_CHARS:
            raise ValueError(f"a project name is 1-{MAX_PROJECT_NAME_CHARS} characters")
        return cleaned

    def _change(self, project_id: str, change: Callable[[dict[str, Any], int], None]) -> Project:
        with self._lock:
            projects = self._load()
            raw = projects.get(project_id)
            if raw is None:
                raise ProjectNotFoundError(project_id)
            now = self._clock_ms()
            change(raw, now)
            raw["updated_ms"] = now
            self._save(projects)
        project = self._project(project_id, raw)
        assert project is not None
        return project

    def create(self, *, project_id: str, name: str) -> Project:
        if not is_project_id(project_id):
            raise ValueError(f"not a project id: {project_id!r}")
        cleaned = self._name(name)
        with self._lock:
            projects = self._load()
            if project_id in projects:
                raise ValueError(f"a project {project_id!r} already exists")
            now = self._clock_ms()
            projects[project_id] = {"name": cleaned, "created_ms": now, "updated_ms": now, "instructions": []}
            self._save(projects)
        project = self.get(project_id)
        assert project is not None
        return project

    def rename(self, project_id: str, name: str) -> Project:
        cleaned = self._name(name)
        return self._change(project_id, lambda raw, _now: raw.__setitem__("name", cleaned))

    def set_instructions(self, project_id: str, text: str) -> Project:
        if not isinstance(text, str) or len(text) > MAX_INSTRUCTIONS_CHARS:
            raise ValueError(f"instructions are at most {MAX_INSTRUCTIONS_CHARS} characters")

        def save(raw: dict[str, Any], now: int) -> None:
            versions = [v for v in raw.get("instructions", []) if isinstance(v, dict)]
            newest = max((v.get("version", 0) for v in versions if type(v.get("version")) is int), default=0)
            versions.append({"text": text, "version": newest + 1, "saved_ms": now})
            raw["instructions"] = sorted(versions, key=lambda v: v.get("version", 0))[-MAX_INSTRUCTION_VERSIONS:]
        return self._change(project_id, save)

    def trash(self, project_id: str) -> Project:
        return self._change(project_id, lambda raw, now: raw.__setitem__("trashed_ms", now))

    def restore(self, project_id: str) -> Project:
        return self._change(project_id, lambda raw, _now: raw.pop("trashed_ms", None))
