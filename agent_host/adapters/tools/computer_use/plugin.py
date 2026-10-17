"""Tool plugin: computer_use.

Agent-facing wrapper that lets the model choose to drive the computer. The
tool surface (name/schema/routing) lives here, but execution does NOT: the
orchestrator intercepts ``computer_use`` calls and runs the real session via
``InfrastructureHandlers.run_computer_session``, answering the model with the
real outcome. Direct execution of this plugin therefore fails loudly — an
unexecuted delegation result returned to the model is exactly the fabrication
bug described in docs/computer-use-ambition.md §7.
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
        # Reaching this means an execution path bypassed the orchestrator
        # interception. Failing is safer than returning a marker the model
        # would narrate as a completed action.
        return Failure(AgentError(
            code=ErrorCode.CONFIGURATION,
            message=(
                "computer_use must be launched by the orchestrator's session "
                "interception; the computer was NOT operated."
            ),
            source="computer_use",
        ))

    def health_check(self) -> Result[bool]:
        return Success(True)
