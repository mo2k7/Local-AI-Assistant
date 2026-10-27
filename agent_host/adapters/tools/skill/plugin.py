"""Sync tool plugin for ``skill`` (``schemas/skill.json``).

The chat's skill mode and workspace come from the request's ``SkillContext`` (bound around the
prompt and copied into the worker thread), never from the model's arguments, so the model can
only reach skills its chat actually lists.
"""

from __future__ import annotations

import logging
from typing import Any, Mapping

from agent_host.contracts.ports.skills import (
    SkillChangedError, SkillFileError, SkillNotFoundError,
)
from agent_host.contracts.types.errors import AgentError, ErrorCode
from agent_host.contracts.types.result import Failure, Result, Success
from agent_host.contracts.types.skills import current_skill_context, is_skill_name
from agent_host.core.skills.service import SkillService

logger = logging.getLogger(__name__)


def _failure(code: ErrorCode, message: str) -> Result:
    return Failure(AgentError(code=code, message=message, source="skill"))


class SkillPlugin:
    def __init__(self, service: SkillService) -> None:
        self._service = service

    @property
    def name(self) -> str:
        return "skill"

    @property
    def description(self) -> str:
        return "Load an enabled skill's instructions, or read one of its files"

    @property
    def input_schema(self) -> dict[str, Any]:
        return {
            "type": "object",
            "properties": {
                "action": {"type": "string", "enum": ["load", "file"]},
                "name": {"type": "string"},
                "path": {"type": "string"},
            },
            "required": ["action", "name"],
        }

    def validate(self, arguments: Mapping[str, Any]) -> dict[str, Any]:
        action, name = arguments.get("action"), arguments.get("name")
        if action not in ("load", "file"):
            raise ValueError('action must be "load" or "file"')
        if not is_skill_name(name):
            raise ValueError("name must be a skill name from the SKILLS list")
        if action == "file" and not (isinstance(arguments.get("path"), str)
                                     and arguments["path"]):
            raise ValueError('action "file" needs a path from the skill\'s files list')
        return dict(arguments)

    def execute(self, arguments: Mapping[str, Any]) -> Result:
        context = current_skill_context()
        name = str(arguments.get("name", ""))
        try:
            if arguments.get("action") == "file":
                return Success(self._service.read_file(name, str(arguments.get("path", "")),
                                                       context))
            return Success(self._service.load(name, context))
        except SkillNotFoundError as exc:
            return _failure(ErrorCode.NOT_FOUND, str(exc))
        except (SkillFileError, SkillChangedError) as exc:
            return _failure(ErrorCode.VALIDATION, str(exc))
        except OSError as exc:
            logger.warning("skill tool read failed (%s)", type(exc).__name__)
            return _failure(ErrorCode.DEPENDENCY, "The skill couldn't be read.")

    def health_check(self) -> Result:
        return Success({"ok": True})
