"""Tool plugin: computer_use.

Agent-facing wrapper that lets the model choose to drive the computer. For v1
this simply validates the requested task and returns a delegation marker; the
orchestrator turns that marker into a ``computer.start`` round-trip. The heavy
agentic loop lives in the infrastructure handler (Plan 3 Task 4).
"""

from __future__ import annotations

from typing import Any, Mapping

from agent_host.contracts.types.errors import AgentError, ErrorCode
from agent_host.contracts.types.result import Failure, Result, Success


class ComputerUsePlugin:
    """Self-contained plugin for the ``computer_use`` tool."""

    @property
    def name(self) -> str:
        return "computer_use"

    @property
    def description(self) -> str:
        return (
            "Drive the Mac (mouse, keyboard, apps) to accomplish a high-level "
            "task by delegating to the computer-use session."
        )

    @property
    def input_schema(self) -> dict[str, Any]:
        return {
            "type": "object",
            "properties": {
                "task": {
                    "type": "string",
                    "description": (
                        "Natural-language description of the task to perform on "
                        "the computer."
                    ),
                },
            },
            "required": ["task"],
        }

    def execute(self, arguments: Mapping[str, Any]) -> Result[dict[str, Any]]:
        task_raw = str(arguments.get("task", "")).strip()
        if not task_raw:
            return Failure(AgentError(
                code=ErrorCode.VALIDATION,
                message="computer_use requires a non-empty 'task'",
                source="computer_use",
            ))
        return Success({"delegate": "computer.start", "task": task_raw})

    def health_check(self) -> Result[bool]:
        return Success(True)
